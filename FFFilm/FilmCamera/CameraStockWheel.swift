#if os(iOS)
import SwiftUI

/// One row of films with the loaded one in the middle. The film changes once
/// the row comes to rest, so a long swipe does not develop every stock on its way.
struct CameraStockWheel<Cell: View>: View {
    let model: FilmCameraModel
    let cellWidth: CGFloat
    var spacing: CGFloat = 0
    @ViewBuilder let cell: (CameraLook) -> Cell
    @State private var position = ScrollPosition()
    @State private var centered: CameraLook?
    @State private var failed = false
    @State private var swiping = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let looks = model.preferences.looks
        GeometryReader { bounds in
            let pitch = cellWidth + spacing
            ScrollView(.horizontal) {
                HStack(spacing: spacing) {
                    ForEach(looks) { look in
                        Button { choose(look, pitch: pitch) } label: {
                            cell(look)
                                .frame(width: cellWidth, height: bounds.size.height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: look.spoken))
                        .accessibilityAddTraits(look == model.preferences.look ? .isSelected : [])
                        .accessibilityIdentifier("camera-film-" + look.id)
                    }
                }
                .padding(.horizontal, max(0, (bounds.size.width - cellWidth) / 2))
            }
            .scrollPosition($position)
            .scrollTargetBehavior(DetentScrollBehavior(pitch: pitch))
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Int.self) { Int(($0.contentOffset.x / pitch).rounded()) } action: { _, index in
                centered = looks[min(looks.count - 1, max(0, index))]
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { swiping = true }
                if phase == .idle, swiping {
                    swiping = false
                    if let centered { choose(centered, pitch: pitch) }
                }
            }
            .onAppear { align(model.preferences.look, pitch: pitch) }
            .onChange(of: model.preferences.look) { _, look in
                if centered != look { align(look, pitch: pitch) }
            }
            .onChange(of: looks) { align(model.preferences.look, pitch: pitch) }
        }
        .disabled(model.shooting)
        .sensoryFeedback(.selection, trigger: centered) { _, _ in swiping }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("camera.chooseFilm")
        .alert("camera.lut.failed", isPresented: $failed) { Button("negative.done", role: .cancel) {} }
    }

    private func align(_ look: CameraLook, pitch: CGFloat) {
        position.scrollTo(x: CGFloat(model.preferences.looks.firstIndex(of: look) ?? 0) * pitch)
    }

    private func choose(_ look: CameraLook, pitch: CGFloat) {
        do { try model.selectLook(look) }
        catch { failed = true }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { align(model.preferences.look, pitch: pitch) }
    }
}

/// Every cell has the same width, so its index alone gives the resting offset.
private struct DetentScrollBehavior: ScrollTargetBehavior {
    let pitch: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        target.rect.origin.x = (target.rect.origin.x / pitch).rounded() * pitch
    }
}
#endif

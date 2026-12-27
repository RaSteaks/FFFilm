#if os(iOS)
import SwiftUI

/// One row of films with the loaded one in the middle. The film changes once
/// the row comes to rest, so a long swipe does not develop every stock on its way.
struct CameraStockWheel<Cell: View>: View {
    let model: FilmCameraModel
    let cellWidth: CGFloat
    var spacing: CGFloat = 0
    @ViewBuilder let cell: (FilmStock) -> Cell
    @State private var position = ScrollPosition()
    @State private var centered: FilmStock?
    @State private var swiping = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { bounds in
            let pitch = cellWidth + spacing
            ScrollView(.horizontal) {
                HStack(spacing: spacing) {
                    ForEach(FilmStock.allCases) { stock in
                        Button { choose(stock, pitch: pitch) } label: {
                            cell(stock)
                                .frame(width: cellWidth, height: bounds.size.height)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: stock.brand + " " + stock.name))
                        .accessibilityAddTraits(stock == model.preferences.stock ? .isSelected : [])
                        .accessibilityIdentifier("camera-film-" + stock.rawValue)
                    }
                }
                .padding(.horizontal, max(0, (bounds.size.width - cellWidth) / 2))
            }
            .scrollPosition($position)
            .scrollTargetBehavior(DetentScrollBehavior(pitch: pitch))
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: Int.self) { Int(($0.contentOffset.x / pitch).rounded()) } action: { _, index in
                let stocks = FilmStock.allCases
                centered = stocks[min(stocks.count - 1, max(0, index))]
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { swiping = true }
                if phase == .idle, swiping {
                    swiping = false
                    if let centered { model.selectStock(centered) }
                }
            }
            .onAppear { align(model.preferences.stock, pitch: pitch) }
            .onChange(of: model.preferences.stock) { _, stock in
                if centered != stock { align(stock, pitch: pitch) }
            }
        }
        .disabled(model.shooting)
        .sensoryFeedback(.selection, trigger: centered) { _, _ in swiping }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("camera.chooseFilm")
    }

    private func align(_ stock: FilmStock, pitch: CGFloat) {
        position.scrollTo(x: CGFloat(FilmStock.allCases.firstIndex(of: stock) ?? 0) * pitch)
    }

    private func choose(_ stock: FilmStock, pitch: CGFloat) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { align(stock, pitch: pitch) }
        model.selectStock(stock)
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

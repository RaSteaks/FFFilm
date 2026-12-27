#if os(iOS)
import SwiftUI

/// One stop per lens, on the lower edge of the picture. The active
/// stop doubles as the zoom reading, and a tap returns to its exact value.
struct CameraLensPicker: View {
    let model: FilmCameraModel
    let setup: CameraSetup
    let drive: CameraZoomDrive
    /// Under the picture the stops sit on the shutter's axis, with macro
    /// beside them. On the Lens dial they share the panel's width.
    var centered = false
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            // Macro selects a lens, and must not share the stops' horizontal
            // zoom gesture. It remains available on the Lens dial in Pro.
            if model.canToggleMacro {
                macroButton
                stops
                if centered { Color.clear.frame(width: 44, height: 44).accessibilityHidden(true) }
            } else {
                stops
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// A bare symbol until it is on. The shadow keeps it legible where the
    /// stops lie over the picture.
    private var macroButton: some View {
        let active = model.macroActive
        return Button { model.toggleMacro() } label: {
            Image(systemName: "camera.macro")
                .font(.body.weight(.medium))
                .foregroundStyle(active ? Palette.background : Palette.text)
                .shadow(color: .black.opacity(active ? 0 : 0.7), radius: 2)
                .cameraUpright()
                .frame(width: 44, height: 44)
                .background(active ? Palette.text : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(SpringPressStyle(scale: 0.9))
        .animation(reduceMotion ? nil : TouchMotion.select, value: active)
        .accessibilityLabel("camera.macro")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("camera-macro")
    }

    private var stops: some View {
        let zoom = model.controls.zoom
        let current = setup.stop(at: zoom)
        return HStack(spacing: 0) {
            ForEach(setup.stops) { stop in
                let active = stop == current
                let factor = active ? setup.lens.factor * zoom : stop.magnification
                Button { choose(stop) } label: { label(factor, active: active) }
                    .accessibilityLabel(Text(verbatim: AppText.key(stop.lens.nameKey) + String(format: ", %.1f×", factor)))
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("camera-lens-" + stop.id)
                    .accessibilityAdjustableAction { direction in
                        guard active else { return }
                        model.setZoom(zoom * (direction == .increment ? 1.25 : 0.8))
                    }
            }
        }
        .padding(.horizontal, 3)
        .background(Palette.surface.opacity(0.72), in: Capsule())
        .overlay { Capsule().strokeBorder(Palette.line).allowsHitTesting(false) }
        .buttonStyle(SpringPressStyle(scale: 0.9, disabledOpacity: 0.74))
        // The filled stop slides over to the next lens. Its reading follows a zoom at once.
        .animation(reduceMotion ? nil : TouchMotion.select, value: current)
        .cameraZoom(drive, model: model, setup: setup)
        .sensoryFeedback(.selection, trigger: drive.value.flatMap { value in
            setup.stops.firstIndex { abs(Double($0.magnification) - value) < 0.001 }
        }) { _, stop in stop != nil }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-lenses")
    }

    private func choose(_ stop: LensStop) {
        let lens = setup.lens(for: stop.lens, at: stop.magnification)
        model.select(lens, zoom: stop.magnification / lens.factor)
    }

    private func label(_ factor: CGFloat, active: Bool) -> some View {
        Text(verbatim: CameraZoomDial.title(factor) + (active ? "×" : ""))
            .monospacedDigit()
            .font(.footnote.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(active ? Palette.background : Palette.text)
            .fixedSize()
            .cameraUpright()
            .padding(.horizontal, 5)
            .frame(minWidth: 38, minHeight: 38)
            .background {
                if active { Capsule().fill(Palette.text).matchedGeometryEffect(id: "stop", in: space) }
            }
            .frame(minWidth: 46, maxWidth: 54, minHeight: CameraPlacement.stopsHeight)
    }
}
#endif

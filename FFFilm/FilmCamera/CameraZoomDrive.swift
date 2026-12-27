#if os(iOS)
import SwiftUI

/// A finger on the lens switch turns the dial that lies over the picture.
@MainActor @Observable
final class CameraZoomDrive {
    /// Magnification on the dial while it is out. It can lie outside the current
    /// lens until the finger lifts and the matching lens takes over.
    private(set) var value: Double?
    @ObservationIgnored private var start: Double?
    @ObservationIgnored private var hide: Task<Void, Never>?

    func turn(by width: CGFloat, model: FilmCameraModel, setup: CameraSetup) {
        let initial = start ?? Double(setup.lens.factor * model.controls.zoom)
        start = initial
        hide?.cancel()
        let turned = setup.magnification(initial * exp2(Double(-width / CameraZoomDial.pointsPerStop)))
        value = turned
        model.setZoom(CGFloat(turned) / setup.lens.factor)
    }

    /// Changing the lens restarts the camera session, so do it once at the end.
    func settle(model: FilmCameraModel, setup: CameraSetup) {
        start = nil
        if let value {
            let lens = setup.lens(for: value)
            if lens.id != setup.lens.id { model.select(lens, zoom: CGFloat(value) / lens.factor) }
        }
        dismissLater()
    }

    func present(model: FilmCameraModel, setup: CameraSetup) {
        value = Double(setup.lens.factor * model.controls.zoom)
        dismissLater()
    }

    /// A tap on the dial brings the lens stops back at once.
    func dismiss() {
        hide?.cancel()
        start = nil
        value = nil
    }

    private func dismissLater() {
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard let self, !Task.isCancelled, start == nil else { return }
            value = nil
        }
    }
}

private struct CameraZoomGesture: ViewModifier {
    let drive: CameraZoomDrive
    let model: FilmCameraModel
    let setup: CameraSetup

    func body(content: Content) -> some View {
        content
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                drive.present(model: model, setup: setup)
            })
            .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { drive.turn(by: $0.translation.width, model: model, setup: setup) }
                .onEnded { _ in drive.settle(model: model, setup: setup) })
    }
}

extension View {
    /// Drag to turn the zoom dial, hold to bring it out.
    func cameraZoom(_ drive: CameraZoomDrive, model: FilmCameraModel, setup: CameraSetup) -> some View {
        modifier(CameraZoomGesture(drive: drive, model: model, setup: setup))
    }
}

extension CameraSetup {
    /// Keep a value on the scale, and catch it at a lens or its full-resolution crop.
    func magnification(_ value: Double) -> Double {
        let marks = stops.map { Double($0.magnification) }.filter(scale.contains)
        if let mark = marks.first(where: { abs(log2(value / $0)) < 0.03 }) { return mark }
        return min(scale.upperBound, max(scale.lowerBound, value))
    }

    /// A physical stop beyond the virtual format's limit is reached by
    /// switching sessions when the dial settles.
    var scale: ClosedRange<Double> {
        let reach = Double(maxZoom)
        let positions = stops
        let low = Double(positions.first?.magnification ?? 1)
        if lens.automatic { return low...max(reach, Double(positions.last?.magnification ?? 1)) }
        let high = Double(positions.map(\.lens.factor).max() ?? 1)
        return low...max(low, high * reach)
    }

    /// The longest physical lens that still covers this field of view.
    func coveringLens(_ magnification: Double) -> CameraLens? {
        lenses.filter { !$0.automatic && $0.front == lens.front && Double($0.factor) <= magnification + 0.005 }
            .max { $0.factor < $1.factor }
    }

    func lens(for magnification: Double) -> CameraLens {
        guard let physical = coveringLens(magnification) else { return lens }
        return lens(for: physical, at: CGFloat(magnification))
    }
}
#endif

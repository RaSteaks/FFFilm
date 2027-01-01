#if os(iOS)
import CoreVideo
import Foundation

/// The bars describe scene EV100 before film simulation. The guides use the
/// exposure actually received, even while AE is settling or at a limit.
nonisolated struct CameraHistogram: Equatable, Sendable {
    let grayEV: Float
    let filmOffset: Float
    let bins: [Float]

    init?(frame: CameraFrame, recipe: PhotoRecipe, filmOffset: Float) {
        guard let ev = frame.meter.ev100 else { return nil }
        // The dial and region already influence ISO and time. Adding the
        // remaining AE error here would make an unexposed subject look metered.
        self.filmOffset = filmOffset
        grayEV = ev + filmOffset
        // Video is delivered in sensor coordinates. The selected gate and
        // digital zoom are centered, so rotation and mirroring preserve counts.
        let size = CGSize(width: CVPixelBufferGetWidth(frame.sensor), height: CVPixelBufferGetHeight(frame.sensor))
        let crop = recipe.aspect.crop(in: size, portrait: size.height > size.width,
                                      sharedAspect: recipe.sharedAspect, zoom: recipe.cropZoom)
        let region = CGRect(x: crop.minX / size.width, y: crop.minY / size.height,
                            width: crop.width / size.width, height: crop.height / size.height)
        guard let samples = CameraSampleMeter.linearSamples(frame.sensor, region: region, count: 48) else { return nil }

        // Half stops on a fixed −6…+21 EV scale. Retain clipped pixels in
        // the end bins. A twofold increase puts a sample two bars higher.
        var counts = [Float](repeating: 0, count: 54)
        let reference = ev + frame.previewCorrection
        for light in samples {
            let value = reference + log2(max(frame.response.luminance(light), 1e-12) / 0.18)
            let index = Int(max(0, min(53, (value + 6) * 2)))
            counts[index] += 1
        }
        let peak = counts.max() ?? 1
        bins = counts.map { $0 / peak }
    }
}
#endif

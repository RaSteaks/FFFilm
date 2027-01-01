#if os(iOS)
import Foundation

/// Map actual film time to the equivalent exposure of a linear emulsion.
/// Av uses the inverse of the very same curve that Tv and the renderer use.
/// Sources and the limits of the approximations are in docs/film-camera.md.
nonisolated enum FilmReciprocity: Sendable {
    case linear, triX, fuji, estimate(start: Double)

    init(stock: FilmStock) {
        switch stock {
        case .triX400: self = .triX
        case .c200, .xtra400, .fuji400: self = .fuji
        case .provia100f: self = .linear  // No correction within the 30 s dial.
        case .e100: self = .estimate(start: 10)
        default: self = .estimate(start: 1)
        }
    }

    // F-4017 specifies aperture loss for short exposures, but explicit
    // adjusted times for long exposures. Both use (effective, actual) pairs.
    private static let triXTimes: [(Double, Double)] = [
        (0.000005, 0.00001), (0.0001 / sqrt(2), 0.0001), (0.001, 0.001),
        (0.1, 0.1), (1, 2), (10, 50), (100, 1200)
    ]
    private static let fujiTimes: [(Double, Double)] = [
        (2, 2), (4 / exp2(1.0 / 3), 4), (16 / exp2(2.0 / 3), 16), (32, 64)
    ]

    func effective(_ seconds: Double) -> Double { convert(seconds, inverse: false) }
    func corrected(_ seconds: Double) -> Double { convert(seconds, inverse: true) }

    private func convert(_ seconds: Double, inverse: Bool) -> Double {
        let times: [(Double, Double)]
        switch self {
        case .linear: return seconds
        case .estimate(let start):
            // Keep the initial interval linear. The generic power law
            // beyond it is an approximation, without per-stock calibration.
            guard seconds > start else { return seconds }
            return start * pow(seconds / start, inverse ? 1.3 : 1 / 1.3)
        case .triX: times = Self.triXTimes
        case .fuji: times = Self.fujiTimes
        }
        // At the short limit retain the published loss without inventing
        // another slope. Switching directions must remain an exact inverse.
        let first = times[0]
        if inverse ? seconds <= first.0 : seconds <= first.1 {
            return seconds * (inverse ? first.1 / first.0 : first.0 / first.1)
        }
        // Linear interpolation in stops preserves monotonicity both ways.
        for (a, b) in zip(times, times.dropFirst()) {
            let (x0, y0) = inverse ? a : (a.1, a.0)
            let (x1, y1) = inverse ? b : (b.1, b.0)
            if seconds <= x1 {
                return y0 * pow(y1 / y0, log2(seconds / x0) / log2(x1 / x0))
            }
        }
        // A target beyond the last point also exceeds the dial. Saturate
        // before the camera clamps it, without extrapolating the film curve.
        return inverse ? times[times.count - 1].1 : times[times.count - 1].0
    }
}

/// Keep loss out of the calibration chart: it is a scalar in linear light
/// and changes continuously as Av/Tv meter. Freeze both parts for retries.
nonisolated struct FilmExposure: Codable, Equatable, Sendable {
    let seconds: Double
    let opticalLoss: Double
    var reciprocityLoss: Double
    var loss: Double { opticalLoss + reciprocityLoss }

    init(seconds: Double, sensorSeconds: Double, aperture: Double, native: Double, stock: FilmStock?) {
        self.seconds = seconds
        opticalLoss = 2 * log2(aperture / native) - log2(seconds / sensorSeconds)
        reciprocityLoss = stock.map { log2(seconds / FilmReciprocity(stock: $0).effective(seconds)) } ?? 0
    }
}

nonisolated extension CameraManual {
    /// A fixed iris cannot block light before readout. Use the equivalent
    /// integration time at the real f-number, or a stopped-down bright scene
    /// would clip in the DNG before any simulated attenuation could reach it.
    /// Tv fixes film time. The UI also shows the real motion-blur duration.
    func sensorTime(native: Double) -> Double {
        let ratio = program == .manual ? 1 : min(1, native / aperture)
        return seconds * ratio * ratio
    }

    /// Match ISO × effective time / N². Respect the selected shutter in Tv
    /// and the selected f-number in Av, even when the other reaches a limit.
    func exposure(_ curve: FilmReciprocity) -> Double {
        Double(iso) * curve.effective(seconds) / (aperture * aperture)
    }

    mutating func match(_ target: Double, curve: FilmReciprocity, on setup: CameraSetup) {
        guard let time = setup.filmTimes else { return }
        switch program {
        case .manual: return
        case .aperture:
            let corrected = curve.corrected(target * aperture * aperture / Double(iso))
            seconds = min(time.upperBound, max(time.lowerBound, corrected))
        case .shutter:
            let f = sqrt(Double(iso) * curve.effective(seconds) / target)
            aperture = min(setup.apertures.upperBound, max(setup.apertures.lowerBound, f))
        }
    }

    func filmExposure(meter: CameraMeter, setup: CameraSetup, stock: FilmStock?) -> FilmExposure? {
        guard program != .manual, let hardware = setup.seconds, meter.seconds > 0 else { return nil }
        let native = meter.aperture > 0 ? Double(meter.aperture) : setup.apertures.lowerBound
        // Only Av can follow the actual shutter at full aperture. Tv always
        // exposes the film for the chosen time, even if the device rounds or
        // caps an in-range request. opticalLoss accounts for that difference.
        let useReadback = program == .aperture && aperture <= native && seconds <= hardware.upperBound
        let duration = useReadback ? meter.seconds : seconds
        return FilmExposure(seconds: duration, sensorSeconds: meter.seconds, aperture: max(aperture, native),
                            native: native, stock: stock)
    }
}
#endif

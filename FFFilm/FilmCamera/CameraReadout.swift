#if os(iOS)
import Foundation

/// Text for the values a photographer sets or the sensor reports.
nonisolated enum CameraReadout {
    /// Fractions down to a third of a second, then seconds, as on a camera dial.
    /// Slow fractions keep a decimal: 0.08 s reads 1/12.5, not 1/12 or 1/13.
    static func shutter(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        if seconds >= 0.295 { return trimmed(seconds, places: seconds < 1 ? 2 : 1) + " s" }
        let denominator = 1 / seconds
        return "1/" + (denominator < 29.95 ? trimmed(denominator, places: 1) : String(format: "%.0f", denominator))
    }

    static func iso(_ value: Float) -> String { String(format: "%.0f", value) }
    static func aperture(_ value: Double) -> String { "ƒ/" + trimmed(value, places: 1) }
    static func focus(_ value: Float) -> String { String(format: "%.2f", value) }

    /// Conventional third stops plus both actual device limits. An arbitrary
    /// reading inherited from AE is parked without rounding the exposure.
    static func isoStops(_ range: ClosedRange<Float>) -> [Double] {
        let speeds = [1.0, 1.25, 1.6, 2, 2.5, 3.2, 4, 5, 6.4, 8]
        let values = [1.0, 2, 3, 4, 5, 6, 8] + [10.0, 100, 1000, 10000, 100000].flatMap { scale -> [Double] in
            speeds.map { ($0 * scale).rounded() }
        }
        return stops(values, within: Double(range.lowerBound)...Double(range.upperBound))
    }

    static func shutterStops(_ range: ClosedRange<Double>) -> [Double] {
        let denominators = [1.0, 1.25, 1.6, 2, 2.5, 3, 4, 5, 6, 8, 10, 12.5, 15, 20, 25, 30, 40, 50,
                            60, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600,
                            2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12500, 16000, 20000, 25000,
                            32000, 40000, 50000, 64000, 80000, 100000]
        return stops(denominators.reversed().map { 1 / $0 } + [1.3, 1.6, 2, 2.5, 3, 4, 5, 6, 8, 10, 15, 20, 30],
                     within: range)
    }

    /// The real lens opening is the first stop, even between standard markings.
    static func apertureStops(_ range: ClosedRange<Double>) -> [Double] {
        stops([1, 1.1, 1.2, 1.4, 1.6, 1.8, 2, 2.2, 2.5, 2.8, 3.2, 3.5, 4, 4.5, 5,
               5.6, 6.3, 7.1, 8, 9, 10, 11, 13, 14, 16, 18, 20, 22], within: range)
    }

    private static func stops(_ values: [Double], within range: ClosedRange<Double>) -> [Double] {
        let low = range.lowerBound, high = range.upperBound
        guard high > low else { return [low] }
        // Avoid two indistinguishable detents at a slightly off-nominal limit.
        return [low] + values.filter { $0 > low * 1.01 && $0 < high * 0.99 } + [high]
    }

    private static func trimmed(_ value: Double, places: Int) -> String {
        var text = String(format: "%.\(places)f", value)
        while text.last == "0" { text.removeLast() }
        if text.last == "." { text.removeLast() }
        return text
    }
}

nonisolated extension CameraMeter {
    /// Same digits on screen. Sensor values fluctuate below them on every frame.
    func reads(like other: CameraMeter) -> Bool {
        CameraReadout.iso(iso) == CameraReadout.iso(other.iso)
            && CameraReadout.shutter(seconds) == CameraReadout.shutter(other.seconds)
            && CameraReadout.focus(focus) == CameraReadout.focus(other.focus)
    }
}

nonisolated extension CameraLock {
    var nameKey: String {
        switch self {
        case [.focus, .exposure]: "camera.lockedBoth"
        case .focus: "camera.lockedFocus"
        default: "camera.lockedExposure"
        }
    }

    var actionKey: String {
        switch self {
        case [.focus, .exposure]: "camera.lock"
        case .focus: "camera.lockFocus"
        default: "camera.lockExposure"
        }
    }

    /// Printed in the finder, where the photographer already knows the terms.
    var symbol: String {
        switch self {
        case [.focus, .exposure]: "AE/AF"
        case .focus: "AF"
        default: "AE"
        }
    }
}
#endif

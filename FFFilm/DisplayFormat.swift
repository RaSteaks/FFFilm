import Foundation

enum DisplayFormat {
    static func number(_ value: Double, decimals: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)))
    }

    /// Retain hundredths for low-rate formats such as 52.65 GB/h ProRes.
    static func hourlyRate(_ gigabytes: Double, unit: StorageUnit) -> String {
        let rate = unit.converted(decimalGB: gigabytes)
        return rate.formatted(.number.precision(.fractionLength(1...(rate < 100 ? 2 : 1))))
    }

    /// The proxy label always specifies decimal GB, even on a GiB handoff.
    /// Show up to one-byte precision without rounding a positive input to zero.
    static func proxyGigabytes(_ value: Double) -> String {
        if value > 0, value < 1e-9 { return "<" + number(1e-9, decimals: 9) }
        return value.formatted(.number.grouping(.never).precision(.fractionLength(0...9)))
    }

    /// Convert from canonical decimal GB, including the matching TB/TiB threshold.
    static func compactStorage(_ gigabytes: Double, unit: StorageUnit = .decimal) -> String {
        let value = unit.converted(decimalGB: gigabytes)
        if value > 0, value < 1 {
            let small = value * unit.radix
            let label = unit == .decimal ? "MB" : "MiB"
            return small < 0.01 ? "<0.01 \(label)" : "\(number(small, decimals: small < 1 ? 2 : 1)) \(label)"
        }
        // Preserve useful precision for short takes. Rounding a 1.46 GB
        // clip to a whole gigabyte hides nearly a third of its storage.
        if value >= 1, value < 100 {
            let places = value < 10 ? 2 : 1
            return "\(value.formatted(.number.precision(.fractionLength(0...places)))) \(unit.symbol)"
        }
        return value >= unit.radix
            ? "\(number(value / unit.radix, decimals: 2)) \(unit.largeSymbol)"
            : "\(number(value, decimals: 0)) \(unit.symbol)"
    }

    static func fps(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
    }

    static func duration(_ hours: Double) -> String {
        duration(seconds: max(0, Int((hours * 3_600).rounded())))
    }

    /// Show only complete recordable seconds. Entering a rounded-up runtime
    /// as a plan could otherwise require a second card. Match the small
    /// floating-point allowance at exact card boundaries in requiredCards.
    static func cardRuntime(_ hours: Double) -> String {
        let seconds = hours * 3_600
        return duration(seconds: max(0, Int((seconds + 2 * seconds.ulp).rounded(.down))))
    }

    private static func duration(seconds totalSeconds: Int) -> String {
        let days = totalSeconds / 86_400
        let remaining = totalSeconds % 86_400
        let time = String(
            format: "%02d:%02d:%02d",
            remaining / 3_600,
            (remaining % 3_600) / 60,
            remaining % 60
        )
        return days > 0 ? "\(days)d \(time)" : time
    }

    /// Planned hours never roll into days. Keep fractions from decimal-hour
    /// entries, while whole-second wheel values still read HH:MM:SS.
    static func plannedDuration(_ hours: Double) -> String {
        let milliseconds = max(0, Int((hours * 3_600_000).rounded()))
        let seconds = milliseconds / 1_000
        var time = String(format: "%02d:%02d:%02d", seconds / 3_600, (seconds % 3_600) / 60, seconds % 60)
        if milliseconds % 1_000 != 0 {
            time += String(format: ".%03d", milliseconds % 1_000)
            while time.last == "0" { time.removeLast() }
        }
        return time
    }

    static func humanDuration(_ hours: Double) -> String {
        let totalMinutes = max(0, Int((hours * 60).rounded()))
        let hour = totalMinutes / 60
        let minute = totalMinutes % 60
        return hour == 0 ? "\(minute)m" : String(format: "%dh %02dm", hour, minute)
    }

    /// Shutter readouts retain nonstandard cadences and denominators instead of snapping to integers.
    static func shutterNumber(_ value: Double) -> String {
        // Avoid displaying a positive exposure as zero, or an unreadably long reciprocal denominator.
        if value != 0, abs(value) < 0.000001 || abs(value) >= 1_000_000_000 {
            return value.formatted(.number.notation(.scientific).precision(.significantDigits(1 ... 7)))
        }
        return value.formatted(.number.grouping(.never).precision(.fractionLength(0 ... 6)))
    }

    /// Settings shared with another operator retain exact fractional cadence. A typed
    /// decimal is only labeled rational when its stored value actually equals that preset.
    static func shutterFrameRate(_ value: Double) -> String {
        let fractional: [ShutterFramePreset] = [.fractional24, .fractional30, .fractional60, .fractional120, .fractional100Over3]
        return fractional.first(where: { $0.fps == value })?.label ?? shutterNumber(value)
    }

    // Keep the camera-setting readout separate from equivalent exposure-duration units.
    static func shutterTime(_ exposure: ShutterExposure) -> String {
        "1/\(shutterNumber(exposure.shutterDenominator)) s"
    }

    static func exposureDuration(_ exposure: ShutterExposure) -> String {
        "\(shutterNumber(exposure.exposureSeconds)) s · \(shutterNumber(exposure.exposureMs)) ms"
    }
}

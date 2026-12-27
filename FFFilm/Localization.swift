import Foundation

/// Text used outside SwiftUI views, where a `LocalizedStringKey` is not
/// available. The String Catalog owns the translations and these defaults keep
/// the app usable if a key is missing from an older bundle.
enum AppText {
    // Explicit-key lookup: the interpolated defaultValue carries the runtime
    // arguments, so catalog format strings ("…%@…") resolve in every language.
    // Keys must be literals because the underlying initializer takes StaticString.
    static func resolve(_ key: StaticString, defaultValue: String.LocalizationValue, comment: StaticString? = nil) -> String {
        let language = AppLanguagePreference.shared.language
        return String(localized: key, defaultValue: defaultValue, bundle: language.bundle, locale: language.locale, comment: comment)
    }

    // Foundation lookup needs an explicit bundle as well as SwiftUI's locale environment.
    static func localized(_ value: String.LocalizationValue, comment: StaticString? = nil) -> String {
        let language = AppLanguagePreference.shared.language
        return String(localized: value, bundle: language.bundle, locale: language.locale, comment: comment)
    }

    static func resource(_ value: LocalizedStringResource) -> String {
        var resource = value
        let language = AppLanguagePreference.shared.language
        resource.locale = language.locale
        return String(localized: resource)
    }

    static func key(_ key: String) -> String {
        AppLanguagePreference.shared.language.bundle.localizedString(forKey: key, value: nil, table: nil)
    }

    static func captureParameter(_ parameter: CaptureParameter) -> String {
        resource(parameter.label)
    }

    static func adjusted(parameters: [CaptureParameter]) -> String {
        // Closure form keeps the MainActor isolation of `captureParameter`;
        // a bare function reference would drop into a nonisolated context.
        let names = parameters.map { captureParameter($0) }.formatted(.list(type: .and).locale(AppLanguagePreference.shared.language.locale))
        return resolve("feedback.adjusted",
                       defaultValue: "Compatibility adjusted: \(names).",
                       comment: "Non-blocking notice listing fields changed by camera compatibility.")
    }

    static var reset: String {
        resolve("feedback.reset", defaultValue: "Calculator reset.", comment: "Reset success feedback.")
    }

    static var resetUndone: String {
        resolve("feedback.resetUndone", defaultValue: "Reset undone.", comment: "Undo reset success feedback.")
    }

    static func summaryAdded(count: Int) -> String {
        resolve("feedback.summaryAdded", defaultValue: "Added to summary (\(count) setups).",
                comment: "Announcement after adding the current setup to the recording summary.")
    }

    static func summaryCount(_ count: Int) -> String {
        if count == 1 { return key("summary.single") }
        return resolve("summary.count", defaultValue: "\(count) setups", comment: "Number of setups in the recording summary.")
    }

    static func summaryLine(count: Int, total: String) -> String {
        resolve("summary.line", defaultValue: "Summary \(count) · \(total)",
                comment: "Compact summary line under the result: number of setups and their total storage.")
    }

    static func summaryAmount(_ summary: RecordingSummary, unit: StorageUnit) -> String {
        let known = summary.estimatedCount
        guard known > 0 else { return key("summary.unavailable") }
        let amount = DisplayFormat.compactStorage(summary.totalGb, unit: unit)
        guard known < summary.entries.count else { return amount }
        return resolve("summary.subtotal", defaultValue: "Subtotal \(known)/\(summary.entries.count) · \(amount)")
    }

    static func cardChanges(_ count: Int) -> String {
        resolve("plan.cardChanges", defaultValue: "Card changes · \(count)")
    }

    static func proxySummary(_ gigabytes: Double) -> String {
        key("plan.proxy") + " " + DisplayFormat.proxyGigabytes(gigabytes)
    }

    /// A retired format must remain identifiable without substituting today's catalog defaults.
    static func unavailableSummaryDetails(_ row: SummaryRow) -> String {
        guard let entry = row.entry else {
            return key("summary.unreadable") + " · " + row.indexID
        }
        let settings = entry.settings
        // Unreconstructable legacy rows may also contain durations outside the current wheel range.
        let duration = CaptureSettings.shootHoursRange.contains(settings.shootHours)
            ? DisplayFormat.plannedDuration(settings.shootHours) : "\(settings.shootHours) h"
        return [
            entry.rig ?? "", settings.cameraId, settings.modeId, settings.resolutionId, settings.codecId,
            "\(key("field.sensorFps")) \(DisplayFormat.fps(settings.sensorFps))",
            "\(key("field.projectFps")) \(DisplayFormat.fps(settings.projectFps))",
            settings.sensorOverdrive ? key("field.overdrive") : "", settings.mediaId, duration
        ].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Keep unavailable rows in their original order and qualify every partial total.
    static func summaryText(_ summary: RecordingSummary, unit: StorageUnit) -> String {
        let lines = summary.entries.enumerated().map { index, row in
            guard let entry = row.entry, let calculation = entry.snapshot else {
                return "\(index + 1). \(unavailableSummaryDetails(row)) · " + key("rate.unknown")
            }
            let settings = entry.settings
            let fps = calculation.captureFps
            let allocation = entry.cardAllocation == true
                ? "\(key("summary.oneCard")) · \(calculation.mediaLabel) · \(DisplayFormat.cardRuntime(calculation.captureRuntimeHours))"
                : DisplayFormat.plannedDuration(settings.shootHours)
            let camera = [entry.rig ?? "", calculation.cameraName].filter { !$0.isEmpty }.joined(separator: " ")
            var line = "\(index + 1). \(camera) · \(calculation.modeLabel) · \(calculation.resolutionLabel) · \(calculation.codecName) · \(DisplayFormat.fps(fps)) fps · \(allocation) → \(DisplayFormat.compactStorage(calculation.dayTotalGb, unit: calculation.unit))"
            if let proxy = entry.backup?.proxyGb, proxy > 0 { line += " · " + proxySummary(proxy) }
            line += " · " + calculation.basis
            if let revision = calculation.catalogRevision { line += " · " + revision }
            if calculation.reconstructed == true { line += " · " + key("summary.reconstructed") }
            return line
        }
        let header = resolve("copy.summaryHeader", defaultValue: "Recording summary (\(lines.count) setups)",
                             comment: "First line of the copied recording summary.")
        let amount = summaryAmount(summary, unit: unit)
        let total = summary.estimatedCount == lines.count && !lines.isEmpty
            ? resolve("copy.summaryTotal", defaultValue: "Total: \(amount)") : amount
        var footer = [total]
        if let backup = summary.dailyBackup {
            footer.append(key("summary.firstDestination") + " · " + DisplayFormat.compactStorage(backup.firstGb, unit: unit))
            footer.append(key("plan.allCopies") + " · " + DisplayFormat.compactStorage(backup.allGb, unit: unit))
        } else if !lines.isEmpty {
            footer.append(key("summary.backupUnavailable"))
        }
        return ([header] + lines + footer + [localized("technical.videoEstimate")]).joined(separator: "\n")
    }

    static func imported(sensorFps: Double, projectFps: Double?) -> String {
        guard let projectFps else {
            return resolve("feedback.importedCameraFPS", defaultValue: "Imported camera rate \(DisplayFormat.fps(sensorFps)) fps")
        }
        return resolve("feedback.importedFPS",
                defaultValue: "Imported: camera \(DisplayFormat.fps(sensorFps)) fps · project \(DisplayFormat.fps(projectFps)) fps",
                comment: "One-shot shutter FPS import feedback; values are sensor FPS then project FPS.")
    }

    static func recordingSummary(settings: CaptureSettings, calculation: Calculation, unit: StorageUnit, task: RecordingTask) -> String {
        // Catalog mode names are verbatim technical terms and never localized.
        let mode = calculation.mode.label
        let fps = calculation.captureFps
        let rate = DisplayFormat.hourlyRate(calculation.sensorGbPerHour, unit: unit)
        let plan = DisplayFormat.compactStorage(calculation.dayTotalGb, unit: unit)
        let runtime = DisplayFormat.cardRuntime(calculation.captureRuntimeHours)
        let overdrive = settings.sensorOverdrive ? "ON" : "OFF"
        // Clipboard output answers only the active question, matching the visible result.
        let format = resolve("copy.recordingFormat",
                             defaultValue: "Camera: \(calculation.camera.name)\nFormat: \(mode) · \(calculation.resolution.label) · \(calculation.codec.name)\nFrame rate: \(DisplayFormat.fps(fps)) fps\nOverdrive: \(overdrive)\nRate: \(rate) \(unit.symbol)/h · \(DisplayFormat.number(calculation.sensorMbps)) Mb/s")
        let answer: String
        switch task {
        case .capacity:
            answer = resolve("copy.capacityAnswer", defaultValue: "Recording time: \(DisplayFormat.plannedDuration(settings.shootHours))\nRequired storage: \(plan)")
                + (calculation.requiredCards > 1 ? "\n\(calculation.media.label) · \(cardChanges(calculation.requiredCards - 1))" : "")
        case .runtime:
            answer = resolve("copy.runtimeAnswer", defaultValue: "Media: \(calculation.media.label)\nAvailable recording time: \(runtime)")
        }
        return format + "\n" + answer + "\n" + localized("technical.videoEstimate")
    }

    static func shutterSummary(settings: ShutterSettings, calculation: ShutterCalculation) -> String {
        let mode = resource(settings.mode.label)
        guard let exposure = calculation.exposure else {
            return resolve("copy.invalidShutterSummary", defaultValue: "Shutter result is unavailable because the input is invalid.", comment: "Clipboard text when shutter input is invalid.")
        }
        var summary = resolve("copy.shutterSummary",
                       defaultValue: "Mode: \(mode)\nAngle: \(DisplayFormat.shutterNumber(exposure.angle))°\nShutter time: \(DisplayFormat.shutterTime(exposure))\nExposure: \(DisplayFormat.exposureDuration(exposure))\nResult is a theoretical estimate; verify camera and lighting behavior with test footage.",
                       comment: "Readable shutter estimate copied to the clipboard.")
        // Copied settings carry the input context and feasibility qualification, not just a number.
        summary += "\n" + resolve("copy.shutterContext", defaultValue: "Capture FPS: \(DisplayFormat.shutterFrameRate(settings.sensorFps))\nUser-set maximum: \(DisplayFormat.shutterNumber(settings.maxAngle))°")
        if settings.mode == .matching {
            summary += "\n" + resolve("copy.shutterBaseline", defaultValue: "Baseline: \(DisplayFormat.shutterFrameRate(settings.projectFps)) fps · \(DisplayFormat.shutterNumber(settings.targetAngle))°\nGoal: \(resource(settings.match.label))")
        }
        if settings.mode == .flicker {
            // Identical output angles can come from different creative targets; keep that context.
            summary += "\n" + resolve("copy.shutterPreference", defaultValue: "Preferred angle: \(DisplayFormat.shutterNumber(settings.preferredAngle))°")
        }
        if settings.needsLight {
            // The mains labels already include the assumed light-pulse rate.
            var model = resource(settings.light.label)
            switch settings.light {
            case .mains50, .mains60: break
            case .displays: model += " · \(settings.displayRefreshRates) Hz"
            case .custom: model += " · \(DisplayFormat.shutterNumber(settings.lightHz)) Hz"
            }
            summary += "\n" + resolve("copy.shutterLight", defaultValue: "Light model: \(model)")
        }
        if calculation.status == .exceedsMaximum {
            summary += "\n" + shutterOverLimit(settings.maxAngle)
            if let alternative = calculation.maximumExposure, let stops = calculation.maximumExposureDifferenceStops {
                summary += "\n" + shutterMaximumAlternative(alternative, stops: stops)
            }
        }
        if let speed = calculation.playbackSpeed, let duration = calculation.durationMultiplier {
            summary += "\n\(AppText.key("shutter.playbackSpeed")) \(DisplayFormat.shutterNumber(speed))× · \(AppText.key("shutter.durationFactor")) \(DisplayFormat.shutterNumber(duration))×"
        }
        if let matches = calculation.matchesLightCycles {
            summary += "\n" + key(matches ? "shutter.cyclesAligned" : "shutter.cyclesPartial")
        }
        if let matches = calculation.maximumMatchesLightCycles {
            summary += "\n" + key(matches ? "shutter.limitAligned" : "shutter.limitPartial")
        }
        guard let compromise = calculation.compromise else { return summary }
        // Copy the qualification and reference angle as well as the main exposure; in matching
        // mode these are different values and must not be mistaken for the target.
        return summary + "\n" + localized("shutter.compromise.notice")
            + "\n" + localized("shutter.compromise.title")
            + ": \(DisplayFormat.shutterNumber(compromise.exposure.angle))° · \(DisplayFormat.shutterTime(compromise.exposure))"
            + "\n" + compromiseError(compromise.worstError)
            + "\n" + compromise.displays.map { displayCycleMatch($0) }.joined(separator: "\n")
            + "\n" + localized("shutter.compromise.method")
            + (compromise.approximateSearch ? "\n" + localized("shutter.compromise.approximate") : "")
    }

    static func shutterOverLimit(_ limit: Double) -> String {
        resolve("shutter.overLimit", defaultValue: "Theoretical angle exceeds the \(DisplayFormat.shutterNumber(limit))° limit. Cannot realize this exposure within the limit.",
                comment: "Shutter result exceeds the user-set angle limit.")
    }

    static func shutterRigContext(_ rig: ShutterRig) -> String {
        let camera = rig.cameraLabel.isEmpty ? localized("shutter.rig.unspecified") : rig.cameraLabel
        return resolve("shutter.rig.context", defaultValue: "Camera \(rig.id.rawValue): \(camera)")
    }

    static func shutterRestoreLabel(_ rig: ShutterRigID) -> String {
        resolve("shutter.library.restore", defaultValue: "Restore to camera \(rig.rawValue)")
    }

    static func shutterCandidateDifference(_ stops: Double) -> String {
        resolve("shutter.candidate.difference", defaultValue: "\(DisplayFormat.number(stops, decimals: 2)) stops versus target")
    }

    static func shutterLightModel(_ settings: ShutterSettings) -> String {
        switch settings.light {
        case .mains50, .mains60:
            resolve("shutter.lightModel.mains", defaultValue: "\(settings.light == .mains50 ? "50" : "60") Hz mains · assumes \(DisplayFormat.shutterNumber(settings.lightHz)) Hz light pulses")
        case .custom:
            resolve("shutter.lightModel.custom", defaultValue: "Light-pulse model: \(DisplayFormat.shutterNumber(settings.customLightHz)) Hz")
        case .displays:
            resolve("shutter.lightModel.displays", defaultValue: "Screen-cycle model: \(settings.displayRefreshRates) Hz · PWM and scan synchronization are not modeled.")
        }
    }

    static func shutterMaximumAlternative(_ exposure: ShutterExposure, stops: Double) -> String {
        resolve("shutter.maximumAlternative", defaultValue: "At the limit: \(DisplayFormat.shutterNumber(exposure.angle))° · \(DisplayFormat.shutterTime(exposure))\nExposure change: \(DisplayFormat.number(stops, decimals: 2)) stops versus target, with other exposure settings unchanged.")
    }

    static func compromiseError(_ error: Double) -> String {
        resolve("shutter.compromise.error",
                defaultValue: "Worst cycle deviation: \(DisplayFormat.shutterNumber(error)) cycles")
    }

    static func displayCycleMatch(_ display: DisplayCycleMatch) -> String {
        resolve("shutter.compromise.device",
                defaultValue: "\(DisplayFormat.shutterNumber(display.hz)) Hz · \(DisplayFormat.shutterNumber(display.cycles)) cycles · nearest \(DisplayFormat.shutterNumber(display.nearestCycles)) · deviation \(DisplayFormat.shutterNumber(display.error)) cycles")
    }
}

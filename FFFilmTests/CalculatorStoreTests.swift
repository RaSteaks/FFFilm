import Foundation
import Observation
import Testing
@testable import FFFilm

@MainActor
struct CalculatorStoreTests {
    @Test("Typed sensor rates survive calculations, sharing and format changes without bypassing fixed tables")
    func manualSensorRate() throws {
        let suite = "FFFilm.SensorFPS.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalculatorStore(defaults: defaults)
        let original = store.calculation
        let rate = try #require(store.sensorFps(from: " 37.125 "))
        store.selectSensorFps(rate)
        #expect(store.calculation.captureFps == 37.125)
        #expect(abs(store.calculation.dayTotalGb / original.dayTotalGb - 37.125 / 24) < 1e-9)
        #expect(CalculatorStore(defaults: defaults).settings.sensorCadence == rate)
        #expect(store.configuration(from: try #require(URL(string: store.configurationText))) == store.settings)
        store.selectMedia("1tb")
        #expect(store.settings.sensorFps == 35 && store.requestedCaptureFps == rate.fps)
        for text in ["", "NaN", "-1", "0", "25.", "25.1234", "35.001", "12 fps"] {
            #expect(store.sensorFps(from: text) == nil)
        }
        #expect(store.sensorFps(from: "12.5")?.fps == 12.5)
        #expect(store.sensorFps(from: "12。5")?.fps == 12.5)
        store.selectMedia("2tb")
        #expect(store.settings.sensorCadence == rate && !store.needsCadenceReview)
        store.selectCamera("venice2")
        #expect(store.settings.sensorFps == 29.97)
        #expect(store.sensorFps(from: "24")?.fps == 24 && store.sensorFps(from: "24.5") == nil)
        store.selectCamera("a7m4")
        #expect(store.sensorFps(from: "27") == nil)
        store.selectCamera("mavo-edge-6k")
        #expect(store.sensorFps(from: "0.2")?.fps == 0.2 && store.sensorFps(from: "0.199") == nil)
        store.selectSensorFps(try #require(store.sensorFps(from: "0.5")))
        // This camera has no remembered format. Its first preset is 23.976,
        // but its continuous range starts at 1 fps.
        store.selectCamera("alexa35-xtreme")
        #expect(store.calculation.captureFps == 1 && !store.needsCadenceReview)
        for (text, numerator) in [("23.976", 24_000), ("29.97", 30_000), ("59.94", 60_000), ("119.88", 120_000)] {
            let fps = try #require(Double(text))
            store.selectSensorFps(try #require(store.sensorFps(from: text)))
            #expect(store.importShutterFrameRates().sensor == fps)
            let link = try #require(URL(string: store.configurationText))
            let typed = try #require(store.configuration(from: link))
            store.selectSensorFps(fps)
            #expect(store.importShutterFrameRates().sensor == Double(numerator) / 1_001)
            let presetLink = try #require(URL(string: store.configurationText))
            let preset = try #require(store.configuration(from: presetLink))
            #expect(preset.sensorCadence.shutterFps == Double(numerator) / 1_001)
            store.applyConfiguration(typed)
            #expect(store.importShutterFrameRates().sensor == fps)
        }
        store.selectCamera("alexa35")
        // Media is window-local and can have changed on a previous camera.
        // Start from the card that can actually record this typed rate.
        store.selectMedia("2tb")
        store.selectSensorFps(try #require(store.sensorFps(from: "59.94")))
        #expect(store.settings.sensorFps == 59.94 && !store.needsCadenceReview)
        store.selectMedia("1tb")
        #expect(store.settings.sensorFps == 35 && store.needsCadenceReview)
        store.resetActiveView()
        store.undoReset()
        store.selectMedia("2tb")
        #expect(store.importShutterFrameRates().sensor == 59.94)
        let reopened = CalculatorStore(defaults: defaults)
        #expect(reopened.importShutterFrameRates().sensor == 59.94)
        store.selectCamera("apple-prores")
        #expect(store.sensorFps(from: "24") == nil)
    }

    @Test("Camera memory restores valid format settings without replacing the current budget")
    func cameraMemoryRestoresFormatOnly() throws {
        let suite = "FFFilm.CameraMemory.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalculatorStore(defaults: defaults)
        let target = try #require(store.catalog.cameras.first(where: { !$0.isStandaloneProRes && $0.id != store.settings.cameraId }))
        store.selectCamera(target.id)
        let mode = try #require(target.modes.last)
        store.selectMode(mode.id)
        let resolution = try #require(mode.resolutions.last)
        store.selectResolution(resolution.id)
        if let codec = store.availableCodecs.last { store.selectCodec(codec.id) }
        if let fps = store.availableSensorFrameRates.last { store.selectSensorFps(fps) }
        store.setSensorOverdrive(target.supportsSensorOverdrive == true)
        store.selectMedia("1tb")
        store.setShootHours(3.5)
        let remembered = store.settings

        store.selectCamera("alexa35")
        #expect(store.settings.mediaId == "1tb")
        #expect(store.settings.shootHours == 3.5)
        store.selectCamera(target.id)
        #expect(store.settings.modeId == remembered.modeId)
        #expect(store.settings.resolutionId == remembered.resolutionId)
        #expect(store.settings.codecId == remembered.codecId)
        #expect(store.settings.sensorFps == remembered.sensorFps)
        #expect(store.settings.sensorOverdrive == remembered.sensorOverdrive)
        #expect(store.settings.mediaId == "1tb")
        #expect(store.settings.shootHours == 3.5)
    }

    @Test("Missing, corrupt and future camera memory payloads fall back safely")
    func invalidCameraMemoryFallsBack() throws {
        let suite = "FFilm.CameraMemory.Invalid.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(Data("not-json".utf8), forKey: "fffilm.camera-settings-memory")
        let corrupt = CalculatorStore(defaults: defaults)
        #expect(corrupt.settings.cameraId == "alexa35")

        let payload = CameraSettingsMemoryPayload(version: CameraSettingsMemoryPayload.currentVersion + 1,
                                                  memories: ["alexa35": CameraSettingsMemory(settings: .default)])
        defaults.set(try JSONEncoder().encode(payload), forKey: "fffilm.camera-settings-memory")
        let future = CalculatorStore(defaults: defaults)
        #expect(future.settings == CalculatorEngine(catalog: future.catalog).normalized(.default))
    }

    @Test("Two stores keep independent window state while sharing the latest camera memory")
    func windowsDoNotOverwriteActiveState() throws {
        let suite = "FFFilm.CameraMemory.Windows.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = CalculatorStore(defaults: defaults)
        let second = CalculatorStore(defaults: defaults)
        first.selectCamera("venice2")
        let rememberedFPS = try #require(first.availableSensorFrameRates.last)
        first.selectSensorFps(rememberedFPS)
        let firstCamera = first.settings
        // Switching a second, already-open window must not write its stale
        // memory payload over the first window's Venice format edit.
        second.selectCamera("burano")
        let reopened = CalculatorStore(defaults: defaults)
        reopened.selectCamera("venice2")
        #expect(reopened.settings.sensorFps == rememberedFPS)

        second.selectCamera("venice2")
        second.setShootHours(2.25)
        #expect(first.settings == firstCamera)
        #expect(second.settings.shootHours == 2.25)
        #expect(second.settings.sensorFps == rememberedFPS)
        first.selectCamera("venice2")
        #expect(first.settings.shootHours == firstCamera.shootHours)
    }

    @Test("A shutter edit removes reset undo before it can replace the new input")
    func shutterEditInvalidatesResetUndo() throws {
        // Shutter preferences now persist; keep this regression independent of other tests.
        let suite = "FFFilm.ShutterUndo.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalculatorStore(defaults: defaults)
        store.setActiveView(.shutter)
        store.updateShutterSettings(172.8, at: \.angle)
        store.resetActiveView()
        #expect(store.resetUndoAvailable)
        store.updateShutterSettings(90.0, at: \.angle)
        #expect(!store.resetUndoAvailable)
        #expect(store.feedbackMessage == nil)
        store.undoReset()
        #expect(store.shutterSettings.angle == 90)
    }

    @Test("Reset preserves preferences and camera memory while undo stays observable")
    func resetUndo() async throws {
        let suite = "FFFilm.ResetUndo.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(StorageUnit.binary.rawValue, forKey: StorageUnit.preferenceKey)
        let store = CalculatorStore(defaults: defaults)
        store.selectMedia("1tb")
        store.setShootHours(4.5)
        let before = store.settings
        store.addCurrentToSummary()
        await confirmation("Reset enables undo") { changed in
            withObservationTracking { _ = store.resetUndoAvailable } onChange: { changed() }
            store.resetActiveView()
        }
        #expect(defaults.string(forKey: StorageUnit.preferenceKey) == StorageUnit.binary.rawValue)
        #expect(store.resetUndoAvailable)
        #expect(store.settings == CalculatorEngine(catalog: store.catalog).normalized(.default))
        #expect(store.summary.entries.count == 1)
        await confirmation("Undo consumes the snapshot") { changed in
            withObservationTracking { _ = store.resetUndoAvailable } onChange: { changed() }
            store.undoReset()
        }
        #expect(store.settings == before)
        #expect(!store.resetUndoAvailable)

        // Media and planned hours stay window-local by design, so only the
        // per-camera format memory survives the relaunch.
        let relaunched = CalculatorStore(defaults: defaults)
        relaunched.selectCamera(before.cameraId)
        #expect(relaunched.settings.cameraId == before.cameraId)
        #expect(relaunched.settings.modeId == before.modeId)
        #expect(relaunched.settings.resolutionId == before.resolutionId)
        #expect(relaunched.settings.codecId == before.codecId)
        #expect(relaunched.settings.sensorFps == before.sensorFps)
        #expect(relaunched.settings.sensorOverdrive == before.sensorOverdrive)

        store.resetActiveView()
        await confirmation("A new edit invalidates undo") { changed in
            withObservationTracking { _ = store.resetUndoAvailable } onChange: { changed() }
            store.setShootHours(2)
        }
        #expect(!store.resetUndoAvailable)
        store.undoReset()
        #expect(store.settings.shootHours == 2)

        store.resetActiveView()
        let original = store.settings
        store.editDuration("25")
        #expect(store.durationDraftPending && !store.canShareRecording)
        store.resetActiveView()
        #expect(store.settings == original && store.durationDraft == nil && store.canShareRecording)
        store.undoReset()
        #expect(store.durationDraft == "25" && !store.canShareRecording)
        store.applyConfiguration(original)
        #expect(store.durationDraft == nil && store.canShareRecording)
    }

    @Test("Reset undo restores only the camera memory it replaced, preserving another window's edits")
    func resetUndoMergesCameraMemory() throws {
        let suite = "FFFilm.ResetMemory.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = CalculatorStore(defaults: defaults)
        let defaultID = first.settings.cameraId
        first.selectSensorFps(48)
        let defaultMemory = first.settings
        first.selectCamera("venice2")
        first.setShootHours(2.5)
        let beforeReset = first.settings
        first.resetActiveView()

        let second = CalculatorStore(defaults: defaults)
        second.selectCamera("venice2")
        second.selectSensorFps(60)
        // VENICE 2 8.6K caps this format at 29.97. Only the accepted
        // adjustment is a persisted edit that the other window must preserve.
        #expect(second.settings.sensorFps == 29.97 && second.needsCadenceReview)
        #expect(!second.canShareRecording)
        second.confirmCadence()
        let otherWindowMemory = second.settings
        first.undoReset()
        #expect(first.settings == beforeReset)

        let reopened = CalculatorStore(defaults: defaults)
        #expect(reopened.settings.cameraId == defaultID)
        #expect(reopened.settings.sensorFps == defaultMemory.sensorFps)
        reopened.selectCamera("venice2")
        #expect(reopened.settings.sensorFps == otherWindowMemory.sensorFps)
        #expect(second.settings == otherWindowMemory)
    }

    @Test("Summary keeps duplicate setups, merges window edits and totals every entry")
    func summaryPersistsAndTotals() throws {
        let suite = "FFFilm.Summary.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalculatorStore(defaults: defaults)
        store.addCurrentToSummary()
        store.addCurrentToSummary()
        store.setShootHours(2)
        store.addCurrentToSummary()
        #expect(store.summary.entries.count == 3)
        #expect(store.summaryTotalGb == store.summaryItems.reduce(0) { $0 + $1.calculation.dayTotalGb })
        #expect(store.summaryItems[2].calculation.dayTotalGb == store.calculation.dayTotalGb)

        // Another window reads the same list and follows later additions without reopening it;
        // its removal survives this window's next addition.
        let other = CalculatorStore(defaults: defaults)
        #expect(other.summary.entries.map(\.id) == store.summary.entries.map(\.id))
        store.addCurrentToSummary()
        #expect(other.summary.entries.count == 4)
        #expect(store.summaryAdditions == 4)
        store.removeSummaryEntry(id: store.summary.entries[3].id)
        #expect(other.summary.entries.count == 3)
        other.removeSummaryEntry(id: other.summary.entries[0].id)
        store.addCurrentToSummary()
        #expect(store.summary.entries.count == 3)

        let firstDay = store.summary.activeDay
        let link = try #require(URL(string: store.configurationText))
        #expect(store.configuration(from: link) == store.settings)
        #expect(store.configuration(from: URL(string: store.configurationText + "&hours=2")!) == nil)
        store.summary.newDay(project: "Night unit", date: .now)
        #expect(other.summary.entries.isEmpty)
        store.recordingTask = .runtime
        store.recordingRig = "B"
        store.addCurrentToSummary()
        let card = try #require(store.summary.entries.first?.entry)
        #expect(card.rig == "B" && card.cardAllocation == true)
        #expect(store.summaryTotalGb == store.calculation.media.capacityGb)
        #expect(card.settings.shootHours == store.calculation.captureRuntimeHours)
        store.summary.edit(card.id, rig: "C", hours: 1)
        #expect(other.summary.entries.first?.entry?.rig == "C" && store.summaryTotalGb == store.calculation.media.capacityGb)
        let openDay = store.summary.activeDay
        store.summary.selectDay(firstDay)
        #expect(store.summary.entries.count == 3 && store.summary.activeDay.archivedUnit != nil)
        let archivedTotal = store.summaryTotalGb
        store.summary.refreshIfNeeded(returnToOpenDay: true)
        #expect(store.summary.activeDay.id == openDay.id && store.summary.entries.first?.entry?.rig == "C")
        #expect(store.summaryTotalGb == store.calculation.media.capacityGb)
        store.summary.selectDay(firstDay)
        #expect(store.summaryTotalGb == archivedTotal && store.summary.estimatedCount == 3)
        other.summary.renameDay("Second unit")
        other.addCurrentToSummary()
        #expect(store.summary.activeDay.id == firstDay.id)
        #expect(store.summary.entries.count == 3 && other.summary.entries.count == 2)
        #expect(store.readableSummary(storageUnit: .decimal).hasPrefix(firstDay.title))
        let archivedID = try #require(store.summary.entries.first?.id)
        store.removeSummaryEntry(id: archivedID)
        #expect(store.summary.entries.count == 3 && other.summary.entries.count == 2)
        // The open day changed in a different window while we read its predecessor.
        store.summary.refreshIfNeeded(returnToOpenDay: true)
        #expect(store.summary.activeDay.project == "Second unit")
        #expect(store.summary.entries == other.summary.entries && store.summaryTotalGb == other.summaryTotalGb)
        store.clearSummary(dayID: firstDay.id)
        #expect(store.summary.entries.count == 2)
        store.clearSummary(dayID: store.summary.activeDay.id)
        #expect(CalculatorStore(defaults: defaults).summary.entries.isEmpty)
    }

    @Test("Daily backup retains each allocation's copy count, proxy and reserve")
    func dailyBackupHandoff() throws {
        let suite = "FFFilm.DailyBackup.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalculatorStore(defaults: defaults)
        store.setShootHours(0)
        store.proxyDraft = "18"
        store.addCurrentToSummary()  // Two copies, each 20 GB with 10% free.
        let plan = try #require(store.summary.entries.first)
        store.recordingTask = .runtime
        store.reservePercent = 0
        store.backupCopies = 3
        store.selectMedia("1tb")
        store.addCurrentToSummary()  // Three 1 TB copies, no hidden capacity-page proxy.
        let reopened = CalculatorStore(defaults: defaults)
        let backup = try #require(reopened.summary.dailyBackup)
        #expect(backup.firstGb == 1020 && backup.allGb == 3040)
        #expect(reopened.readableSummary(storageUnit: .decimal).contains(DisplayFormat.compactStorage(3040)))
        store.summary.edit(plan.id, rig: "A", hours: 1)
        #expect(try #require(reopened.summary.dailyBackup).firstGb > 3000)
        store.removeSummaryEntry(id: plan.id)
        #expect(reopened.summary.dailyBackup?.allGb == 3000)

        // Thirty 52.65 GB takes fit exactly. Repeated binary additions used
        // to report a shortage even with the full 1,579.5 GB available.
        store.summary.newDay(project: "ProRes", date: .now)
        store.selectCamera("apple-prores")
        store.recordingTask = .capacity
        store.setShootHours(1)
        store.proxyDraft = ""
        store.backupCopies = 2
        store.destinationFreeDraft = "1579.5"
        for _ in 0..<30 { store.addCurrentToSummary() }
        let budget = try #require(reopened.summary.dailyBackup)
        #expect(store.summaryTotalGb == 1579.5 && reopened.summaryTotalGb == 1579.5)
        #expect(budget.firstGb == 1579.5 && budget.allGb == 3159)
        #expect(store.destinationWarning(requiredGb: budget.firstGb, unit: .decimal) == nil)
        store.destinationFreeDraft = "1579.499999999" // One byte short.
        #expect(store.destinationWarning(requiredGb: budget.firstGb, unit: .decimal) != nil)

        // An indexed row may be missing or unreadable by this version. Keep
        // both slots in order across writes without replacing the original bytes.
        let ids = store.summary.entries.map(\.id)
        let missingKey = "fffilm.recording-entry." + ids[0].uuidString
        let corruptKey = "fffilm.recording-entry." + ids[1].uuidString
        let original = try #require(defaults.data(forKey: missingKey))
        let unreadable = Data("not-json".utf8)
        defaults.removeObject(forKey: missingKey)
        defaults.set(unreadable, forKey: corruptKey)
        reopened.summary.refresh()
        #expect(reopened.summary.entries.map(\.id) == ids)
        #expect(reopened.summary.estimatedCount == 28 && reopened.summary.dailyBackup == nil)
        let partial = reopened.readableSummary(storageUnit: .decimal)
        #expect(partial.contains("28/30") && partial.contains(AppText.key("summary.unreadable")))
        #expect(partial.contains(ids[1].uuidString) && partial.contains(AppText.key("summary.backupUnavailable")))
        reopened.addCurrentToSummary()
        #expect(defaults.data(forKey: corruptKey) == unreadable && defaults.data(forKey: missingKey) == nil)
        #expect(store.summary.entries.prefix(30).map(\.id) == ids && store.summary.dailyBackup == nil)
        defaults.set(original, forKey: missingKey)
        store.summary.refresh()
        #expect(store.summary.estimatedCount == 30 && store.summary.dailyBackup == nil)
        store.removeSummaryEntry(id: ids[1])
        #expect(reopened.summary.entries.count == 30 && reopened.summary.dailyBackup != nil)
    }

    @Test("Backup drafts never hand off the last valid number after invalid input")
    func backupCapacityDrafts() throws {
        let suite = "FFFilm.BackupDrafts.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalculatorStore(defaults: defaults)
        store.setShootHours(1)
        store.proxyDraft = "241"
        store.destinationFreeDraft = "2500"
        // 2,009 GB of footage + 241 GB of proxies, keeping 10% free.
        #expect(store.destinationRequiredGb == 2_500 && store.canShareRecording)
        #expect(store.destinationWarning(requiredGb: 2_500, unit: .decimal) == nil)
        store.destinationFreeDraft = "2499"
        let warning = try #require(store.destinationWarning(requiredGb: 2_500, unit: .decimal))
        #expect(warning.contains("1 GB"))
        #expect(store.readableRecordingSummary(storageUnit: .decimal).contains(warning))
        #expect(store.destinationWarning(requiredGb: 2_500, unit: .binary)?.contains("MiB") == true)
        for invalid in ["241abc", "12.3.4", "12.", "-2", "nan", "1e309"] {
            store.proxyDraft = invalid
            #expect(store.destinationRequiredGb == nil && !store.canShareRecording)
            store.addCurrentToSummary()
        }
        store.proxyDraft = "241"
        store.destinationFreeDraft = "2499 GB"
        store.addCurrentToSummary()
        #expect(store.summary.entries.isEmpty && store.summaryAdditions == 0)
        store.recordingTask = .runtime
        store.addCurrentToSummary()
        #expect(store.summary.entries.first?.entry?.backup?.proxyGb == 0)
        store.recordingTask = .capacity
        #expect(!store.canShareRecording && store.destinationFreeDraft == "2499 GB")
        store.destinationFreeDraft = ""
        store.proxyDraft = ""
        #expect(store.canShareRecording && store.destinationFreeGb == nil)
        store.addCurrentToSummary()
        #expect(store.summary.entries.last?.entry?.backup?.proxyGb == 0)

        // The input and its copied label stay in decimal GB, even when
        // recorded footage and destination sizes are displayed in GiB.
        store.setShootHours(0)
        store.reservePercent = 0
        store.proxyDraft = "0.04"
        store.addCurrentToSummary()
        let proxy = AppText.key("plan.proxy") + " " + DisplayFormat.number(0.04, decimals: 2)
        #expect(store.destinationRequiredGb == 0.04)
        #expect(store.readableRecordingSummary(storageUnit: .binary).contains(proxy))
        store.proxyDraft = ""
        #expect(store.readableSummary(storageUnit: .decimal).contains(proxy))
    }

    @Test("One full card uses its nominal capacity and preserves multi-day runtime on handoff")
    func multiDayCardHandoff() throws {
        let suite = "FFFilm.MultiDayCard.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalculatorStore(defaults: defaults)
        store.selectCamera("apple-prores")
        store.selectMedia("16tb")
        store.recordingTask = .runtime
        // Full HD ProRes 422 at 24 fps is 117 Mb/s. 16 TB holds 1,094,017 whole seconds.
        #expect(store.calculation.sensorMbps == 117)
        #expect(DisplayFormat.hourlyRate(store.calculation.sensorGbPerHour, unit: .decimal) == DisplayFormat.number(52.65, decimals: 2))
        #expect(DisplayFormat.cardRuntime(store.calculation.captureRuntimeHours) == "12d 15:53:37")
        let required = try #require(store.destinationRequiredGb)
        #expect(abs(required - 17_777.77777778) < 0.000001)
        store.addCurrentToSummary()
        let reopened = CalculatorStore(defaults: defaults)
        let handoff = reopened.readableSummary(storageUnit: .decimal)
        #expect(reopened.summaryTotalGb == 16_000)
        #expect(reopened.summary.dailyBackup?.firstGb == required)
        #expect(handoff.contains(AppText.key("summary.oneCard")) && handoff.contains("12d 15:53:37"))
    }

    @Test("Legacy ARRI configuration links migrate known IDs without repairing invalid formats")
    func legacyConfigurationLinks() throws {
        let suite = "FFFilm.LegacyLink.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalculatorStore(defaults: defaults)
        func link(mode: String, resolution: String) throws -> URL {
            try #require(URL(string: "fffilm://configuration?camera=alexa35&mode=\(mode)&resolution=\(resolution)&codec=arriraw-hde&project=24&sensor=24&sensorOverdrive=false&media=2tb&hours=8"))
        }
        for (oldMode, resolution, newMode) in [("open-gate", "a35-open-1x1", "3k-square"), ("16x9", "a35-46k-16x9", "46k-16x9")] {
            let url = try link(mode: oldMode, resolution: resolution)
            let value = try #require(store.configuration(from: url))
            #expect(value.modeId == newMode && value.resolutionId == resolution && value.codecId == "arriraw")
        }
        let invalid = try link(mode: "unknown", resolution: "a35-open-1x1")
        #expect(store.configuration(from: invalid) == nil)
    }

    @Test("Cadence review applies to automatic capture adjustments and clears on explicit choices")
    func effectiveCaptureCadenceReview() throws {
        let suite = "FFFilm.CadenceReview.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalculatorStore(defaults: defaults)
        store.selectSensorFps(75)
        store.selectMedia("1tb")
        #expect(store.settings.sensorFps == 35 && store.needsCadenceReview && !store.canShareRecording)
        #expect(store.requestedCaptureFps == 75)
        store.selectMedia("2tb")
        #expect(store.canShareRecording && store.settings.sensorFps == 75)
        #expect(abs(store.calculation.captureRuntimeHours * 3_600 - 1075.2) < 0.001)
        store.selectMedia("1tb")
        #expect(store.requestedCaptureFps == 75 && !store.canShareRecording)
        #expect(abs(store.calculation.captureRuntimeHours * 3_600 - 1152) < 0.001)
        store.persistFormatSettings()
        #expect(CalculatorStore(defaults: defaults).settings.sensorFps == 75)
        store.resetActiveView()
        store.undoReset()
        #expect(store.requestedCaptureFps == 75)
        store.addCurrentToSummary()
        #expect(store.settings.sensorFps == 35 && store.needsCadenceReview && store.summary.entries.isEmpty)
        let proRes = try #require(store.catalog.cameras.first(where: { $0.isStandaloneProRes }))
        store.selectCamera(proRes.id)
        #expect(!store.needsCadenceReview)
        store.selectProjectFps(50)
        #expect(store.calculation.captureFps == 50 && store.canShareRecording)
        #expect(store.feedbackMessage == nil)
        store.selectCamera("alexa35")
        #expect(store.needsCadenceReview && store.settings.sensorFps == 35)
        store.confirmCadence()
        #expect(store.canShareRecording && CalculatorStore(defaults: defaults).settings.sensorFps == 35)
        let capacity = store.calculation.dayTotalGb
        store.selectMedia("2tb")
        #expect(store.settings.sensorFps == 35 && !store.needsCadenceReview)
        #expect(store.calculation.dayTotalGb == capacity)
        #expect(store.configuration(from: try #require(URL(string: store.configurationText))) == store.settings)
        store.selectSensorFps(75)
        store.selectMedia("1tb")
        store.selectSensorFps(25)
        store.selectMedia("2tb")
        #expect(store.canShareRecording && store.settings.sensorFps == 25)

        // An unconfigured camera inherits the request even after a second
        // tap on the same favorite. A saved format still wins on return.
        store.selectSensorFps(75)
        store.selectCamera("venice2")
        #expect(store.requestedCaptureFps == 75 && store.settings.sensorFps == 29.97)
        store.selectCamera("venice2")
        #expect(store.requestedCaptureFps == 75 && !store.canShareRecording)
        let remembered = CalculatorStore.rememberedSettings(cameraID: "venice2", base: .default,
                                                             defaults: defaults, catalog: store.catalog)
        #expect(remembered.sensorFps == 24)
        store.selectCamera("alexa35-xtreme")
        #expect(store.settings.sensorFps == 75 && store.canShareRecording)
        store.selectSensorFps(50)
        store.selectCamera("venice2")
        #expect(store.requestedCaptureFps == 50)
        store.selectCamera("alexa35")
        #expect(store.requestedCaptureFps == 75 && store.settings.sensorFps == 35)
    }

    @Test("Legacy entries migrate by shooting date and retain unavailable original IDs")
    func legacySummaryHandoff() throws {
        struct Legacy: Encodable { let version = 1; let entries: [SummaryEntry] }
        let namespace = "FFFilm.LegacySummary.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: namespace))
        defer { defaults.removePersistentDomain(forName: namespace) }
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: .now))
        var retired = CaptureSettings.default
        retired.cameraId = "retired-camera"
        retired.modeId = "legacy-mode"
        retired.resolutionId = "legacy-raster"
        retired.codecId = "legacy-codec"
        retired.shootHours = 1.5
        var square = CaptureSettings.default
        square.resolutionId = "a35-open-1x1"
        square.shootHours = 1
        let oldSquare = SummaryEntry(id: UUID(), settings: square, added: yesterday)
        let input = Legacy(entries: [
            SummaryEntry(id: UUID(), settings: .default, added: yesterday),
            oldSquare,
            SummaryEntry(id: UUID(), settings: retired, added: yesterday),
            SummaryEntry(id: UUID(), settings: retired, added: .now, rig: "B-cam")
        ])
        defaults.set(try JSONEncoder().encode(input), forKey: RecordingSummary.key)
        let store = CalculatorStore(defaults: defaults)
        #expect(store.summary.entries.count == 1 && store.summary.entries[0].snapshot == nil)
        let handoff = store.readableSummary(storageUnit: .decimal)
        #expect(handoff.contains(AppText.key("summary.unavailable")))
        #expect(!handoff.contains(DisplayFormat.compactStorage(0)))
        for detail in ["B-cam", "retired-camera", "legacy-mode", "legacy-raster", "legacy-codec", "01:30:00"] {
            #expect(handoff.contains(detail))
        }
        let unavailable = RecordingEstimate.summaryAnswer(defaults: defaults, catalog: store.catalog)
        #expect(unavailable.contains(String(localized: "intent.summary.unavailable")))
        #expect(!unavailable.contains(DisplayFormat.compactStorage(0)))
        store.addCurrentToSummary()
        let partial = RecordingEstimate.summaryAnswer(defaults: defaults, catalog: store.catalog)
        let subtotal = DisplayFormat.compactStorage(store.calculation.dayTotalGb)
        let partialAnswer = String(localized: "intent.summary.partial",
            defaultValue: "Estimates for \(1) of \(2) setups give a subtotal of \(subtotal).")
        #expect(partial.contains(partialAnswer))
        #expect(store.readableSummary(storageUnit: .decimal).contains("1/2"))
        #expect(store.summary.dailyBackup == nil)
        let archive = try #require(store.summary.days.first { $0.archivedUnit != nil })
        store.summary.selectDay(archive)
        #expect(store.summary.entries.count == 3)
        #expect(abs(try #require(store.summaryItems.last).calculation.dayTotalGb - 1304) < 0.001)
        store.summary.refreshIfNeeded(returnToOpenDay: true)
        #expect(store.summary.entries.count == 2 && store.summary.estimatedCount == 1)
        store.summary.selectDay(archive)
        #expect(store.summary.entries.count == 3 && store.summary.estimatedCount == 2)
        // Older v2 installations have already persisted the alias without a snapshot.
        defaults.set(try JSONEncoder().encode(oldSquare), forKey: "fffilm.recording-entry." + oldSquare.id.uuidString)
        store.summary.refresh()
        #expect(abs(try #require(store.summaryItems.last).calculation.dayTotalGb - 1304) < 0.001)
        #expect(store.summaryItems.first?.calculation.reconstructed == true)
        #expect(store.readableSummary(storageUnit: .decimal).contains("retired-camera"))
        #expect(CalculatorStore(defaults: defaults).summary.entries.count == 2)
    }

    @Test("Dial detents recalculate live but save camera and shutter memory once they settle")
    func dialDetentsPersistOnSettle() throws {
        let suite = "FFFilm.DialPersistence.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalculatorStore(defaults: defaults)
        let target = try #require(store.availableSensorFrameRates.first { $0 != store.settings.sensorFps })
        store.selectSensorFps(target, persisting: false)
        #expect(store.settings.sensorFps == target)
        #expect(CalculatorStore(defaults: defaults).settings.sensorFps != target)
        store.persistFormatSettings()
        #expect(CalculatorStore(defaults: defaults).settings.sensorFps == target)

        store.updateShutterSettings(50, at: \.sensorFps, persisting: false)
        #expect(store.shutterCalculation.exposure != nil)
        #expect(CalculatorStore(defaults: defaults).shutterSettings.sensorFps != 50)
        store.persistShutterChanges()
        #expect(CalculatorStore(defaults: defaults).shutterSettings.sensorFps == 50)
    }

    @Test("Siri answers use the camera's remembered format and the shared summary")
    func recordingEstimateAnswers() throws {
        let suite = "FFFilm.Intents.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalculatorStore(defaults: defaults)
        let target = try #require(store.catalog.cameras.first(where: { !$0.isStandaloneProRes && $0.id != store.settings.cameraId }))
        store.selectCamera(target.id)
        if let codec = store.availableCodecs.last { store.selectCodec(codec.id) }
        store.setShootHours(2)
        let expected = store.calculation

        let answer = RecordingEstimate.storageAnswer(cameraID: target.id, hours: 2, defaults: defaults, catalog: store.catalog)
        #expect(answer.contains(target.name))
        #expect(answer.contains(expected.codec.name))
        #expect(answer.contains("02:00:00"))
        #expect(answer.contains(DisplayFormat.compactStorage(expected.dayTotalGb)))
        let oneSecond = RecordingEstimate.storageAnswer(cameraID: target.id, hours: 1.0 / 3_600, defaults: defaults, catalog: store.catalog)
        #expect(oneSecond.contains("00:00:01"))
        for hours in [0.0, 0.5 / 3_600, 25] {
            // Siri accepts a minimum of one second and a maximum of one day.
            let invalid = RecordingEstimate.storageAnswer(cameraID: target.id, hours: hours, defaults: defaults, catalog: store.catalog)
            #expect(!invalid.contains(target.name))
        }

        #expect(RecordingEstimate.summaryAnswer(defaults: defaults, catalog: store.catalog) != answer)
        store.addCurrentToSummary()
        store.addCurrentToSummary()
        let summary = RecordingEstimate.summaryAnswer(defaults: defaults, catalog: store.catalog)
        #expect(summary.contains(DisplayFormat.compactStorage(expected.dayTotalGb * 2)))
    }

    @Test("Duration setters reject invalid values without creating a new result")
    func durationBounds() {
        let store = CalculatorStore()
        let original = store.settings.shootHours
        store.setShootHours(-1)
        store.setShootHours(24 + 1.0 / 3_600)
        store.setShootHours(.nan)
        #expect(store.settings.shootHours == original)
        store.setShootHours(6.75)
        #expect(store.settings.shootHours == 6.75)
        // The iOS duration wheel edits whole seconds, so one second and ten minutes are valid plans.
        store.setShootHours(1.0 / 3_600)
        #expect(store.settings.shootHours == 1.0 / 3_600)
        store.setShootHours(10.0 / 60)
        #expect(CalculatorEngine(catalog: store.catalog).normalized(store.settings).shootHours == 10.0 / 60)
        // 00:00:00 on the wheel is a valid plan that needs no storage.
        store.setShootHours(0)
        #expect(store.settings.shootHours == 0)
        #expect(store.calculation.dayTotalGb == 0)
    }

    @Test("Clock entry preserves the full card boundary and invalid drafts keep the last plan")
    func recordingDurationDraft() throws {
        let suite = "FFFilm.Duration.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalculatorStore(defaults: defaults)
        store.selectMedia("1tb")
        store.editDuration("0：28：00")
        #expect(store.durationDraftPending && !store.canShareRecording)
        store.commitDurationDraft()
        #expect(store.durationDraft == "00:28:00" && store.canShareRecording)
        #expect(store.calculation.requiredCards == 1)
        #expect(store.readableRecordingSummary(storageUnit: .decimal).contains("00:28:00"))
        store.editDuration("00:28:01")
        store.commitDurationDraft()
        #expect(store.calculation.requiredCards == 2)
        store.setShootHours(store.settings.shootHours + 0.25, preservingFormat: true)
        #expect(store.durationDraft == "00:43:01" && store.canShareRecording)
        store.setShootHours(store.settings.shootHours - 0.25, preservingFormat: true)
        #expect(store.durationDraft == "00:28:01")
        for invalid in ["", "1.", "1:30", "1:2:03", "01:60:00", "00:00:60", "24:00:00.001", "1:00:-1", "1:00: 1", "30", "1e1"] {
            store.editDuration(invalid)
            store.commitDurationDraft()
            #expect(store.durationDraft == invalid && !store.canShareRecording)
            #expect(store.settings.shootHours == 1_681.0 / 3_600)
        }
        store.editDuration("0.004")
        store.commitDurationDraft()
        #expect(store.settings.shootHours == 0.004 && store.canShareRecording)
        #expect(store.readableRecordingSummary(storageUnit: .decimal).contains("00:00:14.4"))
        store.editDuration("00:00:14.400")
        store.commitDurationDraft()
        #expect(store.durationDraft == "00:00:14.4" && store.canShareRecording)
        store.editDuration("24:00:00")
        store.commitDurationDraft()
        #expect(store.settings.shootHours == 24 && store.canShareRecording)
        store.editDuration("00:00:00")
        store.commitDurationDraft()
        #expect(store.calculation.requiredCards == 0 && store.canShareRecording)
    }

    @Test("Planning tasks preserve inputs and copy only the active answer")
    func independentRecordingTasks() throws {
        let suite = "FFFilm.Tasks.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalculatorStore(defaults: defaults)
        store.setShootHours(3.5)
        store.selectMedia("1tb")
        let settings = store.settings
        let capacity = store.calculation.dayTotalGb
        let runtime = store.calculation.captureRuntimeHours
        store.recordingTask = .runtime
        #expect(store.settings == settings)
        let summary = store.readableRecordingSummary(storageUnit: .decimal)
        #expect(summary.contains(DisplayFormat.cardRuntime(runtime)))
        #expect(!summary.contains("03:30:00"))
        // Planned hours never affect available recording time; media never affects required storage.
        store.setShootHours(7)
        #expect(store.calculation.captureRuntimeHours == runtime)
        store.recordingTask = .capacity
        store.selectMedia("2tb")
        #expect(store.calculation.dayTotalGb == capacity * 2)
        let capacitySummary = store.readableRecordingSummary(storageUnit: .decimal)
        #expect(capacitySummary.contains("07:00:00"))
        #expect(capacitySummary.contains("2 TB · " + AppText.cardChanges(7)))
        #expect(capacitySummary.contains("GB/h") && capacitySummary.contains("Mb/s") && capacitySummary.contains("fps"))
        #expect(store.readableRecordingSummary(storageUnit: .binary).contains("GiB/h"))
        #expect(!capacitySummary.contains("Media:"))
        #expect(!capacitySummary.contains("存储介质："))
    }

}

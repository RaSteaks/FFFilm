import Foundation
import Observation

/// Values printed on the handoff remain readable if a future catalog retires a mode.
struct RecordingSnapshot: Codable, Hashable {
    let cameraName, modeLabel, resolutionLabel, codecName, mediaLabel: String
    let captureFps, sensorGbPerHour, sensorMbps, captureRuntimeHours: Double
    var dayTotalGb: Double
    let standalone: Bool
    let unit: StorageUnit
    let basis: String
    var catalogRevision: String?
    var reconstructed: Bool?

    init(_ value: Calculation, unit: StorageUnit) {
        cameraName = value.camera.name; modeLabel = value.mode.label; resolutionLabel = value.resolution.label
        codecName = value.codec.name; mediaLabel = value.media.label; captureFps = value.captureFps
        sensorGbPerHour = value.sensorGbPerHour; sensorMbps = value.sensorMbps
        captureRuntimeHours = value.captureRuntimeHours; dayTotalGb = value.dayTotalGb
        standalone = value.camera.isStandaloneProRes; self.unit = unit; basis = value.rateBasis
        catalogRevision = CatalogData.referenceRevision
    }
}

/// Keep each setup's backup policy with its rate so later edits and archived
/// handoffs do not depend on the current window's planning controls.
struct RecordingBackupPlan: Codable, Hashable {
    let copies: Int
    let reservePercent: Int
    let proxyGb: Double

    func destinationGb(for recordedGb: Double) -> Double {
        (recordedGb + proxyGb) / (1 - Double(reservePercent) / 100)
    }
}

/// Keep the rounding lost at each addition, including when editing or removing
/// a larger row. An exact-fit disk should not appear short after many entries.
private struct StorageTotal {
    private var sum = 0.0
    private var correction = 0.0
    var gigabytes: Double { sum + correction }

    mutating func add(_ amount: Double) {
        let next = sum + amount
        // Neumaier summation recovers the residual from the larger operand.
        correction += abs(sum) >= abs(amount) ? (sum - next) + amount : (amount - next) + sum
        sum = next
    }
}

struct SummaryEntry: Codable, Identifiable, Hashable {
    let id: UUID
    var settings: CaptureSettings
    let added: Date
    var rig: String?
    var snapshot: RecordingSnapshot?
    var cardAllocation: Bool?
    var backup: RecordingBackupPlan?
}

/// An index slot survives even when its separately stored record cannot be
/// read. Only real entries are Codable, so a later edit cannot write a
/// placeholder over data that a newer app might still understand.
struct SummaryRow: Identifiable, Equatable {
    let id: UUID
    let entry: SummaryEntry?
    let indexID: String
    var snapshot: RecordingSnapshot? { entry?.snapshot }

    init(_ entry: SummaryEntry) {
        id = entry.id
        self.entry = entry
        indexID = entry.id.uuidString
    }

    init(unreadable indexID: String, id: UUID) {
        self.id = id
        entry = nil
        self.indexID = indexID
    }
}

struct SummaryItem: Identifiable {
    let entry: SummaryEntry
    let calculation: RecordingSnapshot
    var id: UUID { entry.id }
}

struct ShootingDay: Codable, Identifiable, Equatable {
    let id: UUID
    var project: String
    let date: Date
    var archivedUnit: StorageUnit?
    var followsCalendar: Bool?
    var title: String { [project, date.formatted(date: .abbreviated, time: .omitted)].filter { !$0.isEmpty }.joined(separator: " · ") }
}

/// Store each immutable estimate separately. An addition updates one row and the day's index;
/// opening another window or Siri reads the same index, including changes from other processes.
@MainActor @Observable final class RecordingSummary {
    static let key = "fffilm.recording-summary-v1"
    static let daysKey = "fffilm.recording-days-v2"
    static let didChange = Notification.Name("FFFilmRecordingSummaryDidChange")
    private struct Book: Codable { var days: [ShootingDay]; var active: UUID; var accessed: Date }
    private struct Legacy: Codable { let version: Int; let entries: [SummaryEntry] }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let engine: CalculatorEngine
    @ObservationIgnored private var observer: NSObjectProtocol?
    private(set) var days: [ShootingDay] = []
    private(set) var activeDay: ShootingDay
    private(set) var entries: [SummaryRow] = []
    private var recorded = StorageTotal()
    var totalGb: Double { recorded.gigabytes }
    @ObservationIgnored private var lastRevision: String?
    private let revisionKey = "fffilm.recording-revision-v2"
    @ObservationIgnored private var refreshedDate = Date.now
    // Keep just the previous day's copy-on-write rows and its compensated sum.
    // Revisiting a handoff must restore the exact total, including rounding residuals.
    @ObservationIgnored private var previousDay: (id: UUID, entries: [SummaryRow], recorded: StorageTotal, unavailable: Int)?

    func refreshIfNeeded(returnToOpenDay: Bool = false) {
        if lastRevision != defaults.string(forKey: revisionKey) || !Calendar.current.isDateInToday(refreshedDate) {
            refresh(returnToOpenDay: returnToOpenDay)
        } else if returnToOpenDay, activeDay.archivedUnit != nil,
                  let openDay = days.first(where: { $0.archivedUnit == nil }) {
            display(openDay)
        }
    }
    private var indexKey: String { "fffilm.recording-index." + activeDay.id.uuidString }
    private func rowKey(_ id: UUID) -> String { "fffilm.recording-entry." + id.uuidString }
    var items: [SummaryItem] {
        entries.compactMap { row in
            guard let entry = row.entry, let snapshot = entry.snapshot else { return nil }
            return SummaryItem(entry: entry, calculation: snapshot)
        }
    }
    // Missing estimates can only come from saved rows. Keep the live rate
    // readout constant-time while the operator scrolls a dial.
    private var unavailableCount = 0
    var estimatedCount: Int { entries.count - unavailableCount }

    /// With different copy counts the first destination holds one copy of every
    /// setup. Never present an incomplete day as a safe backup budget.
    var dailyBackup: (firstGb: Double, allGb: Double)? {
        guard !entries.isEmpty else { return nil }
        var first = StorageTotal(), all = StorageTotal()
        for row in entries {
            guard let snapshot = row.snapshot, let backup = row.entry?.backup else { return nil }
            let size = backup.destinationGb(for: snapshot.dayTotalGb)
            first.add(size)
            all.add(size * Double(backup.copies))
        }
        guard first.gigabytes.isFinite, all.gigabytes.isFinite else { return nil }
        return (first.gigabytes, all.gigabytes)
    }

    init(defaults: UserDefaults, engine: CalculatorEngine) {
        self.defaults = defaults; self.engine = engine
        activeDay = ShootingDay(id: UUID(), project: "", date: .now)
        refresh()
        observer = NotificationCenter.default.addObserver(forName: Self.didChange, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, note.object as AnyObject? !== self,
                      note.userInfo?["defaults"] as AnyObject? === self.defaults else { return }
                self.refresh()
            }
        }
    }
    isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func refresh(returnToOpenDay: Bool = false) {
        // A different window or process may have edited either cached day.
        previousDay = nil
        lastRevision = defaults.string(forKey: revisionKey); refreshedDate = .now
        if let data = defaults.data(forKey: Self.daysKey),
           let book = try? JSONDecoder().decode(Book.self, from: data),
           let day = book.days.first(where: { $0.id == book.active }) {
            // Other windows may change the book while this window is reading an archived handoff.
            let selectedArchive = !returnToOpenDay && activeDay.archivedUnit != nil
                ? book.days.first(where: { $0.id == activeDay.id }) : nil
            days = book.days
            if day.followsCalendar != false, !Calendar.current.isDateInToday(book.accessed) {
                newDay(project: day.project, date: .now, followsCalendar: true)
            } else {
                activeDay = day
            }
            if let selectedArchive { activeDay = selectedArchive }
        } else {
            days = [activeDay]
            if let data = defaults.data(forKey: Self.key),
               let legacy = try? JSONDecoder().decode(Legacy.self, from: data), legacy.version == 1 {
                // v1 recorded inputs only. Preserve unknown camera IDs for manual reconciliation.
                var ids = Set<UUID>()
                let today = activeDay
                let grouped = Dictionary(grouping: legacy.entries.filter { ids.insert($0.id).inserted }) {
                    Calendar.current.startOfDay(for: $0.added)
                }
                for date in grouped.keys.sorted() {
                    if Calendar.current.isDateInToday(date) { activeDay = today }
                    else {
                        activeDay = ShootingDay(id: UUID(), project: "", date: date, archivedUnit: storedUnit)
                        days.append(activeDay)
                    }
                    entries = grouped[date, default: []].map { original in
                        let entry = reconstruct(original)
                        write(entry)
                        return SummaryRow(entry)
                    }
                    writeIndex()
                }
                activeDay = today
            }
            writeBook()
        }
        readEntries()
    }

    private func reconstruct(_ original: SummaryEntry) -> SummaryEntry {
        // Only explicit catalog aliases are safe. Normalization must never silently
        // substitute a different camera, format, card or cadence in a historical row.
        let settings = engine.migratingLegacyIdentifiers(original.settings)
        guard original.snapshot == nil, engine.normalized(settings) == settings else { return original }
        let result = engine.calculate(settings: settings)
        guard result.hasEstimate else { return original }
        var entry = original
        entry.snapshot = RecordingSnapshot(result, unit: activeDay.archivedUnit ?? storedUnit)
        entry.snapshot?.reconstructed = true
        return entry
    }

    private func readEntries() {
        let ids = defaults.stringArray(forKey: indexKey) ?? []
        let decoder = JSONDecoder()
        entries = ids.map { id in
            // Preserve the original index even for a malformed key. A temporary
            // identity lets the user remove that row without inventing a record.
            guard let uuid = UUID(uuidString: id) else { return SummaryRow(unreadable: id, id: UUID()) }
            guard let data = defaults.data(forKey: rowKey(uuid)),
                  let entry = try? decoder.decode(SummaryEntry.self, from: data), entry.id == uuid else {
                return SummaryRow(unreadable: id, id: uuid)
            }
            // Repair already migrated v2 rows on first access, including archived days.
            guard entry.snapshot == nil, engine.migratingLegacyIdentifiers(entry.settings) != entry.settings else {
                return SummaryRow(entry)
            }
            let repaired = reconstruct(entry)
            if repaired.snapshot != nil { write(repaired) }
            return SummaryRow(repaired)
        }
        recorded = entries.reduce(into: StorageTotal()) { $0.add($1.snapshot?.dayTotalGb ?? 0) }
        unavailableCount = entries.count { $0.snapshot == nil }
    }

    private var storedUnit: StorageUnit {
        defaults.string(forKey: StorageUnit.preferenceKey).flatMap(StorageUnit.init(rawValue:)) ?? .decimal
    }

    func newDay(project: String, date: Date, followsCalendar: Bool = false) {
        // Starting a new sheet seals the previous handoff, including its presentation unit.
        for index in days.indices where days[index].archivedUnit == nil { days[index].archivedUnit = storedUnit }
        activeDay = ShootingDay(id: UUID(), project: project.trimmingCharacters(in: .whitespacesAndNewlines), date: date, followsCalendar: followsCalendar)
        days.append(activeDay); entries = []; recorded = StorageTotal(); unavailableCount = 0
        writeBook(); notify()
    }

    func renameDay(_ name: String) {
        guard activeDay.archivedUnit == nil else { return }
        refreshIfNeeded()
        guard let i = days.firstIndex(where: { $0.id == activeDay.id }) else { return }
        activeDay.project = name.trimmingCharacters(in: .whitespacesAndNewlines)
        days[i] = activeDay; writeBook(); notify()
    }

    func selectDay(_ day: ShootingDay) {
        refreshIfNeeded()
        guard day.id != activeDay.id, let stored = days.first(where: { $0.id == day.id }) else { return }
        display(stored)
    }

    // Browsing an archive is local; other operators and Siri continue using the open day.
    private func display(_ day: ShootingDay) {
        let cached = previousDay
        previousDay = (activeDay.id, entries, recorded, unavailableCount)
        activeDay = day
        if let cached, cached.id == day.id {
            entries = cached.entries
            recorded = cached.recorded
            unavailableCount = cached.unavailable
        } else {
            readEntries()
        }
    }

    func add(_ settings: CaptureSettings, card: Bool = false, rig: String = "", backup: RecordingBackupPlan? = nil) {
        guard activeDay.archivedUnit == nil else { return }
        refreshIfNeeded()
        let result = engine.calculate(settings: settings)
        guard result.hasEstimate else { return }
        var snapshot = RecordingSnapshot(result, unit: storedUnit)
        var saved = settings
        if card {
            // Allocate the visible card's nominal capacity, even when its runtime exceeds 24 hours.
            snapshot.dayTotalGb = result.media.capacityGb
            saved.shootHours = result.captureRuntimeHours
        }
        let entry = SummaryEntry(id: UUID(), settings: saved, added: .now, rig: rig, snapshot: snapshot,
                                 cardAllocation: card, backup: backup)
        write(entry); entries.append(SummaryRow(entry)); recorded.add(snapshot.dayTotalGb)
        writeIndex(); notify()
    }

    func edit(_ id: UUID, rig: String, hours: Double) {
        guard activeDay.archivedUnit == nil else { return }
        refreshIfNeeded()
        guard let index = entries.firstIndex(where: { $0.id == id }),
              var entry = entries[index].entry, var snapshot = entry.snapshot else { return }
        if entry.cardAllocation != true {
            guard hours.isFinite, CaptureSettings.shootHoursRange.contains(hours) else { return }
            recorded.add(-snapshot.dayTotalGb)
            snapshot.dayTotalGb = hours * snapshot.sensorGbPerHour
            entry.settings.shootHours = hours
            entry.snapshot = snapshot; recorded.add(snapshot.dayTotalGb)
        }
        entry.rig = rig
        entries[index] = SummaryRow(entry)
        write(entry); notify()
    }

    func remove(_ id: UUID) {
        guard activeDay.archivedUnit == nil else { return }
        refreshIfNeeded()
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if let snapshot = entries.remove(at: index).snapshot { recorded.add(-snapshot.dayTotalGb) }
        else { unavailableCount -= 1 }
        if estimatedCount == 0 { recorded = StorageTotal() }
        writeIndex(); defaults.removeObject(forKey: rowKey(id)); notify()
    }

    func clear(dayID: UUID) {
        refreshIfNeeded()
        // A different window or midnight rollover can switch the open day
        // between showing a destructive confirmation and accepting it.
        guard activeDay.id == dayID, activeDay.archivedUnit == nil else { return }
        let removed = entries
        entries = []; recorded = StorageTotal(); unavailableCount = 0; writeIndex()
        for entry in removed { defaults.removeObject(forKey: rowKey(entry.id)) }
        notify()
    }

    private func write(_ entry: SummaryEntry) {
        if let data = try? JSONEncoder().encode(entry) { defaults.set(data, forKey: rowKey(entry.id)) }
    }
    private func writeBook() {
        if let data = try? JSONEncoder().encode(Book(days: days, active: activeDay.id, accessed: .now)) {
            defaults.set(data, forKey: Self.daysKey)
        }
    }
    private func writeIndex() { defaults.set(entries.map(\.indexID), forKey: indexKey) }
    private func notify() {
        lastRevision = UUID().uuidString
        defaults.set(lastRevision, forKey: revisionKey)
        NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["defaults": defaults])
    }
}

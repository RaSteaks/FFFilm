import Foundation
import Observation

enum ShutterRigID: String, CaseIterable, Codable, Identifiable {
    case a = "A", b = "B", c = "C"
    var id: String { rawValue }
}

struct ShutterRig: Codable, Equatable, Identifiable {
    let id: ShutterRigID
    var cameraLabel = ""
    var settings: ShutterSettings
}

/// A snapshot binds notes and user-reported field checks to the exact settings checked.
/// Restoring it never certifies a new lighting environment or changes the calculation model.
struct ShutterRecord: Codable, Hashable, Identifiable {
    let id: UUID
    let rig: ShutterRigID
    var title: String
    let cameraLabel: String
    let settings: ShutterSettings
    var date: Date
    var fieldChecked = false
    var conditions = ""

    var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && ShutterSettingsMemory(settings: settings).isValid
            && (!fieldChecked || !conditions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && date.timeIntervalSince1970.isFinite
    }

    func matches(_ other: Self) -> Bool {
        rig == other.rig && cameraLabel == other.cameraLabel && settings == other.settings && fieldChecked == other.fieldChecked && conditions == other.conditions
    }
}

@Observable
final class ShutterWorkspace {
    static let rigsKey = "fffilm.shutter-rigs-v1"
    static let libraryKey = "fffilm.shutter-library-v1"
    static let recentLimit = 12
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var selectedRig: ShutterRigID
    private(set) var rigs: [ShutterRig]
    // The calculator and rig switcher need only the three rigs. Decode the
    // potentially much larger history on first use, once per saved payload.
    private var libraryData: Data?
    @ObservationIgnored private var decodedLibrary: Library?
    private var library: Library {
        let data = libraryData
        if let decodedLibrary { return decodedLibrary }
        let value = Self.decodeLibrary(data)
        decodedLibrary = value
        return value
    }
    var recent: [ShutterRecord] { library.recent }
    var saved: [ShutterRecord] { library.saved }

    private struct RigMemory: Codable {
        var version = 1
        var selected: ShutterRigID
        var rigs: [ShutterRig]
        var isValid: Bool {
            version == 1 && rigs.count == ShutterRigID.allCases.count
                && Set(rigs.map(\.id)).count == rigs.count
                && rigs.allSatisfy { ShutterSettingsMemory(settings: $0.settings).isValid }
        }
    }
    private struct Library: Codable {
        var version = 1
        var recent: [ShutterRecord] = []
        var saved: [ShutterRecord] = []
    }

    init(defaults: UserDefaults, migrating settings: ShutterSettings) {
        self.defaults = defaults
        if let memory = Self.loadRigs(defaults) {
            selectedRig = memory.selected; rigs = memory.rigs
        } else {
            selectedRig = .a
            rigs = ShutterRigID.allCases.map { ShutterRig(id: $0, settings: $0 == .a ? settings : .default) }
        }
        libraryData = defaults.data(forKey: Self.libraryKey)
    }

    var active: ShutterRig { rigs.first { $0.id == selectedRig }! }

    func select(_ id: ShutterRigID) {
        // Refresh the incoming slot only; another window's current editor remains independent.
        let latest = Self.loadRigs(defaults)
        if let incoming = latest?.rigs.first(where: { $0.id == id }),
           let index = rigs.firstIndex(where: { $0.id == id }) { rigs[index] = incoming }
        selectedRig = id
        persistActiveRig(merging: latest)
    }

    func update(settings: ShutterSettings, cameraLabel: String? = nil) {
        guard ShutterSettingsMemory(settings: settings).isValid,
              let index = rigs.firstIndex(where: { $0.id == selectedRig }) else { return }
        rigs[index].settings = settings
        if let cameraLabel { rigs[index].cameraLabel = cameraLabel.trimmingCharacters(in: .whitespacesAndNewlines) }
        persistActiveRig(merging: Self.loadRigs(defaults))
    }

    private static func loadRigs(_ defaults: UserDefaults) -> RigMemory? {
        guard let data = defaults.data(forKey: rigsKey),
              let memory = try? JSONDecoder().decode(RigMemory.self, from: data), memory.isValid else { return nil }
        return memory
    }

    private func persistActiveRig(merging latest: RigMemory?) {
        var memory = latest ?? RigMemory(selected: selectedRig, rigs: rigs)
        guard let index = memory.rigs.firstIndex(where: { $0.id == selectedRig }) else { return }
        // Merge only the edited slot so a stale window cannot overwrite another rig's setup.
        memory.rigs[index] = active
        memory.selected = selectedRig
        if let data = try? JSONEncoder().encode(memory) { defaults.set(data, forKey: Self.rigsKey) }
    }

    func refreshLibrary() {
        let latest = defaults.data(forKey: Self.libraryKey)
        guard latest != libraryData else { return }
        decodedLibrary = nil
        libraryData = latest
    }

    func remember(_ record: ShutterRecord) {
        guard record.isValid else { return }
        refreshLibrary()
        var updated = library
        if updated.recent.first?.matches(record) == true { return }
        updated.recent.removeAll { $0.matches(record) }
        updated.recent.insert(record, at: 0)
        updated.recent = Array(updated.recent.prefix(Self.recentLimit))
        persistLibrary(updated)
    }

    func save(_ record: ShutterRecord) {
        guard record.isValid else { return }
        refreshLibrary()
        var updated = library
        updated.saved.removeAll { $0.id == record.id }
        updated.saved.insert(record, at: 0)
        persistLibrary(updated)
    }

    func deleteSaved(_ id: UUID) {
        refreshLibrary()
        var updated = library
        updated.saved.removeAll { $0.id == id }
        persistLibrary(updated)
    }

    private func persistLibrary(_ updated: Library) {
        if let data = try? JSONEncoder().encode(updated) {
            decodedLibrary = updated
            libraryData = data
            defaults.set(data, forKey: Self.libraryKey)
        }
    }

    private static func decodeLibrary(_ data: Data?) -> Library {
        guard let data,
              var library = try? JSONDecoder().decode(Library.self, from: data), library.version == 1 else { return Library() }
        func valid(_ records: [ShutterRecord]) -> [ShutterRecord] {
            var ids = Set<UUID>()
            return records.filter { $0.isValid && ids.insert($0.id).inserted }
        }
        library.recent = Array(valid(library.recent).prefix(recentLimit))
        library.saved = valid(library.saved)
        return library
    }
}

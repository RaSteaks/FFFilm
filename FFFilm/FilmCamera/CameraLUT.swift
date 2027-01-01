#if os(iOS)
import CoreImage
import Observation
import simd

/// Stable roll identity for a built-in film or a named user table. A rename
/// updates the label without moving exposures to a different counter.
nonisolated enum CameraLook: Identifiable, Hashable, Sendable {
    case stock(FilmStock)
    case lut(UUID, String)

    var id: String {
        switch self {
        case .stock(let stock): stock.rawValue
        case .lut(let id, _): "lut-" + id.uuidString
        }
    }

    var name: String {
        switch self {
        case .stock(let stock): stock.name
        case .lut(_, let name): name
        }
    }

    var spoken: String {
        switch self {
        case .stock(let stock): stock.brand + " " + stock.name
        case .lut: "3D LUT " + name
        }
    }
}

/// The library and photo journal store only the descriptor. The active style
/// holds immutable half-float nodes, shared by finder frames and the shutter.
nonisolated struct CameraLUT: Identifiable, Equatable, Codable, Sendable {
    enum Failure: Error { case format, name }
    enum Input: String, CaseIterable, Codable, Sendable {
        case appleLog, appleLog2, linearBT2020, rec709, displayP3, sRGB

        var label: String {
            switch self {
            case .appleLog: "Apple Log (BT.2020)"
            case .appleLog2: "Apple Log 2 (Apple Gamut)"
            case .linearBT2020: "Linear BT.2020"
            case .rec709: "Rec.709"
            case .displayP3: "Display P3"
            case .sRGB: "sRGB"
            }
        }
    }

    // A standalone LUT must deliver display colours. Log-to-Log tables
    // would require an additional viewing transform after the lookup.
    enum Output: String, CaseIterable, Codable, Sendable {
        case rec709, displayP3, sRGB

        var label: String {
            switch self {
            case .rec709: "Rec.709"
            case .displayP3: "Display P3"
            case .sRGB: "sRGB"
            }
        }

        var colorSpace: CGColorSpace {
            switch self {
            case .rec709: CameraLUT.rec709
            case .displayP3: CameraColor.display
            case .sRGB: CameraLUT.sRGB
            }
        }
    }

    struct Conversion: Codable, Hashable, Sendable {
        let input: Input
        let output: Output
        static let appleLogToRec709 = Self(input: .appleLog, output: .rec709)
        var label: String { input.label + " → " + output.label }
    }

    enum Profile: String, Codable, Sendable {
        // Older shutter journals applied a look to the film print before
        // or after the built-in view. Never reinterpret their source light.
        case printLogToRec709
        case appleLogToAppleLog
        case archivedLogToRec709 = "appleLogToRec709"
    }
    let id: UUID
    var name: String
    var look: CameraLook { .lut(id, name) }
    let side: Int
    let minimum: SIMD3<Float>
    let maximum: SIMD3<Float>
    // New jobs carry the complete conversion. The old profile key is only
    // for replay, with both keys absent on the initial sRGB implementation.
    fileprivate(set) var conversion: Conversion?
    fileprivate(set) var profile: Profile?
    var isLegacy: Bool { conversion == nil }
    private(set) var pixels: Data?
    private enum CodingKeys: CodingKey { case id, name, side, minimum, maximum, conversion, profile }
    private static let sizes = 2...65
    private static let byteLimit = 16 * 1024 * 1024
    private static let legacyAppleLog = CameraColor.curve(CameraColor.encode)
    private static let rec709 = CGColorSpace(name: CGColorSpace.itur_709)!
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    static let snapshot = "filter.rgba16f"

    var descriptor: Self {
        var copy = self
        copy.pixels = nil
        return copy
    }

    /// Security-scoped access ends before the user names the style. No provider
    /// URL, bookmark or permission is needed again after import.
    @concurrent static func read(_ url: URL) async throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard url.pathExtension.lowercased() == "cube" else { throw Failure.format }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: byteLimit + 1), data.count <= byteLimit,
              let text = String(data: data, encoding: .utf8) else { throw Failure.format }
        return try parse(text, name: url.deletingPathExtension().lastPathComponent)
    }

    static func parse(_ text: String, name: String, conversion: Conversion = .appleLogToRec709) throws -> Self {
        var lines = text.drop(while: { $0 == "\u{FEFF}" })
        var side = 0
        var lower: SIMD3<Float>?
        var upper: SIMD3<Float>?
        var nodes = [SIMD4<Float16>]()
        // Consume one line at a time. Splitting a 65³ file into an array of
        // strings would retain hundreds of thousands of temporary values.
        while !lines.isEmpty {
            let line = lines.prefix { !$0.isNewline }
            lines = lines[line.endIndex...].dropFirst()
            // Leave room for a fifth (invalid) field. Swift keeps the unsplit
            // tail verbatim, including whitespace before a trailing comment.
            let fields = line.prefix { $0 != "#" }.split(maxSplits: 5, whereSeparator: \.isWhitespace)
            guard let key = fields.first else { continue }
            func triplet(_ values: ArraySlice<Substring>) throws -> SIMD3<Float> {
                guard values.count == 3, let r = Float(values[values.startIndex]),
                      let g = Float(values[values.startIndex + 1]), let b = Float(values[values.startIndex + 2]),
                      r.isFinite, g.isFinite, b.isFinite else { throw Failure.format }
                return SIMD3(r, g, b)
            }
            switch key {
            case "TITLE" where nodes.isEmpty:
                continue
            case "LUT_3D_SIZE" where nodes.isEmpty && side == 0:
                guard fields.count == 2, let n = Int(fields[1]), sizes.contains(n) else { throw Failure.format }
                side = n
                nodes.reserveCapacity(n * n * n)
            case "DOMAIN_MIN" where nodes.isEmpty && lower == nil:
                lower = try triplet(fields.dropFirst())
            case "DOMAIN_MAX" where nodes.isEmpty && upper == nil:
                upper = try triplet(fields.dropFirst())
            case "LUT_3D_INPUT_RANGE" where nodes.isEmpty && lower == nil && upper == nil:
                guard fields.count == 3, let low = Float(fields[1]), let high = Float(fields[2]),
                      low.isFinite, high.isFinite else { throw Failure.format }
                lower = SIMD3(repeating: low)
                upper = SIMD3(repeating: high)
            default:
                // The .cube order is red-fastest, exactly the Metal filmLookup
                // layout. Reject 1D shapers and unknown directives, never skip them.
                guard nodes.count < side * side * side else { throw Failure.format }
                let rgb = SIMD3<Float16>(try triplet(fields[...]))
                guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else { throw Failure.format }
                nodes.append(SIMD4(rgb, 1))
            }
        }
        let minimum = lower ?? .zero
        let maximum = upper ?? .one
        let span = maximum - minimum
        guard side > 0, nodes.count == side * side * side,
              span.min() > 0, span.max().isFinite, (1 / span.min()).isFinite else { throw Failure.format }
        return Self(id: UUID(), name: name, side: side, minimum: minimum, maximum: maximum, conversion: conversion,
                    pixels: nodes.withUnsafeBytes { Data($0) })
    }

    func loaded(from file: URL) throws -> Self {
        var copy = self
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard Self.sizes.contains(side), data.count == side * side * side * 8 else { throw Failure.format }
        copy.pixels = data
        return copy
    }

    func cube() throws -> FilmCube {
        guard let pixels else { throw CameraPhotoError.processing }
        if isLegacy && (profile == nil || profile == .archivedLogToRec709) {
            return try FilmCube(rgbaHalf: pixels, side: side)
        }
        func vector(_ rgb: SIMD3<Float>) -> CIVector {
            CIVector(x: CGFloat(rgb.x), y: CGFloat(rgb.y), z: CGFloat(rgb.z), w: 0)
        }
        let kernels = try FilmKernels.shared.get()
        let kernel: CIKernel
        switch conversion?.input {
        case .appleLog, .appleLog2: kernel = kernels.logOutput
        case .linearBT2020, .rec709, .displayP3, .sRGB: kernel = kernels.rgbOutput
        case nil: kernel = profile == .appleLogToAppleLog ? kernels.appleLogLook : kernels.logOutput
        }
        return try FilmCube(rgbaHalf: pixels, side: side, kernel: kernel,
                            inputDomain: (vector(minimum), vector(1 / (maximum - minimum))))
    }

    /// New shots use scene-linear BT.2020 and the LUT's own SDR rendering.
    /// The renderer supplies print or viewed light only for archived shots.
    func apply(_ image: CIImage, cube: FilmCube) throws -> CIImage {
        if let conversion {
            let encoded: CIImage?
            switch conversion.input {
            case .appleLog, .linearBT2020: encoded = image
            case .appleLog2: encoded = CameraColor.appleGamutLight(image)
            case .rec709: encoded = image.matchedFromWorkingSpace(to: Self.rec709)
            case .displayP3: encoded = image.matchedFromWorkingSpace(to: CameraColor.display)
            case .sRGB: encoded = image.matchedFromWorkingSpace(to: Self.sRGB)
            }
            guard let encoded, let output = try cube.apply(encoded).matchedToWorkingSpace(from: conversion.output.colorSpace) else {
                throw CameraPhotoError.processing
            }
            return output
        }
        return try replay(image, cube: cube)
    }

    private func replay(_ image: CIImage, cube: FilmCube) throws -> CIImage {
        var input: CIImage
        let outputSpace: CGColorSpace
        switch profile {
        case .appleLogToAppleLog:
            return try cube.apply(image)
        case .printLogToRec709:
            guard let viewed = try cube.apply(image).matchedToWorkingSpace(from: Self.rec709) else {
                throw CameraPhotoError.processing
            }
            return viewed
        case .archivedLogToRec709:
            input = image.applyingFilter("CIColorCurves", parameters: [
                "inputColorSpace": CameraColor.working, "inputCurvesDomain": CameraColor.curvesDomain,
                "inputCurvesData": Self.legacyAppleLog
            ])
            outputSpace = Self.rec709
        case nil:
            guard let legacy = image.matchedFromWorkingSpace(to: Self.sRGB) else {
                throw CameraPhotoError.processing
            }
            input = legacy
            outputSpace = Self.sRGB
        }
        // Only replay uses a separate domain matrix. Current kernels bind
        // the domain to the cube and apply it in the declared input space.
        if minimum != .zero || maximum != .one {
            let scale = 1 / (maximum - minimum)
            let offset = -minimum * scale
            input = input.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(scale.x), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: CGFloat(scale.y), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(scale.z), w: 0),
                "inputBiasVector": CIVector(x: CGFloat(offset.x), y: CGFloat(offset.y), z: CGFloat(offset.z), w: 0)
            ])
        }
        guard let output = try cube.apply(input).matchedToWorkingSpace(from: outputSpace) else {
            throw CameraPhotoError.processing
        }
        return output
    }
}

/// Names can change, but each ID always refers to the same cube. Only the
/// selected table is loaded, regardless of the number of imported styles.
@MainActor @Observable
final class CameraLUTLibrary {
    private let root: URL
    private let defaults: UserDefaults
    private static let listKey = "fffilm.camera.luts.v1"
    private static let selectedKey = "fffilm.camera.lut.selected"
    private(set) var items: [CameraLUT]
    @ObservationIgnored var selectionDidChange: (() -> Void)?
    private(set) var selected: CameraLUT? {
        didSet {
            if oldValue?.id != selected?.id || oldValue?.name != selected?.name { selectionDidChange?() }
        }
    }

    init(defaults: UserDefaults, root: URL) {
        self.defaults = defaults
        self.root = root
        items = defaults.data(forKey: Self.listKey).flatMap { try? JSONDecoder().decode([CameraLUT].self, from: $0) } ?? []
        // Both generations of conversion tables can render camera light.
        // Only upgrade the library, never snapshots in saved jobs.
        for index in items.indices where items[index].profile == .archivedLogToRec709 || items[index].profile == .printLogToRec709 {
            items[index].conversion = .appleLogToRec709
            items[index].profile = nil
        }
        if let item = items.first(where: { $0.id.uuidString == defaults.string(forKey: Self.selectedKey) }) {
            // A missing file must not disable the camera. Keep its list entry
            // so it can be removed or retried after protected data unlocks.
            selected = try? loadForCapture(item)
        }
    }

    private func file(_ id: UUID) -> URL { root.appending(path: id.uuidString) }

    var available: [CameraLUT] { items.filter { !$0.isLegacy } }

    func source(for item: CameraLUT) -> URL { file(item.id) }

    private func loadForCapture(_ item: CameraLUT) throws -> CameraLUT {
        guard !item.isLegacy else { throw CameraLUT.Failure.format }
        return try item.loaded(from: file(item.id))
    }

    func validName(_ draft: String, except id: UUID) -> String? {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(name.count), name.rangeOfCharacter(from: .newlines) == nil, !items.contains(where: {
            $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) else { return nil }
        return name
    }

    func save(_ item: CameraLUT, name draft: String, conversion: CameraLUT.Conversion? = nil) throws {
        guard let name = validName(draft, except: item.id) else { throw CameraLUT.Failure.name }
        var style = item
        style.name = name
        var next = items
        if let index = next.firstIndex(where: { $0.id == item.id }) {
            next[index].name = name
            if selected?.id == item.id { selected?.name = name }
        } else {
            guard let conversion, let pixels = style.pixels, !style.isLegacy else { throw CameraLUT.Failure.format }
            style.conversion = conversion
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try pixels.write(to: file(style.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            next.append(style.descriptor)
            selected = style
            defaults.set(style.id.uuidString, forKey: Self.selectedKey)
        }
        defaults.set(try JSONEncoder().encode(next), forKey: Self.listKey)
        items = next
    }

    func select(_ item: CameraLUT?) throws {
        guard let item else { deselect(); return }
        // A cached menu entry or import draft may predate a rename or the
        // explicit colour-space choice. The saved descriptor is authoritative.
        guard let saved = items.first(where: { $0.id == item.id }) else { throw CameraLUT.Failure.format }
        selected = try loadForCapture(saved)
        defaults.set(item.id.uuidString, forKey: Self.selectedKey)
    }

    func deselect() {
        selected = nil
        defaults.removeObject(forKey: Self.selectedKey)
    }

    func remove(_ item: CameraLUT) throws {
        let next = items.filter { $0.id != item.id }
        let encoded = try JSONEncoder().encode(next)
        do { try FileManager.default.removeItem(at: file(item.id)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { /* Already absent. */ }
        if selected?.id == item.id { deselect() }
        defaults.set(encoded, forKey: Self.listKey)
        items = next
    }
}
#endif

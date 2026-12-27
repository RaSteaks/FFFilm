#if os(macOS)
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Quit waits for every independent document's asynchronous save/discard decision.
@MainActor final class FilmAppDelegate: NSObject, NSApplicationDelegate {
    static let stores = NSHashTable<FilmStore>.weakObjects()
    private var checkingQuit = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Read the compiled native asset so a stale LaunchServices/Dock bitmap
        // cannot keep a removed icon active when this build starts.
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String,
           let icon = Bundle.main.image(forResource: name) {
            NSApp.applicationIconImage = icon
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let batches = FilmBatchStore.workspaces.allObjects.filter { $0.window != nil }
        let documents = Self.stores.allObjects.filter { $0.window != nil && $0.workspace == nil }
        guard !batches.contains(where: { $0.busy || $0.blocksDocuments }),
              !documents.contains(where: { $0.busy || $0.exporting || $0.hasPresentedSheet }) else { NSSound.beep(); return .terminateCancel }
        guard batches.contains(where: \.dirty) || documents.contains(where: \.dirty) else { return .terminateNow }
        guard !checkingQuit else { return .terminateCancel }
        checkingQuit = true
        let decisions: [(@escaping (Bool) -> Void) -> Void] = batches.map { batch in { batch.requestDiscard($0) } }
            + documents.map { document in { document.requestDiscard($0) } }
        func check(_ index: Int) {
            guard index < decisions.count else { checkingQuit = false; sender.reply(toApplicationShouldTerminate: true); return }
            let decide = decisions[index]
            decide { accepted in
                if accepted { check(index + 1) }
                else { self.checkingQuit = false; sender.reply(toApplicationShouldTerminate: false) }
            }
        }
        DispatchQueue.main.async { check(0) }
        return .terminateLater
    }
}

@MainActor @Observable
final class FilmStore {
    var project = FilmProject() {
        didSet { if project != oldValue { reviewed = false } }
    }
    var reviewed = false
    var batchQueued = false
    var sourceSuspended = false
    @ObservationIgnored weak var workspace: FilmBatchStore?
    @ObservationIgnored private(set) var importTask: Task<Void, Never>?
    @ObservationIgnored private var suspensionTask: Task<Void, Never>?
    var selected: UUID? {
        didSet { if selected != oldValue { reviewTarget = nil } }
    }
    var selection: Set<UUID> = []
    var image: CGImage?
    var overview: CGImage?
    var info: FilmRenderer.SourceInfo?
    var showStrip = true {
        didSet {
            guard showStrip != oldValue else { return }
            displayLongSide = nil
            refresh()
        }
    }
    // Canvas tool settings live here so removing the film view during a
    // workbench-tab switch does not reset them. They are not project edits.
    var drawMode = 0
    var batchDrawing = false
    var busy = false
    var exporting: Bool { exportController.isRunning || workspace?.isExporting(self) == true }
    let exportController: FilmExportController
    var detecting = false
    private(set) var detectionOptions = FilmDetectionOptions()
    private var calibrationFrameID: UUID?
    struct ReviewTarget: Equatable {
        let frameID: UUID
        // A frame can have a weak base or spacing estimate even with four clear edges.
        let edge: FilmCropEdge?
    }
    private(set) var reviewTarget: ReviewTarget?
    private(set) var reviewRevision = 0
    var presentingSheet = false
    var sourceGeneration = 0
    var progress = ""
    var error: String?
    var notice = ""
    var projectURL: URL?
    var savedProject = FilmProject()
    /// Automatic geometry must travel with the project: comparing an undone crop
    /// against newer detection provenance would misclassify it as a manual edit.
    struct HistoryEntry: Equatable {
        let project: FilmProject
        let automaticFrames: [UUID: FilmFrameCandidate]
    }
    var undoStack: [HistoryEntry] = []
    var redoStack: [HistoryEntry] = []
    // Each canvas mode retains its zoom/region across frame and workbench-tab switches.
    private var stripZoom = 1.0
    private var frameZoom = 1.0
    var zoom: Double {
        get { showStrip ? stripZoom : frameZoom }
        set {
            if showStrip { stripZoom = FilmZoom.clamped(newValue) }
            else { frameZoom = FilmZoom.clamped(newValue) }
        }
    }
    @ObservationIgnored private var stripCenter = CGPoint(x: 0.5, y: 0.5)
    @ObservationIgnored private var frameCenter = CGPoint(x: 0.5, y: 0.5)
    @ObservationIgnored private var displayLongSide: CGFloat?
    @ObservationIgnored private var displayedLimit: CGFloat = 0
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored let renderer: FilmRenderer
    @ObservationIgnored var renderTask: Task<Void, Never>?
    @ObservationIgnored private var automaticFrames: [UUID: FilmFrameCandidate] = [:]
    @ObservationIgnored private var automaticSource: UUID?
    @ObservationIgnored private var detectionTask: Task<Void, Never>?
    @ObservationIgnored private var detectionRevision = 0
    @ObservationIgnored private var frameRevision = 0
    @ObservationIgnored private var renderRevision = 0
    @ObservationIgnored private var displayedProject: FilmProject?
    @ObservationIgnored private var displayedFrameID: UUID?
    @ObservationIgnored private var editStart: FilmProject?
    var dirty: Bool { project != savedProject }
    var hasPresentedSheet: Bool { presentingSheet || exportController.blocksDocument || workspace?.blocksDocuments == true }
    var canImportScan: Bool { !busy && !batchQueued && !sourceSuspended && !exporting && !hasPresentedSheet }
    var canZoom: Bool { info != nil && !sourceSuspended && !busy && !hasPresentedSheet }
    var canvasCenter: CGPoint { showStrip ? stripCenter : frameCenter }
    var canvasSize: CGSize {
        guard let info else { return .zero }
        return FilmZoom.sourceSize(width: info.width, height: info.height, frame: showStrip ? nil : frame)
    }
    var frame: FilmFrame? { project.frames.first { $0.id == selected } }
    var targets: Set<UUID> { selection.isEmpty ? Set([selected].compactMap { $0 }) : selection }
    var sourceFileName: String { URL(fileURLWithPath: project.sourcePath).lastPathComponent }
    var sourceRelativePath: String {
        Self.relativeSourcePath(project.sourcePath, from: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    /// Show source paths relative to the user's home, including files on other volumes.
    static func relativeSourcePath(_ sourcePath: String, from homePath: String) -> String {
        let source = URL(fileURLWithPath: sourcePath).standardizedFileURL.pathComponents
        let home = URL(fileURLWithPath: homePath, isDirectory: true).standardizedFileURL.pathComponents
        let sharedCount = zip(source, home).prefix { $0.0 == $0.1 }.count
        let stepsUp = Array(repeating: "..", count: home.count - sharedCount)
        return (stepsUp + Array(source.dropFirst(sharedCount))).joined(separator: "/")
    }

    init() {
        let renderer = FilmRenderer()
        self.renderer = renderer
        exportController = FilmExportController(renderer: renderer)
        exportController.document = self
        // Slicing does not read or mutate the retired curve preset library.
        FilmAppDelegate.stores.add(self)
    }

    func select(_ id: UUID) {
        guard !busy, !hasPresentedSheet else { return }
        if selected != id && !showStrip { displayLongSide = nil }
        selected = id; refresh(debounce: .zero)
    }

    func zoomIn() { if canZoom { zoom = FilmZoom.stepped(zoom, direction: 1) } }
    func zoomOut() { if canZoom { zoom = FilmZoom.stepped(zoom, direction: -1) } }
    func fitCanvas() { if canZoom { zoom = 1 } }

    func rememberCanvasCenter(_ center: CGPoint, strip: Bool) {
        // Scroll changes do not invalidate SwiftUI or trigger another render.
        if strip { stripCenter = center } else { frameCenter = center }
    }

    /// The canvas reports its current long-side need in device pixels, including Retina scale.
    func displayNeeds(_ longSide: CGFloat) {
        guard canZoom, longSide.isFinite, longSide > 0 else { return }
        let limit = FilmRenderer.displayLimit(longSide, size: canvasSize)
        guard displayLongSide != limit else { return }
        displayLongSide = limit
        refresh(debounce: .milliseconds(200))
    }

    /// Coalesce direct manipulation into a single undo entry instead of one entry per pixel.
    func beginEdit() { if editStart == nil { editStart = project } }
    func endEdit() {
        if let previous = editStart, previous != project { record(previous) }
        editStart = nil
    }
    private func record(_ previous: FilmProject) {
        undoStack.append(HistoryEntry(project: previous, automaticFrames: automaticFrames))
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
    }
    func change(_ body: (inout FilmProject) -> Void) {
        // Detection can finish while the batch opens an unrelated import panel.
        // User editing remains gated by the view; export snapshots stay immutable.
        guard !exporting, !hasPresentedSheet || detecting else { return }
        let previous = project
        body(&project)
        guard project.valid else { project = previous; return }
        if previous.frames != project.frames { frameRevision += 1 }
        if previous != project && editStart == nil { record(previous) }
        refresh()
    }
    func updateFrame(_ body: (inout FilmFrame) -> Void) {
        guard let index = project.frames.firstIndex(where: { $0.id == selected }) else { return }
        change { body(&$0.frames[index]) }
    }
    func undo() {
        guard canImportScan else { return }
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(HistoryEntry(project: project, automaticFrames: automaticFrames))
        project = previous.project; automaticFrames = previous.automaticFrames
        frameRevision += 1; reconcile(); refresh()
    }
    func redo() {
        guard canImportScan else { return }
        guard let next = redoStack.popLast() else { return }
        undoStack.append(HistoryEntry(project: project, automaticFrames: automaticFrames))
        project = next.project; automaticFrames = next.automaticFrames
        frameRevision += 1; reconcile(); refresh()
    }
    private func reconcile() {
        if !project.frames.contains(where: { $0.id == selected }) { selected = project.frames.first?.id }
        selection.formIntersection(Set(project.frames.map(\.id)))
    }

    func refresh(debounce: Duration = .milliseconds(70)) {
        renderTask?.cancel(); renderRevision += 1
        let revision = renderRevision, snapshot = project, target = showStrip ? nil : frame
        let wanted = displayLongSide
        guard info != nil, !busy, !sourceSuspended else { return }
        // Import and unchanged view state already have a completed image to display.
        if image != nil, displayedProject == snapshot, displayedFrameID == target?.id,
           wanted == nil || displayedLimit + 1 >= wanted! { return }
        if target == nil, !snapshot.frames.contains(where: { $0.rotation != 0 }), let overview,
           wanted == nil || CGFloat(max(overview.width, overview.height)) + 1 >= wanted! {
            image = overview; displayedProject = snapshot; displayedFrameID = nil
            displayedLimit = CGFloat(max(overview.width, overview.height))
            return
        }
        renderTask = Task {
            do {
                try await Task.sleep(for: debounce)
                try Task.checkCancellation()
                let rendered = try await renderer.render(project: snapshot, frame: target, displayLongSide: wanted)
                guard !Task.isCancelled, revision == renderRevision else { return }
                image = rendered
                displayedProject = snapshot; displayedFrameID = target?.id
                displayedLimit = max(wanted ?? 0, CGFloat(max(rendered.width, rendered.height)))
            } catch is CancellationError { } catch {
                if !Task.isCancelled, revision == renderRevision { self.error = error.localizedDescription }
            }
        }
    }

    /// A single presentation gate covers every file panel and unsaved-work prompt.
    private func present(_ panel: NSSavePanel, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        guard !hasPresentedSheet else { completion(.cancel); return }
        presentingSheet = true
        let finished: (NSApplication.ModalResponse) -> Void = { response in
            // AppKit can invoke this handler while the file sheet is still onscreen.
            // Dismiss it before decoding or presenting a follow-up sheet.
            panel.orderOut(nil)
            self.presentingSheet = false
            completion(response)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finished) }
        else { panel.begin(completionHandler: finished) }
    }

    func requestDiscard(_ completion: @escaping (Bool) -> Void) {
        guard !hasPresentedSheet else { completion(false); return }
        guard dirty else { completion(true); return }
        guard let window else { completion(false); return }
        presentingSheet = true
        let alert = NSAlert()
        alert.messageText = filmText("保存胶片项目？", "Save film project?")
        alert.informativeText = filmText("当前调整尚未保存。", "Your current adjustments have not been saved.")
        alert.addButton(withTitle: filmText("保存", "Save"))
        alert.addButton(withTitle: filmText("取消", "Cancel"))
        alert.addButton(withTitle: filmText("不保存", "Don't Save"))
        alert.beginSheetModal(for: window) { response in
            // A Save decision can immediately open another sheet on this window.
            alert.window.orderOut(nil)
            self.presentingSheet = false
            switch response {
            case .alertFirstButtonReturn: self.saveProject(completion: completion)
            case .alertThirdButtonReturn: completion(true)
            default: completion(false)
            }
        }
    }

    func openScan() {
        if let workspace { workspace.openScans(); return }
        guard !busy, !exporting, !hasPresentedSheet else { return }
        requestDiscard { accepted in
            guard accepted else { return }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.tiff, UTType(filenameExtension: "fff") ?? .data]
            panel.allowsMultipleSelection = false
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            self.present(panel) { response in
                if response == .OK, let url = panel.url { self.loadSource(url, restoring: nil) }
            }
        }
    }

    /// Finder drops use the same discard/profile/import workflow as the open panel.
    @discardableResult func importDroppedScans(_ urls: [URL]) -> Bool {
        if let workspace { return workspace.appendScans(urls) }
        guard canImportScan else { return false }
        guard urls.count == 1 else {
            notice = filmText("请一次拖入一个扫描文件。", "Drop one scan file at a time.")
            return false
        }
        let url = urls[0]
        guard url.isFileURL, ["tif", "tiff", "fff"].contains(url.pathExtension.lowercased()) else {
            notice = filmText("请拖入 TIFF 或 Flextight FFF 扫描文件。", "Drop a TIFF or Flextight FFF scan file.")
            return false
        }
        // Keep the drop's sandbox access alive while an unsaved-project sheet is open.
        let access = url.startAccessingSecurityScopedResource()
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            if access { url.stopAccessingSecurityScopedResource() }
            notice = filmText("无法访问扫描文件，请从 Finder 重新拖入文件。", "Cannot access the scan. Drag the file from Finder again.")
            return false
        }
        requestDiscard { accepted in
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard accepted, self.canImportScan else { return }
            self.loadSource(url, restoring: nil)
        }
        return true
    }

    func loadSource(_ url: URL, restoring: FilmProject?, batchImport: Bool = false) {
        guard !exporting, !hasPresentedSheet || batchImport else { return }
        // A new renderer source invalidates every pending/failed export from the
        // previous scan, even when the new import ultimately fails.
        exportController.clearJob()
        detectionTask?.cancel(); detectionRevision += 1; detecting = false
        busy = true
        renderTask?.cancel(); renderRevision += 1
        // Acquire before leaving the drop callback, then retain through probe/profile/load.
        let importAccess = url.startAccessingSecurityScopedResource()
        importTask = Task {
            defer { if importAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                var next = restoring ?? FilmProject()
                // Batch imports already probed for a missing profile. A saved
                // project carries its assignment, which load validates below.
                if restoring == nil, try await !renderer.probe(url).hasProfile {
                    let alert = NSAlert()
                    alert.messageText = filmText("扫描文件没有嵌入色彩配置", "Scan has no embedded color profile")
                    alert.informativeText = filmText("请选择扫描软件实际输出的配置，或导入匹配的扫描仪 RGB ICC。仅知道扫描是线性数据，不足以选择 Linear sRGB。", "Choose the scanner software's actual output profile, or load a matching scanner RGB ICC. Linear data alone does not imply Linear sRGB.")
                    let choices = ["sRGB", "Adobe RGB", "Linear sRGB", "Display P3", filmText("选择 ICC…", "Choose ICC…"), filmText("取消", "Cancel")]
                    for name in choices { alert.addButton(withTitle: name) }
                    let decision: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
                        if let window {
                            alert.beginSheetModal(for: window) { response in
                                // A custom profile opens a file panel after this choice.
                                alert.window.orderOut(nil)
                                continuation.resume(returning: response)
                            }
                        }
                        else { continuation.resume(returning: .abort) }
                    }
                    guard decision != .abort else { throw FilmFailure(message: filmText("需要选择输入色彩空间。", "An input color space must be selected.")) }
                    let response = decision.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                    guard (0..<5).contains(response) else {
                        throw FilmFailure(message: filmText("导入已取消，未指定输入配置。", "Import cancelled without assigning an input profile."))
                    }
                    if response == 4 {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [UTType(filenameExtension: "icc") ?? .data, UTType(filenameExtension: "icm") ?? .data]
                        let result: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
                            present(panel) { continuation.resume(returning: $0) }
                        }
                        guard result == .OK, let profileURL = panel.url else {
                            throw FilmFailure(message: filmText("导入已取消，未指定输入配置。", "Import cancelled without assigning an input profile."))
                        }
                        let access = profileURL.startAccessingSecurityScopedResource()
                        defer { if access { profileURL.stopAccessingSecurityScopedResource() } }
                        next.inputProfile = try Data(contentsOf: profileURL)
                        next.inputSpace = "Custom ICC"
                    } else { next.inputSpace = choices[response] }
                }
                // A profile choice is made before the full scan is decoded.
                let decoded = try await renderer.load(url, inputSpace: next.inputSpace, inputProfile: next.inputProfile)
                let identity = try await renderer.identity(url, width: decoded.width, height: decoded.height)
                if let expected = next.sourceIdentity, expected != identity {
                    throw FilmFailure(message: filmText("原件特征不匹配。请重新定位同一卷扫描。", "Source identity mismatch. Locate the original scan."))
                }
                next.sourceIdentity = identity
                next.sourcePath = url.path
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                // Some volumes cannot issue persistent bookmarks. Keep the live import usable
                // and require explicit reselection when that project is reopened.
                var bookmarkNotice = ""
                do { next.bookmark = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil) }
                catch {
                    next.bookmark = nil
                    bookmarkNotice = filmText("此位置无法保存持久访问权限；重开项目时需重新选择扫描文件。", "This location cannot retain file access; reselect the scan when reopening the project.")
                }
                if restoring == nil { next.frames = [FilmFrame(name: "01")] }
                // The base preview is already materialized; only saved rotations need
                // another render, and that render reads the bounded preview cache.
                let base = try await renderer.render(project: FilmProject(), frame: nil)
                let initial = next.frames.contains(where: { $0.rotation != 0 })
                    ? try await renderer.render(project: next, frame: nil) : base
                exportController.resetSource(project: next, size: CGSize(width: decoded.width, height: decoded.height),
                                             identifier: await renderer.sourceIdentifier)
                // A newly imported scan is an unsaved document even before geometry edits.
                project = next; info = decoded; rendererRetained = false; sourceSuspended = false; savedProject = restoring == nil ? FilmProject() : next
                sourceGeneration += 1
                automaticFrames = Dictionary(uniqueKeysWithValues: next.frames.compactMap { frame in
                    frame.detection.map { (frame.id, $0) }
                })
                automaticSource = await renderer.sourceIdentifier
                calibrationFrameID = nil; reviewTarget = nil
                detectionOptions = FilmDetectionOptions()
                if restoring == nil { projectURL = nil }
                undoStack.removeAll(); redoStack.removeAll(); selection.removeAll()
                selected = next.frames.first?.id; showStrip = true; stripZoom = 1; frameZoom = 1; drawMode = 0
                stripCenter = CGPoint(x: 0.5, y: 0.5); frameCenter = stripCenter
                displayLongSide = nil; displayedLimit = CGFloat(max(initial.width, initial.height))
                // Both views share the untouched scan preview until edits require compositing.
                overview = base; image = initial
                displayedProject = next; displayedFrameID = nil
                // Preserve the FFF compatibility caveat as actionable export guidance.
                notice = decoded.isFFF ? filmText("FFF 兼容性有限，请在导出前对照原始扫描检查图像完整性与色彩。", "FFF compatibility is limited. Check image completeness and color against the original scan before exporting.") : bookmarkNotice
                busy = false
            } catch {
                info = nil; image = nil; overview = nil
                displayedProject = nil; displayedFrameID = nil
                displayLongSide = nil; displayedLimit = 0
                // Keep conflicting actions disabled until renderer cleanup has finished.
                await renderer.close()
                self.error = error.localizedDescription
                busy = false
            }
        }
    }

    /// Batch scheduling awaits the same detector used by the individual editor.
    func detectAndWait() async {
        runDetection(.automatic, inBatch: true)
        await detectionTask?.value
    }

    /// The batch's one small, retained editor already owns the rendered overview.
    /// Delay thumbnail creation until it actually leaves the memory budget.
    private var rendererRetained = false
    func evictRetainedSource() async {
        guard rendererRetained else { return }
        rendererRetained = false
        await releaseSource()
    }

    func suspendSource(retainingRenderer: Bool = false) async {
        guard !busy, !sourceSuspended, !exportController.isRunning else { return }
        sourceSuspended = true
        renderTask?.cancel(); renderRevision += 1
        rendererRetained = retainingRenderer
        if !retainingRenderer { await releaseSource() }
    }

    private func releaseSource() async {
        let task = Task {
            // Inactive scans need only a list thumbnail, not an 1800px bitmap per scan.
            overview = try? await renderer.thumbnail(frame: FilmFrame(name: ""))
            image = overview; displayedProject = nil; displayedLimit = 0
            await renderer.close(keepingAnalysis: true)
        }
        suspensionTask = task
        await task.value
        suspensionTask = nil
    }

    func resumeSource() async {
        // Selection can arrive during eviction; finish closing before reloading.
        await suspensionTask?.value
        guard sourceSuspended, !busy else { return }
        if rendererRetained {
            rendererRetained = false; sourceSuspended = false
            refresh(debounce: .zero)
            return
        }
        busy = true
        // Navigation has a settled target already. Only continuous edits need debounce.
        defer { busy = false; refresh(debounce: .zero) }
        do {
            let url = project.resolvedSourceURL
            let decoded = try await renderer.load(url, inputSpace: project.inputSpace, inputProfile: project.inputProfile)
            if let expected = project.sourceIdentity,
               try await renderer.identity(url, width: decoded.width, height: decoded.height) != expected {
                throw FilmFailure(message: filmText("原始扫描已改变，请核对源文件。", "Original scan changed. Check the source file."))
            }
            info = decoded
            overview = try await renderer.render(project: FilmProject(), frame: nil)
            image = showStrip ? overview : nil
            sourceGeneration += 1
            // Eviction changes renderer identity, not the source or detection provenance.
            if automaticSource != nil { automaticSource = await renderer.sourceIdentifier }
            sourceSuspended = false; error = nil
            exportController.resetSource(project: project, size: CGSize(width: decoded.width, height: decoded.height),
                                         identifier: await renderer.sourceIdentifier)
        } catch {
            await renderer.close()
            self.error = error.localizedDescription
        }
    }

    func detect() { runDetection(.automatic) }
    func sampleFilmBase(at point: CGPoint) { runDetection(.sample(point)) }
    func clearFilmBase() { runDetection(.clearBase) }
    func calibrateCurrentFrame() {
        guard let frame, !project.hasPlaceholderFrame else { return }
        runDetection(.calibrate(frame.id))
    }
    func clearCalibration() { runDetection(.calibrate(nil)) }
    func cancelDetection() { detectionTask?.cancel() }

    /// Whole-frame scores describe only the original detected geometry.
    func currentConfidence(for frame: FilmFrame) -> FilmDetectionConfidence? {
        guard let candidate = frame.detection, candidate.crop == frame.crop, frame.rotation == 0 else { return nil }
        return candidate.confidence
    }

    func unresolvedEdges(for frame: FilmFrame) -> [FilmCropEdge] {
        guard let candidate = frame.detection, frame.rotation == 0 else { return [] }
        // Resizing a border can change the stored origin and width while leaving
        // the opposite border fixed, up to floating-point roundoff.
        return FilmCropEdge.allCases.filter { edge in
            candidate.edges[edge] != .reliable && abs(candidate.crop.position(of: edge) - frame.crop.position(of: edge)) <= 1e-12
        }
    }

    var reviewTargets: [ReviewTarget] {
        var targets = [ReviewTarget]()
        for frame in project.frames {
            let edges = unresolvedEdges(for: frame)
            if edges.isEmpty, currentConfidence(for: frame)?.needsReview == true {
                targets.append(ReviewTarget(frameID: frame.id, edge: nil))
            }
            for edge in edges { targets.append(ReviewTarget(frameID: frame.id, edge: edge)) }
        }
        return targets
    }

    /// Review follows the editor order. It changes neither the export selection
    /// nor the operator's zoom, and never marks a scan reviewed automatically.
    func nextReviewTarget() {
        guard canImportScan else { return }
        let targets = reviewTargets
        guard !targets.isEmpty else { return }
        let next: Int
        if let reviewTarget, let index = targets.firstIndex(of: reviewTarget) {
            next = (index + 1) % targets.count
        } else if let current = project.frames.firstIndex(where: { $0.id == selected }) {
            // A manual correction may have just removed the selected frame's
            // warning. Continue forward before wrapping to the beginning.
            let remaining = Set(project.frames[current...].map(\.id))
            next = targets.firstIndex { remaining.contains($0.frameID) } ?? 0
        } else {
            next = 0
        }
        let target = targets[next]
        drawMode = 0
        showStrip = true
        select(target.frameID)
        guard let rect = frame?.crop.cgRect else { return }
        var center = CGPoint(x: rect.midX, y: rect.midY)
        switch target.edge {
        case .left: center.x = rect.minX
        case .right: center.x = rect.maxX
        case .top: center.y = rect.minY
        case .bottom: center.y = rect.maxY
        case nil: break
        }
        stripCenter = center
        reviewTarget = target
        reviewRevision += 1
    }

    private enum DetectionAction {
        case automatic, sample(CGPoint), clearBase, calibrate(UUID?)
    }

    private func runDetection(_ action: DetectionAction, inBatch: Bool = false) {
        guard !busy, !exporting, !hasPresentedSheet || inBatch else { return }
        busy = true; detecting = true; detectionRevision += 1
        let revision = detectionRevision, geometry = frameRevision, generation = sourceGeneration
        let format = project.filmFormat
        progress = filmText("正在分析画面边界…", "Analyzing frame boundaries…")
        detectionTask = Task {
            defer {
                if revision == detectionRevision {
                    busy = false; detecting = false; progress = ""; detectionTask = nil; refresh()
                    // Manual detection can finish after navigation skipped a busy source.
                    // The batch worker owns its own eviction; recheck selection when this cleanup runs.
                    if !inBatch, let workspace {
                        Task {
                            guard workspace.activeStore !== self else { return }
                            await suspendSource()
                        }
                    }
                }
            }
            do {
                let source = await renderer.sourceIdentifier
                var options = automaticSource == source ? detectionOptions : FilmDetectionOptions()
                options.format = format
                var referenceID = automaticSource == source ? calibrationFrameID : nil
                switch action {
                case .automatic: break
                case .sample(let point): options.base = try await renderer.sampleFilmBase(at: point)
                case .clearBase: options.base = nil
                case .calibrate(let id): referenceID = id
                }
                // An edited reference provides the image bounds. Only a prior detection
                // supplies a distinct transport slot; a hand-drawn crop has no measured pitch.
                let reference = project.frames.first { $0.id == referenceID }
                options.calibration = reference?.crop
                options.calibrationSlot = reference?.detection?.slot
                options.calibrationAngle = reference?.rotation ?? 0
                let result = try await renderer.refineFrames(options: options) { update in
                    await self.detectionProgress(update, revision: revision)
                }
                try Task.checkCancellation()
                guard generation == sourceGeneration, revision == detectionRevision,
                      source == (await renderer.sourceIdentifier), geometry == frameRevision, project.filmFormat == format else { return }
                if automaticSource != source { automaticFrames.removeAll(); automaticSource = source }
                detectionOptions = options
                calibrationFrameID = reference?.id
                applyDetection(result)
            } catch is CancellationError {
                if revision == detectionRevision { notice = filmText("已取消框选，原有画面框已保留。", "Detection cancelled. Existing frames were kept.") }
            } catch {
                if revision == detectionRevision { self.error = error.localizedDescription }
            }
        }
    }

    private func detectionProgress(_ update: FilmDetectionProgress, revision: Int) {
        guard revision == detectionRevision else { return }
        let label: String
        switch update.phase {
        case .segments: label = filmText("检测帧间隙", "Finding frame gaps")
        case .base: label = filmText("分析片基", "Analyzing film base")
        case .edges: label = filmText("精修画面边界", "Refining frame edges")
        }
        progress = update.total > 0 ? "\(label) · \(update.completed) / \(update.total)" : label
    }

    private func applyDetection(_ result: FilmDetectionResult) {
        guard !result.candidates.isEmpty else {
            notice = filmText("未找到可靠帧间隙，请手动框选或调整现有裁切框。", "No reliable frame gaps found. Draw frames or edit the existing crop.")
            return
        }
        // A hand-drawn or legacy crop lacks a transport slot. Matching it to the
        // visible image also works when scanner margins cover most of the slot.
        func overlap(_ lhs: FilmRect, _ rhs: FilmRect) -> Double {
            let intersection = lhs.cgRect.intersection(rhs.cgRect)
            guard !intersection.isNull else { return 0 }
            let area = Double(intersection.width * intersection.height)
            let union = lhs.width * lhs.height + rhs.width * rhs.height - area
            return area / max(union, 0.000001)
        }
        let replacing = hasUntouchedPlaceholder
        let existing = replacing ? [] : project.frames
        var matched = Set<UUID>()
        let updates = result.candidates.map { candidate in
            // A hand crop can fill a missing slot, but a closer visual match
            // must not steal an existing exposure's identity after a small shift.
            let previous = existing.compactMap { frame -> (frame: FilmFrame, hasSlot: Bool, score: Double)? in
                guard !matched.contains(frame.id) else { return nil }
                let slot = automaticFrames[frame.id]?.slot
                let score: Double
                if let slot {
                    score = overlap(slot, candidate.slot)
                } else {
                    // The only slot in a single exposure also spans the entire
                    // source. A retained full scan and a trimmed image are distinct outputs.
                    if frame.crop == FilmRect(), result.candidates.count > 1 || candidate.crop != frame.crop { return nil }
                    if result.candidates.count > 1 {
                        let rect = frame.crop.cgRect
                        guard candidate.slot.cgRect.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
                    }
                    score = max(overlap(frame.crop, candidate.crop), overlap(frame.crop, candidate.slot))
                }
                return score >= 0.5 ? (frame, slot != nil, score) : nil
            }.max { lhs, rhs in
                if lhs.hasSlot != rhs.hasSlot { return !lhs.hasSlot }
                return lhs.score < rhs.score
            }?.frame
            if let previous { matched.insert(previous.id) }
            return (candidate, previous)
        }
        let retired = Set(project.frames.filter { frame in
            guard let previous = automaticFrames[frame.id], frame.id != calibrationFrameID,
                  !selection.contains(frame.id) else { return false }
            // A number can be a hand-entered slate. Only retire suggestions
            // whose generated name was recorded and is still unchanged.
            guard previous.generatedName == frame.name else { return false }
            return !matched.contains(frame.id) && frame.crop == previous.crop && frame.rotation == 0
        }.map(\.id))
        let additions = updates.count { $0.1 == nil }
        guard existing.count - retired.count + additions <= FilmProject.maximumFrames else {
            notice = frameLimitNotice
            return
        }
        var applied: [UUID: FilmFrameCandidate] = [:]
        let scanOrder = existing.filter { matched.contains($0.id) }.map(\.id) == updates.compactMap { $0.1?.id }
        change { project in
            if replacing { project.frames.removeAll() }
            else { project.frames.removeAll { retired.contains($0.id) } }
            // Fill newly recovered slots in scan order unless the operator has
            // reordered the matched frames. In that case append new suggestions.
            var insertion = project.frames.endIndex
            if scanOrder, let first = project.frames.firstIndex(where: { matched.contains($0.id) }) { insertion = first }
            for (suggestion, previous) in updates {
                var candidate = suggestion
                if let previous, let index = project.frames.firstIndex(where: { $0.id == previous.id }) {
                    if scanOrder { insertion = index + 1 }
                    // Names are user metadata; only untouched geometry is eligible for refinement.
                    guard previous.id != calibrationFrameID, previous.crop == automaticFrames[previous.id]?.crop,
                          previous.rotation == 0 else { continue }
                    candidate.generatedName = previous.detection?.generatedName
                    project.frames[index].crop = candidate.crop
                    project.frames[index].detection = candidate
                    applied[previous.id] = candidate
                } else {
                    let name = project.nextFrameName
                    candidate.generatedName = name
                    let frame = FilmFrame(name: name, crop: candidate.crop, detection: candidate)
                    project.frames.insert(frame, at: insertion)
                    insertion += 1
                    applied[frame.id] = candidate
                }
            }
        }
        automaticFrames.merge(applied) { _, new in new }
        // History entries retain their own provenance, including retired frames.
        let retained = Set(project.frames.map(\.id))
        automaticFrames = automaticFrames.filter { retained.contains($0.key) }
        reconcile(); if selected == nil { selected = project.frames.first?.id }
        reviewTarget = nil
        let unresolved = Set(reviewTargets.map(\.frameID)).count
        notice = unresolved > 0
            ? String(format: filmText("已框选画面，%d 帧需复核。", "Frames detected. Review %d frames."), unresolved)
            : filmText("已框选画面，请核对后导出。", "Frames detected. Review before exporting.")
        if result.candidates.contains(where: { $0.edges.values.contains(.inferred) }) {
            notice += " " + filmText("部分分界不确定，已保留重叠区域，请核对。",
                                      "Check the overlap retained at uncertain boundaries.")
        }
    }
    /// A name or export check turns the initial full scan into an intended output.
    private var hasUntouchedPlaceholder: Bool {
        project.hasPlaceholderFrame && project.frames[0].name == "01" && !selection.contains(project.frames[0].id)
    }
    private var frameLimitNotice: String {
        String(format: filmText("添加帧会超过 %d 帧上限，未添加。", "Adding frames would exceed the %d-frame project limit; none were added."), FilmProject.maximumFrames)
    }

    func drawFrame(_ rect: FilmRect) {
        addFrame(rect)
        // Each drag is a separate edit; only batch drawing keeps the tool active.
        if !batchDrawing { drawMode = 0 }
    }

    func addFrame(_ rect: FilmRect? = nil) {
        guard canImportScan else { return }
        let replacing = info != nil && hasUntouchedPlaceholder
        // Reject before changing selection: change() would otherwise restore the project
        // while leaving a nonexistent new frame selected.
        guard replacing || project.frames.count < FilmProject.maximumFrames else { notice = frameLimitNotice; return }
        let crop: FilmRect
        if let rect {
            // Draw frame remains the precise way to place a first frame or correct detection.
            guard rect.valid else { return }
            crop = rect
        } else if let info {
            // A whole-scan output occupies no transport slot. Add the first
            // slice from the start even when the operator kept that output.
            var previous = project.hasPlaceholderFrame ? nil : project.frames.last?.crop
            if let frame = project.frames.last, let automatic = automaticFrames[frame.id],
               frame.crop == automatic.crop, frame.rotation == 0 {
                // Removing base changes the visible crop, not the film's transport pitch.
                // Keep measured along-strip intervals while inheriting the trimmed cross-axis bounds.
                previous = info.layout.horizontal
                    ? FilmRect(x: automatic.slot.x, y: frame.crop.y, width: automatic.slot.width, height: frame.crop.height)
                    : FilmRect(x: frame.crop.x, y: automatic.slot.y, width: frame.crop.width, height: automatic.slot.height)
            }
            guard let next = info.layout.nextCrop(after: previous,
                width: info.width, height: info.height, override: project.filmFormat) else {
                notice = filmText("扫描剩余长度不足以添加完整帧，请调整上一帧边界或手动框选。", "Not enough scan remains for a full frame. Adjust the previous boundary or draw a frame.")
                return
            }
            crop = next
        } else { crop = FilmRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8) }
        // A single sheet already filling the scan is a frame, not a repeatable placeholder.
        if project.hasPlaceholderFrame && crop == project.frames[0].crop {
            notice = filmText("扫描剩余长度不足以添加完整帧，请调整上一帧边界或手动框选。", "Not enough scan remains for a full frame. Adjust the previous boundary or draw a frame.")
            return
        }
        let frame = FilmFrame(name: replacing ? project.frames[0].name : project.nextFrameName, crop: crop)
        change {
            if replacing { $0.frames.removeAll() }
            $0.frames.append(frame)
        }
        guard project.frames.contains(where: { $0.id == frame.id }) else { return }
        reconcile(); selected = frame.id; refresh()
    }
    func removeFrame() {
        guard canImportScan else { return }
        let ids = targets
        change { $0.frames.removeAll { ids.contains($0.id) } }; reconcile(); refresh()
    }
    func moveFrame(_ offset: Int) {
        guard canImportScan else { return }
        guard let index = project.frames.firstIndex(where: { $0.id == selected }), project.frames.indices.contains(index + offset) else { return }
        change { $0.frames.swapAt(index, index + offset) }
    }
    func saveProject(asNew: Bool = false, completion: @escaping (Bool) -> Void = { _ in }) {
        if let workspace { workspace.save(asNew: asNew, completion: completion); return }
        guard !busy, !exporting, !hasPresentedSheet else { completion(false); return }
        // A failed import can leave unsaved project data without a decoded source.
        // Never let the close/quit confirmation treat that state as a successful save.
        guard info != nil else { completion(!dirty); return }
        if let destination = projectURL, !asNew { completion(writeProject(to: destination)); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(exportedAs: "com.rasteaks.fffilm-project", conformingTo: .json)]
        panel.nameFieldStringValue = URL(fileURLWithPath: project.sourcePath).deletingPathExtension().lastPathComponent + ".fffilm"
        present(panel) { response in
            guard response == .OK, let destination = panel.url else { completion(false); return }
            completion(self.writeProject(to: destination))
        }
    }
    @discardableResult func writeProject(to destination: URL) -> Bool {
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(project).write(to: destination, options: .atomic)
            projectURL = destination; savedProject = project
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func openProject() {
        if let workspace { workspace.openProject(); return }
        guard !busy, !exporting, !hasPresentedSheet else { return }
        requestDiscard { accepted in
            guard accepted else { return }
            let panel = NSOpenPanel(); panel.allowedContentTypes = [UTType(exportedAs: "com.rasteaks.fffilm-project", conformingTo: .json)]
            self.present(panel) { response in
                guard response == .OK, let url = panel.url else { return }
                self.readProject(url)
            }
        }
    }
    private func readProject(_ url: URL) {
        do {
            let decoded = try JSONDecoder().decode(FilmProject.self, from: Data(contentsOf: url))
            guard decoded.valid else { throw FilmFailure(message: filmText("项目版本或参数无效。", "Invalid project version or parameters.")) }
            var sourceURL = URL(fileURLWithPath: decoded.sourcePath)
            if let bookmark = decoded.bookmark {
                var stale = false
                if let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) { sourceURL = resolved }
            }
            let access = sourceURL.startAccessingSecurityScopedResource()
            let exists = FileManager.default.fileExists(atPath: sourceURL.path)
            if access { sourceURL.stopAccessingSecurityScopedResource() }
            if !exists || decoded.bookmark == nil {
                let locate = NSOpenPanel(); locate.message = filmText("请重新定位原始扫描文件", "Locate the original scan file")
                locate.allowedContentTypes = [.tiff, UTType(filenameExtension: "fff") ?? .data]
                present(locate) { response in
                    guard response == .OK, let replacement = locate.url else { return }
                    self.projectURL = url; self.loadSource(replacement, restoring: decoded)
                }
            } else { projectURL = url; loadSource(sourceURL, restoring: decoded) }
        } catch { self.error = error.localizedDescription }
    }

    func openExportSettings() {
        if let workspace { workspace.openExport(scope: .current); return }
        guard canImportScan, info != nil else { return }
        exportController.open(project: project, selected: selected, checked: selection)
    }

    func setFrameChecked(_ id: UUID, checked: Bool) {
        guard canImportScan else { return }
        if checked { selection.insert(id) } else { selection.remove(id) }
    }
}
#endif

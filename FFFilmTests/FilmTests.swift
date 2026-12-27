#if os(macOS)
import Testing
import Foundation
import AppKit
import CoreImage
import ImageIO
@testable import FFFilm

struct FilmTests {
    @Test @MainActor func sourceLocationUsesHomeRelativePath() {
        let store = FilmStore()
        store.project.sourcePath = "/Users/photographer/Scans/Roll 01/007.fff"
        #expect(store.sourceFileName == "007.fff")
        #expect(FilmStore.relativeSourcePath(store.project.sourcePath, from: "/Users/photographer") == "Scans/Roll 01/007.fff")
        #expect(FilmStore.relativeSourcePath("/Volumes/Archive/007.fff", from: "/Users/photographer") == "../../Volumes/Archive/007.fff")
    }

    @Test func cropCoordinates() async {
        let rect = FilmRenderer.pixelRect(FilmRect(x: 0.1, y: 0.2, width: 0.4, height: 0.3), extent: CGRect(x: 0, y: 0, width: 1000, height: 2000))
        #expect(rect == CGRect(x: 100, y: 1000, width: 400, height: 600))
    }

    /// Each side moves independently, stays valid, and keeps its opposite side anchored.
    @Test func cropEdgesResizeWithinSource() {
        let crop = FilmRect(x: 0.2, y: 0.3, width: 0.5, height: 0.4)
        let left = crop.resizing(.left, by: 0.1)
        #expect(abs(left.x - 0.3) < 0.000001 && abs(left.width - 0.4) < 0.000001)
        let right = crop.resizing(.right, by: 0.1)
        #expect(abs(right.width - 0.6) < 0.000001 && right.x == crop.x)
        let top = crop.resizing(.top, by: -0.1)
        #expect(abs(top.y - 0.2) < 0.000001 && abs(top.height - 0.5) < 0.000001)
        let bottom = crop.resizing(.bottom, by: -0.1)
        #expect(abs(bottom.height - 0.3) < 0.000001 && bottom.y == crop.y)
        #expect(left.valid && right.valid && top.valid && bottom.valid)
        for edge in [FilmCropEdge.left, .right, .top, .bottom] {
            #expect(crop.resizing(edge, by: -10).valid)
            #expect(crop.resizing(edge, by: 10).valid)
        }
        #expect(abs(crop.resizing(.left, by: 10).width - 0.002) < 0.000001)
        #expect(abs(crop.resizing(.right, by: -10).width - 0.002) < 0.000001)
        let narrow = FilmRect(x: 0.9985, y: 0, width: 0.0015, height: 1)
        #expect(narrow.resizing(.right, by: -10).valid)
        let full = FilmRect()
        #expect(abs(full.resizing(.left, by: 0.1).width - 0.9) < 0.000001)
        #expect(abs(full.resizing(.right, by: -0.1).width - 0.9) < 0.000001)
    }

    @Test @MainActor func cropBorderHitTesting() {
        let crop = FilmRect(x: 0.2, y: 0.3, width: 0.5, height: 0.4)
        let size = CGSize(width: 1000, height: 1000)
        #expect(FilmCanvas.edge(at: CGPoint(x: 197, y: 500), of: crop, in: size) == .left)
        #expect(FilmCanvas.edge(at: CGPoint(x: 703, y: 500), of: crop, in: size) == .right)
        #expect(FilmCanvas.edge(at: CGPoint(x: 400, y: 297), of: crop, in: size) == .top)
        #expect(FilmCanvas.edge(at: CGPoint(x: 400, y: 703), of: crop, in: size) == .bottom)
        #expect(FilmCanvas.edge(at: CGPoint(x: 400, y: 500), of: crop, in: size) == nil)
        #expect(FilmCanvas.edge(at: CGPoint(x: 215, y: 500), of: crop, in: size) == nil)
        // Full-size crops need an inner hit band because the outer half is outside the canvas.
        let full = FilmRect()
        #expect(FilmCanvas.edge(at: CGPoint(x: 16, y: 500), of: full, in: size) == .left)
        #expect(FilmCanvas.edge(at: CGPoint(x: 984, y: 500), of: full, in: size) == .right)
        #expect(FilmCanvas.edge(at: CGPoint(x: 500, y: 16), of: full, in: size) == .top)
        #expect(FilmCanvas.edge(at: CGPoint(x: 500, y: 984), of: full, in: size) == .bottom)
        #expect(FilmCanvas.edge(at: CGPoint(x: 30, y: 500), of: full, in: size) == nil)
    }

    @Test func previewPreservesWideGamutBeforeDisplayConversion() async throws {
        let input = try FilmTestFiles.directory().appending(path: "FilmP3-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: input) }
        let space = FilmRenderer.colorSpace("Display P3")
        let color = try #require(CIColor(red: 0, green: 1, blue: 0, alpha: 1, colorSpace: space))
        let source = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAf])
        try context.writeTIFFRepresentation(of: source, to: input, format: .RGBA16, colorSpace: space, options: [:])
        let renderer = FilmRenderer()
        #expect(try await renderer.probe(input).hasProfile)
        _ = try await renderer.load(input, inputSpace: "sRGB")
        let preview = try await renderer.render(project: FilmProject(), frame: nil)
        // The initial strip uses the already materialized high-precision preview.
        #expect(preview === (try await renderer.render(project: FilmProject(), frame: nil)))
        var pixel = [Float](repeating: 0, count: 4)
        context.render(CIImage(cgImage: preview), toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 8, y: 8, width: 1, height: 1), format: .RGBAf, colorSpace: space)
        #expect(abs(pixel[0]) < 0.01 && abs(pixel[1] - 1) < 0.01 && abs(pixel[2]) < 0.01)
        await renderer.close()
    }

    @Test func untaggedScanAcceptsPersistedCustomICC() async throws {
        let input = try FilmTestFiles.directory().appending(path: "FilmUntagged-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: input) }
        var data = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0])
        func short(_ v: UInt16) { data.append(UInt8(v & 255)); data.append(UInt8(v >> 8)) }
        func long(_ v: UInt32) { short(UInt16(v & 65535)); short(UInt16(v >> 16)) }
        short(10)
        for (tag, type, count, value): (UInt16, UInt16, UInt32, UInt32) in [(256,3,1,1),(257,3,1,1),(258,3,3,134),(259,3,1,1),(262,3,1,2),(273,4,1,140),(277,3,1,3),(278,4,1,1),(279,4,1,6),(284,3,1,1)] {
            short(tag); short(type); long(count); long(value)
        }
        long(0); short(16); short(16); short(16); short(13107); short(26214); short(45875)
        try data.write(to: input)
        let renderer = FilmRenderer()
        let space = FilmRenderer.colorSpace("Adobe RGB")
        let profile = try #require(space.copyICCData()) as Data
        var project = FilmProject(); project.inputSpace = "Custom ICC"; project.inputProfile = profile
        let restored = try JSONDecoder().decode(FilmProject.self, from: JSONEncoder().encode(project))
        #expect(restored == project && restored.valid)
        #expect(try await !renderer.probe(input).hasProfile)
        let info = try await renderer.load(input, inputSpace: restored.inputSpace, inputProfile: restored.inputProfile)
        #expect(!info.hasProfile)
        let preview = try await renderer.render(project: restored, frame: nil)
        var pixel = [Float](repeating: 0, count: 4)
        CIContext().render(CIImage(cgImage: preview), toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: space)
        for (actual, expected) in zip(pixel.prefix(3), [Float(0.2), 0.4, 0.7]) { #expect(abs(actual - expected) < 0.005) }
        do {
            _ = try await renderer.load(input, inputSpace: "Custom ICC", inputProfile: Data([1, 2, 3]))
            Issue.record("Invalid ICC must not fall back silently")
        } catch { #expect(error is FilmFailure) }
        await renderer.close()
        do {
            _ = try await renderer.render(project: restored, frame: nil)
            Issue.record("Closing the scan must discard its materialized preview")
        } catch { #expect(error is FilmFailure) }
    }

    @Test @MainActor func firstImportSharesPreviewAndRestoredRotationUsesCachedPixels() async throws {
        let input = try FilmTestFiles.directory().appending(path: "FilmImportPreview-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: input) }
        let space = FilmRenderer.colorSpace("Display P3")
        let color = try #require(CIColor(red: 0.2, green: 0.7, blue: 0.4, alpha: 1, colorSpace: space))
        let source = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 512, height: 4096))
        try CIContext().writeTIFFRepresentation(of: source, to: input, format: .RGBA16, colorSpace: space, options: [:])
        let store = FilmStore()
        store.loadSource(input, restoring: nil)
        for _ in 0..<500 where store.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!store.busy && store.error == nil)
        #expect(store.info?.width == 512 && store.info?.height == 4096 && store.info?.depth == 16)
        #expect(store.image != nil && store.image === store.overview)
        let base = try #require(store.overview)
        #expect(base.height == 1800)

        // Renaming or checking the initial full scan makes it an intentional
        // export alongside the first hand-drawn detail.
        let whole = try #require(store.frame)
        let detail = FilmRect(x: 0.1, y: 0.1, width: 0.7, height: 0.7)
        store.setFrameChecked(whole.id, checked: true)
        store.drawFrame(detail)
        #expect(store.project.frames.first == whole && store.frame?.crop == detail)
        #expect(store.selection == [whole.id])
        store.undo()
        store.setFrameChecked(whole.id, checked: false)
        store.updateFrame { $0.name = "Whole scan" }
        store.drawFrame(detail)
        #expect(store.project.frames.map(\.name) == ["Whole scan", "01"])
        #expect(store.project.frames.first?.id == whole.id && store.project.frames.first?.crop == whole.crop)
        store.undo()
        store.undo()

        var restored = store.project
        restored.frames[0].crop = detail
        restored.frames[0].rotation = 90
        store.loadSource(input, restoring: restored)
        for _ in 0..<500 where store.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!store.busy && store.error == nil)
        #expect(store.project == restored)
        #expect(store.overview != nil && store.image != nil && store.image !== store.overview)
        #expect(store.image?.height == 1800)
        await store.renderer.close()
        do {
            _ = try await store.renderer.render(project: restored, frame: nil)
            Issue.record("Close must release cached preview pixels")
        } catch { #expect(error is FilmFailure) }
    }

    @Test @MainActor func projectDiskSaveAndFailedWritePreserveDirtyState() throws {
        let directory = try FilmTestFiles.directory().appending(path: "FilmSaveTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FilmStore()
        store.project.frames = [FilmFrame(name: "01")]
        let destination = directory.appending(path: "project.fffilm")
        #expect(store.writeProject(to: destination))
        #expect(!store.dirty)
        #expect(try JSONDecoder().decode(FilmProject.self, from: Data(contentsOf: destination)) == store.project)
        store.project.frames[0].rotation = 90
        #expect(!store.writeProject(to: directory.appending(path: "missing/project.fffilm")))
        #expect(store.dirty)
        #expect(store.projectURL == destination)
    }

    @Test @MainActor func failedImportCannotReportUnsavedProjectAsSaved() async throws {
        let directory = try FilmTestFiles.directory().appending(path: "FilmFailedImport-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FilmStore()
        store.project.frames = [FilmFrame(name: "01")]
        let destination = directory.appending(path: "project.fffilm")
        #expect(store.writeProject(to: destination))
        let savedData = try Data(contentsOf: destination)
        store.change { $0.frames[0].rotation = 90 }
        let editedProject = store.project
        store.loadSource(directory.appending(path: "missing.tiff"), restoring: nil)
        for _ in 0..<500 where store.busy {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!store.busy)
        #expect(store.error != nil)
        #expect(store.info == nil)
        var accepted: Bool?
        store.saveProject { accepted = $0 }
        #expect(accepted == false)
        #expect(store.dirty)
        #expect(store.project == editedProject)
        #expect(try Data(contentsOf: destination) == savedData)
    }

    @Test @MainActor func activeSheetRejectsCompetingDocumentActions() {
        let store = FilmStore()
        store.project.frames = [FilmFrame(name: "01")]
        store.presentingSheet = true
        var accepted: Bool?
        store.requestDiscard { accepted = $0 }
        #expect(accepted == false)
        store.saveProject { accepted = $0 }
        #expect(accepted == false)
        store.openScan(); store.openProject(); store.openExportSettings()
        #expect(store.presentingSheet && !store.busy && !store.exporting)
        let project = store.project
        store.undo(); store.redo()
        #expect(store.project == project)
    }

    @Test @MainActor func windowGuardRetainsAndForwardsSheetDelegate() throws {
        let coordinator = FilmWindowGuard.Coordinator(store: FilmBatchStore())
        weak var original: FilmSheetDelegateProbe?
        autoreleasepool {
            let delegate = FilmSheetDelegateProbe()
            coordinator.original = delegate
            original = delegate
        }
        // NSWindow retains neither delegate: the proxy must own its forwarded
        // delegate until dismissal, or native sheet completion can be lost.
        let retained = try #require(original)
        let selector = #selector(NSWindowDelegate.windowDidEndSheet(_:))
        #expect(coordinator.responds(to: selector))
        (coordinator as NSWindowDelegate).windowDidEndSheet?(Notification(name: NSWindow.didEndSheetNotification))
        #expect(retained.endedSheets == 1)

        // Closing restores the forwarded delegate and breaks the proxy's
        // strong ownership; no visible window or native file service is needed.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 32, height: 32), styleMask: [], backing: .buffered, defer: true)
        window.delegate = coordinator
        coordinator.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        #expect(window.delegate === retained)
        #expect(coordinator.original == nil)
        #expect(retained.closedWindows == 1)
    }

    @Test(arguments: [false, true]) @MainActor
    func switchingDuringDetectionReleasesInactiveSource(cancel: Bool) async throws {
        let directory = try FilmTestFiles.directory().appendingPathComponent("FilmBatchSwitch-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let extent = CGRect(x: 0, y: 0, width: 600, height: 32)
        var scan = CIImage(color: CIColor(red: 0.3, green: 0.3, blue: 0.3)).cropped(to: extent)
        for x in [196, 396] {
            scan = CIImage(color: .white).cropped(to: CGRect(x: x, y: 0, width: 8, height: 32)).composited(over: scan)
        }
        let urls = ["a.tiff", "b.tiff"].map { directory.appendingPathComponent($0) }
        for url in urls {
            try CIContext().writeTIFFRepresentation(of: scan, to: url, format: .RGBA16,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        let workspace = FilmBatchStore()
        defer { workspace.closeSources() }
        workspace.autoDetect = false
        try #require(workspace.appendScans(urls))
        for _ in 0..<500 where workspace.busy { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!workspace.busy && workspace.items.allSatisfy(\.initialized))
        let first = workspace.items[0], second = workspace.items[1]
        let source = await first.store.renderer.sourceIdentifier
        let initialDetection = try await first.store.renderer.detectFrameCandidates()
        first.store.zoom = 3
        let original = first.store.project

        // Switch while the real manual detector owns the source, outside the batch queue.
        first.store.detect()
        try #require(first.store.busy)
        workspace.select(second)
        if cancel { first.store.cancelDetection() }
        for _ in 0..<500 {
            let currentSource = await first.store.renderer.sourceIdentifier
            if !workspace.busy && first.store.sourceSuspended && currentSource != source { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!workspace.busy && first.store.sourceSuspended)
        #expect(workspace.activeID == second.id && !second.store.sourceSuspended)
        await #expect(throws: FilmFailure.self) {
            try await first.store.renderer.thumbnail(frame: FilmFrame(name: "probe"))
        }
        if cancel { #expect(first.store.project == original) }
        else { #expect(first.store.project.frames.count == 3 && !first.store.undoStack.isEmpty) }

        let project = first.store.project, history = first.store.undoStack
        workspace.select(first)
        for _ in 0..<500 where workspace.busy { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!workspace.busy && !first.store.sourceSuspended && first.store.error == nil)
        #expect(first.store.project == project && first.store.undoStack == history && first.store.zoom == 3)
        #expect(second.store.sourceSuspended)
        let resumedDetection = try await first.store.renderer.detectFrameCandidates()
        #expect(resumedDetection == initialDetection)
        let stages = await first.store.renderer.performance.measurements.map(\.stage)
        #expect(stages.contains(.preview) && !stages.contains(.coarseDetection))
        _ = try await first.store.renderer.thumbnail(frame: first.store.project.frames[0])

        // A subsequent warm round trip reuses the already displayed editor,
        // including its scroll and selection state.
        let image = try #require(first.store.image)
        let selected = first.store.selected
        workspace.select(second)
        for _ in 0..<500 where workspace.busy { try await Task.sleep(for: .milliseconds(10)) }
        try #require(workspace.activeID == second.id && first.store.sourceSuspended)
        workspace.select(first)
        for _ in 0..<500 where workspace.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!first.store.sourceSuspended && first.store.image === image)
        #expect(first.store.selected == selected && first.store.zoom == 3)
    }

    @Test func rotatedJPEGFlattensTransparentCornersAndThumbnailRotates() async throws {
        let directory = try FilmTestFiles.directory().appending(path: "FilmJPEG-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appending(path: "source.tiff")
        let space = FilmRenderer.colorSpace("sRGB")
        let source = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))
        try CIContext().writeTIFFRepresentation(of: source, to: input, format: .RGBA16, colorSpace: space, options: [:])
        let renderer = FilmRenderer()
        _ = try await renderer.load(input, inputSpace: "sRGB")
        let quarterTurn = FilmFrame(name: "01", rotation: 90)
        let thumbnail = try await renderer.thumbnail(frame: quarterTurn)
        #expect(thumbnail.width == 30 && thumbnail.height == 60)
        var project = FilmProject(); project.exportJPEG = true
        let output = directory.appending(path: "rotated.jpg")
        try await renderer.export(project: project, frame: FilmFrame(name: "01", rotation: 45), to: output)
        let imageSource = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let jpeg = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        let context = CIContext()
        var corner = [UInt8](repeating: 0, count: 4)
        context.render(CIImage(cgImage: jpeg), toBitmap: &corner, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: space)
        #expect(corner[0] > 235 && corner[1] > 235 && corner[2] > 235)
        await renderer.close()
    }

    /// Old grading data is ignored on decode and never reaches preview/export.
    @Test func legacyProjectLoadsGeometryAndExportsUnadjustedPixels() async throws {
        let directory = try FilmTestFiles.directory().appending(path: "FilmSlicing-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let space = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
        let color = try #require(CIColor(red: 0.8, green: 0.5, blue: 0.2, alpha: 1, colorSpace: space))
        let source = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 64))
        let input = directory.appending(path: "source.tiff")
        let context = CIContext()
        try context.writeTIFFRepresentation(of: source, to: input, format: .RGBA16, colorSpace: space, options: [:])
        var clean = FilmProject()
        clean.sourcePath = input.path
        clean.frames = [FilmFrame(name: "01", crop: FilmRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), rotation: 90)]
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(clean)) as? [String: Any])
        old["kind"] = "colorNegative"; old["editingSpace"] = "adobeRGB"
        old["mask"] = ["enabled": true, "red": 0.2, "green": 0.5, "blue": 0.8]
        var frames = try #require(old["frames"] as? [[String: Any]])
        frames[0]["adjustments"] = ["exposure": 5, "contrast": 2, "saturation": 0, "curves": ["channels": []]]
        frames[0]["maskOverride"] = old["mask"]; old["frames"] = frames
        let project = try JSONDecoder().decode(FilmProject.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(project == clean && project.valid)
        let saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any])
        #expect(saved["kind"] == nil && saved["mask"] == nil && saved["editingSpace"] == nil)
        let renderer = FilmRenderer()
        let info = try await renderer.load(input, inputSpace: "sRGB")
        #expect(info.width == 128 && info.height == 64 && info.depth == 16 && info.hasProfile)
        let preview = try await renderer.render(project: project, frame: project.frames[0])
        #expect(preview.width == 32 && preview.height == 64)
        var pixel = [Float](repeating: 0, count: 4)
        context.render(CIImage(cgImage: preview), toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 16, y: 32, width: 1, height: 1), format: .RGBAf, colorSpace: space)
        for (actual, expected) in zip(pixel.prefix(3), [Float(0.8), 0.5, 0.2]) { #expect(abs(actual - expected) < 0.01) }
        for jpeg in [false, true] {
            var export = project; export.exportJPEG = jpeg
            let output = directory.appending(path: jpeg ? "frame.jpg" : "frame.tiff")
            try await renderer.export(project: export, frame: export.frames[0], to: output)
            let imageSource = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
            #expect(image.width == 32 && image.height == 64)
            #expect(image.bitsPerComponent == (jpeg ? 8 : 16))
            #expect(image.colorSpace != nil)
            context.render(CIImage(cgImage: image), toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 16, y: 32, width: 1, height: 1), format: .RGBAf, colorSpace: space)
            for (actual, expected) in zip(pixel.prefix(3), [Float(0.8), 0.5, 0.2]) { #expect(abs(actual - expected) < 0.02) }
        }
        let strip = try await renderer.render(project: project, frame: nil)
        #expect(strip.width == 128 && strip.height == 64)
        let previewFFF = directory.appending(path: "preview.fff")
        try context.writeTIFFRepresentation(of: source, to: previewFFF, format: .RGBA8, colorSpace: space, options: [:])
        do {
            _ = try await renderer.load(previewFFF, inputSpace: "sRGB")
            Issue.record("An 8-bit FFF thumbnail must not be accepted")
        } catch { #expect(error is FilmFailure) }
        await renderer.close()
    }

    @Test @MainActor func frameNamesAdvanceAfterDeletionAndManualRenaming() {
        let store = FilmStore()
        store.addFrame(); store.addFrame(); store.addFrame()
        store.selected = store.project.frames[0].id
        store.removeFrame(); store.addFrame()
        #expect(store.project.frames.map(\.name) == ["02", "03", "04"])
        store.updateFrame { $0.name = "99" }; store.addFrame()
        #expect(store.frame?.name == "100")
        // User-defined labels do not participate in numeric numbering; large labels stay exact.
        store.project.frames = [FilmFrame(name: "Roll A"), FilmFrame(name: "2147483647")]
        store.addFrame(); #expect(store.frame?.name == "2147483648")
        store.project.frames = [FilmFrame(name: "01"), FilmFrame(name: String(Int.max))]
        store.addFrame(); #expect(store.frame?.name == "02")
        #expect(store.project.valid)
    }

    @Test @MainActor func batchFrameDrawingKeepsToolAndSeparateHistory() {
        let store = FilmStore()
        let first = FilmRect(x: 0.1, y: 0.1, width: 0.7, height: 0.2)
        let second = FilmRect(x: 0.1, y: 0.4, width: 0.7, height: 0.2)
        let third = FilmRect(x: 0.1, y: 0.7, width: 0.7, height: 0.2)
        store.drawMode = 1
        store.batchDrawing = true
        #expect(!store.dirty)
        #expect(store.undoStack.isEmpty)

        store.drawFrame(first)
        #expect(store.drawMode == 1)
        store.drawFrame(second)
        #expect(store.drawMode == 1)
        #expect(store.project.frames.map(\.crop) == [first, second])
        #expect(store.project.frames.map(\.name) == ["01", "02"])
        #expect(store.frame?.crop == second)
        #expect(store.undoStack.count == 2)

        store.undo()
        #expect(store.project.frames.map(\.crop) == [first])
        #expect(store.drawMode == 1 && store.batchDrawing)
        store.redo()
        #expect(store.project.frames.map(\.crop) == [first, second])

        store.batchDrawing = false
        store.drawFrame(third)
        #expect(store.project.frames.map(\.crop) == [first, second, third])
        #expect(store.drawMode == 0 && store.frame?.crop == third)
        store.undo()
        #expect(store.project.frames.map(\.crop) == [first, second])
    }

    @Test @MainActor func manualFrameLimitPreservesSelectionAndUndo() {
        let store = FilmStore()
        store.project.frames = (1...FilmProject.maximumFrames).map { FilmFrame(name: String($0)) }
        store.selected = store.project.frames.last?.id
        let previous = store.project, selected = store.selected
        store.addFrame()
        #expect(store.project == previous && store.selected == selected)
        #expect(store.undoStack.isEmpty && store.redoStack.isEmpty)
        #expect(store.notice.contains("1000"))
    }

    @Test @MainActor func detectionHonorsFrameLimitAndNumericNames() async throws {
        // Exercise the real renderer so capacity checks include actual detection results.
        let url = try FilmTestFiles.directory().appendingPathComponent("FilmLimit-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let extent = CGRect(x: 0, y: 0, width: 600, height: 32)
        var scan = CIImage(color: CIColor(red: 0.3, green: 0.3, blue: 0.3)).cropped(to: extent)
        for x in [196, 396] {
            scan = CIImage(color: .white).cropped(to: CGRect(x: x, y: 0, width: 8, height: 32)).composited(over: scan)
        }
        try CIContext().writeTIFFRepresentation(of: scan, to: url, format: .RGBA16,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let store = FilmStore()
        _ = try await store.renderer.load(url, inputSpace: "sRGB")
        try #require(try await store.renderer.detectFrames().count == 3)
        func finishDetection() async throws {
            for _ in 0..<500 {
                if !store.busy { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!store.busy)
        }
        func detect() async throws {
            store.detect()
            try await finishDetection()
        }
        for count in [997, 998, 1000] {
            store.project.frames = (1...count).map {
                FilmFrame(name: String($0), crop: FilmRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
            }
            store.selected = store.project.frames.last?.id
            store.selection = Set([store.selected].compactMap { $0 })
            store.undoStack = []; store.redoStack = []; store.notice = ""
            let previous = store.project, selected = store.selected, selection = store.selection
            try await detect()
            if count == 997 {
                #expect(store.project.frames.count == 1000 && store.project.valid)
                #expect(store.project.frames.suffix(3).map(\.name) == ["998", "999", "1000"])
                store.undo(); #expect(store.project == previous)
            } else {
                #expect(store.project == previous && store.selected == selected && store.selection == selection)
                #expect(store.undoStack.isEmpty && store.redoStack.isEmpty && store.notice.contains("1000"))
            }
        }
        store.project.frames = [FilmFrame(name: "02"), FilmFrame(name: "04")]
        try await detect()
        #expect(store.project.frames.map(\.name) == ["02", "04", "05", "06", "07"])
        store.project.frames = [FilmFrame(name: "01")]
        store.undoStack = []
        let placeholder = store.project
        try await detect()
        #expect(store.project.frames.map(\.name) == ["01", "02", "03"])
        #expect(store.undoStack.map(\.project) == [placeholder])
        let detected = store.project
        try await detect()
        #expect(store.project == detected && store.undoStack.map(\.project) == [placeholder])
        store.updateFrame { $0.crop.x += 0.01; $0.crop.width -= 0.01; $0.name = "Manual" }
        let edited = store.project
        try await detect()
        #expect(store.project == edited)
        store.undo()
        #expect(store.project == detected)
        store.undo()
        #expect(store.project == placeholder)
        store.redo()
        try await detect()
        #expect(store.project == detected)
        let middle = detected.frames[1]
        store.select(middle.id)
        store.updateFrame { $0.name = "Anchor"; $0.rotation = 1.25 }
        let reference = try #require(store.frame)
        store.calibrateCurrentFrame()
        try await finishDetection()
        #expect(store.detectionOptions.calibrationSlot == middle.detection?.slot)
        #expect(store.detectionOptions.calibrationAngle == 1.25)
        #expect(store.frame == reference)
        store.clearCalibration()
        try await finishDetection()
        #expect(store.detectionOptions.calibration == nil && store.detectionOptions.calibrationSlot == nil)

        // Draw one frame first, then recover both neighbors without taking ownership
        // of the hand crop or appending a duplicate of its physical slot.
        store.change { $0.frames.removeAll() }
        store.drawFrame(middle.crop)
        store.updateFrame { $0.name = "Hand crop" }
        let hand = try #require(store.frame)
        store.selection = [hand.id]
        let before = store.project
        try await detect()
        try #require(store.project.frames.count == 3)
        #expect(store.project.frames[1] == hand && store.selection == [hand.id])
        let recovered = store.project
        store.undo()
        #expect(store.project == before)
        store.redo()
        #expect(store.project == recovered)
        store.moveFrame(-1)
        let reordered = store.project
        try await detect()
        #expect(store.project == reordered)
        store.change { $0.filmFormat = .film135 }
        store.calibrateCurrentFrame()
        try await finishDetection()
        #expect(store.detectionOptions.format == .film135)
        #expect(store.detectionOptions.calibration == hand.crop && store.detectionOptions.calibrationSlot == nil)
        #expect(store.frame == hand)
        await store.renderer.close()
    }

    @Test @MainActor func reviewNavigatesUncertainEdgesAndFramesWithoutEditing() {
        let store = FilmStore()
        let first = FilmRect(x: 0.125, y: 0.25, width: 0.25, height: 0.5)
        let second = FilmRect(x: 0.625, y: 0.25, width: 0.25, height: 0.5)
        let inferred = FilmFrameCandidate(slot: first, crop: first, base: .zero,
            edges: [.left: .inferred, .right: .needsRefinement, .top: .reliable, .bottom: .reliable])
        let weakBase = FilmFrameCandidate(slot: second, crop: second, base: .zero,
            edges: [.left: .reliable, .right: .reliable, .top: .reliable, .bottom: .reliable],
            confidence: FilmDetectionConfidence(base: 0.2, separation: 1, geometry: 1,
                edges: [.left: 1, .right: 1, .top: 1, .bottom: 1]))
        let a = FilmFrame(name: "A", crop: first, detection: inferred)
        let b = FilmFrame(name: "B", crop: second, detection: weakBase)
        store.project.frames = [a, b]
        store.selected = a.id
        store.selection = [b.id]
        store.zoom = 3
        store.showStrip = false
        let project = store.project
        #expect(store.reviewTargets.count == 3)
        store.nextReviewTarget()
        #expect(store.showStrip && store.zoom == 3 && store.reviewTarget?.edge == .left)
        #expect(store.canvasCenter == CGPoint(x: 0.125, y: 0.5))
        store.nextReviewTarget()
        #expect(store.reviewTarget?.edge == .right && store.canvasCenter.x == 0.375)
        store.nextReviewTarget()
        #expect(store.selected == b.id && store.canvasCenter == CGPoint(x: 0.75, y: 0.5))
        store.nextReviewTarget()
        #expect(store.selected == a.id && store.reviewTarget?.edge == .left)
        #expect(store.project == project && store.undoStack.isEmpty && store.selection == [b.id])
        store.updateFrame { $0.crop = $0.crop.resizing(.left, by: 0.02) }
        #expect(store.reviewTargets.count == 2)
        store.nextReviewTarget()
        #expect(store.reviewTarget == FilmStore.ReviewTarget(frameID: a.id, edge: .right))
        #expect(store.selection == [b.id])
        store.undo()
        #expect(store.reviewTargets.count == 3)
        store.updateFrame { $0.rotation = 90 }
        #expect(store.reviewTargets.count == 1)
        store.nextReviewTarget()
        #expect(store.selected == b.id)
        store.undo()
        #expect(store.reviewTargets.count == 3)
    }

    @Test @MainActor func frameGeometrySupportsGroupedUndoAndBatchRemoval() {
        let store = FilmStore()
        store.addFrame(); store.addFrame()
        let original = store.project
        store.beginEdit()
        store.updateFrame { $0.crop.x = 0.15 }
        store.updateFrame { $0.rotation = 90 }
        store.endEdit()
        let edited = store.project
        #expect(edited != original)
        store.undo(); #expect(store.project == original)
        store.redo(); #expect(store.project == edited)
        store.moveFrame(-1)
        #expect(store.project.frames.first?.id == store.selected)
        store.selection = Set(store.project.frames.map(\.id))
        store.removeFrame(); #expect(store.project.frames.isEmpty)
        store.undo(); #expect(store.project.frames.count == 2)
    }
}

/// A sheet callback probe with no window or global owner of its own.
@MainActor private final class FilmSheetDelegateProbe: NSObject, NSWindowDelegate {
    var endedSheets = 0
    var closedWindows = 0
    func windowDidEndSheet(_ notification: Notification) { endedSheets += 1 }
    func windowWillClose(_ notification: Notification) { closedWindows += 1 }
}
#endif

#if os(macOS)
import SwiftUI
import AppKit

struct FilmWorkbenchView: View {
    /// One batch-owned editor retains history and viewport across scan switches.
    /// FilmBatchView owns navigation and the shared export presentation.
    @Bindable var store: FilmStore
    @State private var dropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Split-pane minimums plus the divider: the narrowest window that keeps both
    /// panes visible. ContentView raises the window minimum to this while the
    /// film tab is showing, instead of the calculator's smaller default.
    static let canvasMinimumWidth: CGFloat = 500
    static let inspectorMinimumWidth: CGFloat = 300
    static var minimumWindowWidth: CGFloat { canvasMinimumWidth + inspectorMinimumWidth + 20 }

    var body: some View {
        scanDropTarget
        .overlay {
            if dropTargeted && (store.workspace?.canAdd ?? store.canImportScan) {
                // Highlight both empty and loaded workbenches without moving their controls.
                RoundedRectangle(cornerRadius: 10).stroke(Palette.text, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                    .padding(6)
                    .overlay(alignment: .top) {
                        Text(filmText("松开以导入扫描", "Release to import scan"))
                            .padding(10).background(Palette.surface, in: RoundedRectangle(cornerRadius: 6)).padding(12)
                    }
                    .allowsHitTesting(false)
            }
        }
        .background(Palette.background)
        .toolbar { toolbar }
        .sheet(isPresented: Binding(get: { store.exportController.isPresented },
                                    set: { if !$0 { store.exportController.dismiss() } }),
               onDismiss: { store.exportController.didDismiss() }) {
            FilmExportSheet(controller: store.exportController, parentWindow: store.window,
                            frameCount: store.project.frames.count)
        }
        .alert(filmText("操作未完成", "Operation failed"), isPresented: Binding(get: { store.workspace == nil && store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button(filmText("好", "OK")) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .onChange(of: store.canImportScan) { _, allowed in if !allowed { dropTargeted = false } }
        .focusedSceneValue(\.filmStore, store)
    }

    @ViewBuilder private var scanDropTarget: some View {
        if #available(macOS 26, *) {
            workbench.dropDestination(for: URL.self, isEnabled: store.workspace?.canAdd ?? store.canImportScan) { urls, _ in
                dropTargeted = false
                store.importDroppedScans(urls)
            }
            .onDropSessionUpdated { session in
                dropTargeted = (store.workspace?.canAdd ?? store.canImportScan) && (session.phase == .entering || session.phase == .active)
            }
        } else {
            // Keep the established Transferable API for the macOS 15 deployment target.
            workbench.dropDestination(for: URL.self) { urls, _ in
                dropTargeted = false
                return store.importDroppedScans(urls)
            } isTargeted: { dropTargeted = $0 && (store.workspace?.canAdd ?? store.canImportScan) }
        }
    }

    private var workbench: some View {
        HSplitView {
            VStack(spacing: 0) {
                if store.info == nil {
                    ContentUnavailableView {
                        Label(filmText("胶片工作台", "Film workbench"), systemImage: "film")
                    } description: {
                        Text(filmText("拖入或导入 TIFF / Flextight FFF 扫描，分割、裁切并导出。", "Drop or import a TIFF / Flextight FFF scan to split, crop and export frames."))
                    } actions: {
                        Button(filmText("导入扫描", "Import scan")) { store.openScan() }
                        Button(filmText("打开项目", "Open project")) { store.openProject() }
                    }
                } else {
                    canvasToolbar
                    sourceIdentity
                    FilmCanvas(store: store, drawMode: $store.drawMode)
                    frameStrip
                }
                if !store.notice.isEmpty {
                    HStack {
                        Text(store.notice).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Spacer()
                        Button { store.notice = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel(filmText("关闭提示", "Dismiss notice"))
                    }.padding(10)
                }
                if store.busy {
                    HStack { ProgressView().controlSize(.small); Text(store.detecting ? store.progress : filmText("正在处理…", "Processing…")); Spacer()
                        if store.detecting { Button(filmText("取消框选", "Cancel detection")) { store.cancelDetection() }.accessibilityIdentifier("film-cancel-detection") }
                    }.padding(10)
                }
                FilmExportStatusView(controller: store.exportController)
            }.frame(minWidth: Self.canvasMinimumWidth, maxWidth: .infinity, maxHeight: .infinity)
            inspector.frame(minWidth: Self.inspectorMinimumWidth, idealWidth: 330, maxWidth: 380)
        }
        .contentShape(Rectangle())
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if store.workspace == nil {
            Button { store.openScan() } label: { Label(filmText("导入", "Import"), systemImage: "plus") }.disabled(store.busy || store.exporting || store.hasPresentedSheet)
            Menu {
                Button(filmText("打开项目", "Open project")) { store.openProject() }
                Button(filmText("保存项目", "Save project")) { store.saveProject() }.disabled(store.info == nil)
                Button(filmText("项目另存为…", "Save project as…")) { store.saveProject(asNew: true) }.disabled(store.info == nil)
            } label: { Text(filmText("项目", "Project")) }.disabled(store.busy || store.exporting || store.hasPresentedSheet)
            }
            Button { store.undo() } label: { Label(filmText("撤销", "Undo"), systemImage: "arrow.uturn.backward") }.disabled(store.undoStack.isEmpty || store.busy || store.exporting || store.hasPresentedSheet)
            Button { store.redo() } label: { Label(filmText("重做", "Redo"), systemImage: "arrow.uturn.forward") }.disabled(store.redoStack.isEmpty || store.busy || store.exporting || store.hasPresentedSheet)
        }
    }
    private var canvasToolbar: some View {
        HStack {
            Picker(filmText("视图", "View"), selection: $store.showStrip) {
                Text(filmText("整条", "Strip")).tag(true)
                Text(filmText("单帧", "Frame")).tag(false)
            }.pickerStyle(.segmented).frame(width: 140).accessibilityIdentifier("film-view-picker")
                .disabled(store.busy || store.hasPresentedSheet)
            Spacer()
            // Toolbar, keyboard and native gestures share the same bounded store zoom.
            Button { store.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                .help(filmText("缩小", "Zoom out") + " (⌘−)")
                .accessibilityLabel(filmText("缩小", "Zoom out")).accessibilityIdentifier("film-zoom-out")
                .disabled(!store.canZoom || store.zoom <= FilmZoom.levels.first!)
            Text("\(Int((store.zoom * 100).rounded()))%").font(.caption.monospacedDigit())
                .frame(width: 42).accessibilityIdentifier("film-zoom-value")
            Button { store.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                .help(filmText("放大", "Zoom in") + " (⌘+)")
                .accessibilityLabel(filmText("放大", "Zoom in")).accessibilityIdentifier("film-zoom-in")
                .disabled(!store.canZoom || store.zoom >= FilmZoom.levels.last!)
            Button(filmText("适合", "Fit")) { store.fitCanvas() }
                .help(filmText("适合", "Fit") + " (⌘0)").accessibilityIdentifier("film-zoom-fit")
                .disabled(!store.canZoom)
        }.padding(10)
    }
    private var sourceIdentity: some View {
        // Keep scan identity beside the preview so frame selection never hides its source.
        VStack(alignment: .leading, spacing: 3) {
            Text(store.sourceFileName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 6) {
                Text(filmText("相对主目录", "Relative to Home"))
                    .foregroundStyle(.secondary)
                Text(store.sourceRelativePath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(store.sourceRelativePath)
            }
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .accessibilityLabel(filmText("相对主目录路径", "Path relative to Home") + ": " + store.sourceRelativePath)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
    private var frameStrip: some View {
        ScrollViewReader { proxy in
            frameThumbnails.onChange(of: store.reviewRevision) { _, _ in
                if let selected = store.selected { proxy.scrollTo(selected, anchor: .center) }
            }
        }
    }
    private var frameThumbnails: some View {
        let flagged = Set(store.reviewTargets.map(\.frameID))
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(store.project.frames) { frame in
                    let isCurrent = store.selected == frame.id
                    let needsReview = flagged.contains(frame.id)
                    VStack(spacing: 5) {
                        // Highlight = the frame being viewed; the checkbox = batch export membership.
                        Button { store.showStrip = false; store.select(frame.id) } label: {
                            VStack(spacing: 3) {
                                FilmFrameThumbnail(store: store, frame: frame)
                                    .overlay(alignment: .topTrailing) {
                                        if needsReview {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .foregroundStyle(.orange).padding(2)
                                                .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 3))
                                        }
                                    }
                                Text(frame.name).font(.caption.monospacedDigit())
                            }.padding(5)
                                .background(isCurrent ? Color.white.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                .overlay { if isCurrent { RoundedRectangle(cornerRadius: 6).stroke(Palette.text.opacity(0.7), lineWidth: 1.5) } }
                        }.buttonStyle(.plain).accessibilityLabel(filmText("选择帧", "Select frame") + " " + frame.name)
                            .accessibilityValue(needsReview ? filmText("需复核", "Needs review") : "")
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                            .disabled(store.busy || store.hasPresentedSheet)
                        Toggle(filmText("批量导出", "Include in export") + " " + frame.name,
                               isOn: Binding(get: { store.selection.contains(frame.id) }, set: { store.setFrameChecked(frame.id, checked: $0) }))
                            .toggleStyle(.checkbox).labelsHidden()
                            .help(filmText("勾选后可批量导出", "Check to include in batch export"))
                            .disabled(!store.canImportScan)
                    }
                }
            }.padding(10)
        }.frame(height: 120).background(Palette.surface)
    }

    private var inspector: some View {
        let locked = store.info == nil || !store.canImportScan
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(filmText("胶片分割", "Film slicing")).font(.title2.weight(.semibold))
                    if let info = store.info { Text("\(info.width) × \(info.height) · \(info.depth)-bit").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    // Source profile information remains relevant to faithful image export.
                    if let info = store.info {
                        Text((info.hasProfile ? filmText("嵌入配置：", "Embedded profile: ") : filmText("指定输入：", "Assigned input: ")) + info.profileName)
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Text(filmText("分帧与裁切", "Frames & crop")).font(.headline)
                    cropControls
                }.padding(16)
            }.disabled(locked)
            // Pinned so export stays reachable however long the crop controls grow.
            Divider()
            exportControls.padding(16).disabled(locked)
        }
        // While a job runs the inspector is paused rather than gone; ease into and out of that state.
        .opacity(store.exporting ? 0.75 : 1)
        .animation(.easeOut(duration: 0.15), value: store.exporting)
    }

    private var cropControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            // A format change informs the next detection without moving existing crops.
            Picker(filmText("胶片规格", "Film format"), selection: Binding(get: { store.project.filmFormat }, set: { value in store.change { $0.filmFormat = value } })) {
                Text(String(format: filmText("自动（%@）", "Automatic (%@)"), store.info?.layout.format?.title ?? filmText("未识别", "Unknown")))
                    .tag(Optional<FilmFormat>.none)
                ForEach(FilmFormat.allCases, id: \.self) { format in
                    Text(format.title).tag(Optional(format))
                }
            }
            .accessibilityIdentifier("film-format-picker")
            .help(filmText("规格用于下次自动框选和添加帧，现有裁切框保持不变。", "The format guides the next detection and Add frame. Existing crops stay in place."))
            Button(filmText("自动框选画面", "Detect frames")) { store.detect() }
                .accessibilityIdentifier("film-detect-frames")
            let count = store.reviewTargets.count
            if count > 0 {
                Button {
                    store.nextReviewTarget()
                } label: {
                    Label(String(format: filmText("定位下一处复核点（%d）", "Next review point (%d)"), count),
                          systemImage: "scope")
                }
                .help(filmText("在整条视图定位待复核的边界或画面，保留缩放和导出勾选。",
                               "Locate an uncertain edge or frame in strip view. Zoom and export checks are preserved."))
                .accessibilityIdentifier("film-review-next")
            }
            Picker(filmText("画布工具", "Canvas tool"), selection: $store.drawMode) {
                Text(filmText("选择", "Select")).tag(0)
                Text(filmText("框选新帧", "Draw frame")).tag(1)
                Text(filmText("采样片基", "Sample film base")).tag(2)
            }.onChange(of: store.drawMode) { _, mode in if mode != 0 { store.showStrip = true } }
            .accessibilityIdentifier("film-canvas-tool")
            if store.drawMode == 1 {
                Toggle(filmText("批量框选", "Batch drawing"), isOn: $store.batchDrawing)
                    .toggleStyle(.checkbox)
                    .help(filmText("开启后可连续拖拽框选多个新帧；切换画布工具即可结束。", "Keep drawing new frames after each drag. Switch canvas tools to finish."))
                    .accessibilityIdentifier("film-batch-drawing")
            }
            if store.drawMode == 2 {
                Text(filmText("点击干净、未曝光的片基区域。", "Click a clean, unexposed film edge."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(filmText("在视图中心取样", "Sample at view center")) {
                    store.sampleFilmBase(at: store.canvasCenter); store.drawMode = 0
                }.accessibilityIdentifier("film-sample-center")
            }
            if store.detectionOptions.base != nil {
                Button(filmText("清除片基取样", "Clear film base sample")) { store.clearFilmBase() }
                    .accessibilityIdentifier("film-clear-base")
            }
            Button(filmText("以当前帧校准", "Calibrate from current frame")) { store.calibrateCurrentFrame() }
                .disabled(store.frame == nil || store.project.hasPlaceholderFrame)
                .help(filmText("用当前帧帮助寻找其他自动框的边界，保留手工修改。", "Use this frame to refine other automatic frames. Manual edits are kept."))
                .accessibilityIdentifier("film-calibrate-frame")
            if store.detectionOptions.calibration != nil {
                Button(filmText("清除画面校准", "Clear frame calibration")) { store.clearCalibration() }
                    .accessibilityIdentifier("film-clear-calibration")
            }
            HStack {
                Button(filmText("添加帧", "Add frame")) { store.addFrame() }
                    .accessibilityIdentifier("film-add-frame")
                    .help(filmText("紧接上一帧添加，按胶片规格设置帧高。", "Add directly after the previous frame using the film format's frame length."))
                Button(filmText("删除所选", "Remove selected")) { store.removeFrame() }.disabled(store.frame == nil)
            }
            if let frame = store.frame {
                if let candidate = frame.detection, frame.rotation == 0 { reviewDetails(frame, candidate: candidate) }
                TextField(filmText("帧名称", "Frame name"), text: Binding(get: { store.frame?.name ?? "" }, set: { name in store.updateFrame { $0.name = name } }))
                cropField("X", key: \.x, range: 0...max(0, 1 - frame.crop.width))
                cropField("Y", key: \.y, range: 0...max(0, 1 - frame.crop.height))
                cropField(filmText("宽度", "Width"), key: \.width, range: 0.002...max(0.002, 1 - frame.crop.x))
                cropField(filmText("高度", "Height"), key: \.height, range: 0.002...max(0.002, 1 - frame.crop.y))
                Menu(filmText("裁切比例", "Aspect ratio")) {
                    Button(filmText("自由（保持当前）", "Free (keep current)")) { }
                    ForEach([1.0, 1.5, 4.0 / 3.0, 16.0 / 9.0], id: \.self) { ratio in
                        Button(String(format: "%.2f:1", ratio)) {
                            guard let info = store.info else { return }
                            store.updateFrame { frame in
                                let height = frame.crop.width * Double(info.width) / (ratio * Double(info.height))
                                if height <= 1 - frame.crop.y { frame.crop.height = height }
                                else { frame.crop.width = frame.crop.height * ratio * Double(info.height) / Double(info.width) }
                            }
                        }
                    }
                }
                FilmSlider(label: filmText("旋转 / 拉直", "Rotate / straighten"), value: Binding(get: { store.frame?.rotation ?? 0 }, set: { value in store.updateFrame { $0.rotation = value } }), range: -180...180, store: store)
                HStack {
                    // Core Image uses a bottom-left origin: positive angles rotate counterclockwise.
                    Button("↶ 90°") { store.updateFrame { $0.rotation = ($0.rotation + 90).truncatingRemainder(dividingBy: 360) } }
                    Button("↷ 90°") { store.updateFrame { $0.rotation = ($0.rotation - 90).truncatingRemainder(dividingBy: 360) } }
                    Button(filmText("前移", "Earlier")) { store.moveFrame(-1) }
                    Button(filmText("后移", "Later")) { store.moveFrame(1) }
                }.controlSize(.small)
            }
        }
    }
    private func reviewDetails(_ frame: FilmFrame, candidate: FilmFrameCandidate) -> some View {
        let edges = store.unresolvedEdges(for: frame)
        let confidence = store.currentConfidence(for: frame)
        let concerns = [
            confidence?.weakBase == true ? filmText("片基依据不足", "Weak film-base evidence") : nil,
            confidence?.weakSeparation == true ? filmText("帧间隙不明显", "Unclear frame gaps") : nil,
            confidence?.weakGeometry == true ? filmText("边界拟合不稳定", "Unstable edge fit") : nil
        ].compactMap { $0 }
        let flagged = !edges.isEmpty || confidence?.needsReview == true
        return VStack(alignment: .leading, spacing: 4) {
            if flagged {
                Label(filmText("建议复核", "Review recommended"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                if !concerns.isEmpty { Text(concerns.joined(separator: " · ")) }
                ForEach(edges, id: \.self) { edge in
                    let side = switch edge {
                    case .left: filmText("左边", "Left")
                    case .right: filmText("右边", "Right")
                    case .top: filmText("上边", "Top")
                    case .bottom: filmText("下边", "Bottom")
                    }
                    let reason = switch candidate.edges[edge] {
                    case .inferred: filmText("分界不确定，已保留重叠", "Uncertain boundary, overlap kept")
                    case .needsRefinement: filmText("边界较弱", "Weak transition")
                    default: filmText("未找到可靠边界", "No reliable boundary")
                    }
                    let focused = store.reviewTarget == FilmStore.ReviewTarget(frameID: frame.id, edge: edge)
                    Label(side + " · " + reason, systemImage: focused ? "scope" : "minus")
                        .foregroundStyle(focused ? Color.orange : Color.secondary)
                }
            } else if confidence != nil {
                Label(filmText("自动框选依据充分", "Strong detection evidence"), systemImage: "viewfinder")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("film-review-details")
    }

    private func cropField(_ label: String, key: WritableKeyPath<FilmRect, Double>, range: ClosedRange<Double>) -> some View {
        FilmSlider(label: label, value: Binding(get: { store.frame?.crop[keyPath: key] ?? 0 }, set: { value in store.updateFrame { $0.crop[keyPath: key] = value } }), range: range, store: store)
    }
    private var exportControls: some View {
        let frames = store.project.frames
        let checked = frames.filter { store.selection.contains($0.id) }.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(filmText("导出", "Export")).font(.headline)
                Spacer()
                Text(String(format: filmText("已勾选 %d / %d 帧", "%d of %d frames checked"), checked, frames.count))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(.easeOut(duration: 0.15), value: checked)
                    .accessibilityIdentifier("film-checked-count")
            }
            HStack {
                Button(filmText("全选", "Check all")) { frames.forEach { store.setFrameChecked($0.id, checked: true) } }
                    .disabled(checked == frames.count)
                    .accessibilityIdentifier("film-check-all")
                Button(filmText("清除勾选", "Clear checks")) { frames.forEach { store.setFrameChecked($0.id, checked: false) } }
                    .disabled(checked == 0)
                    .accessibilityIdentifier("film-clear-checks")
            }.controlSize(.small)
            Button { store.openExportSettings() } label: {
                Text(filmText("导出…", "Export…")).frame(maxWidth: .infinity)
            }.controlSize(.large)
                .accessibilityIdentifier("film-open-export")
        }
    }
}

private struct FilmThumbnailRequest: Equatable {
    let frame: FilmFrame
    let sourceGeneration: Int
}

private struct FilmFrameThumbnail: View {
    let store: FilmStore
    let frame: FilmFrame
    @State private var rotated: CGImage?

    var body: some View {
        Group {
            if frame.rotation != 0 {
                if let rotated {
                    Image(decorative: rotated, scale: 1).resizable().scaledToFit().frame(width: 96, height: 60)
                } else {
                    ProgressView().frame(width: 96, height: 60)
                }
            } else if let overview = store.overview,
                      let crop = overview.cropping(to: CGRect(x: frame.crop.x * Double(overview.width), y: frame.crop.y * Double(overview.height), width: frame.crop.width * Double(overview.width), height: frame.crop.height * Double(overview.height)).integral) {
                Image(decorative: crop, scale: 1).resizable().scaledToFit().frame(width: 96, height: 60)
            }
        }
        .task(id: FilmThumbnailRequest(frame: frame, sourceGeneration: store.sourceGeneration)) {
            // Rotated thumbnails use the same geometry as frame preview/export and
            // refresh when either the frame or underlying source changes.
            rotated = nil
            guard frame.rotation != 0, store.info != nil else { return }
            do {
                let image = try await store.renderer.thumbnail(frame: frame)
                if !Task.isCancelled { rotated = image }
            } catch { rotated = nil }
        }
    }
}

/// Native numeric fields provide a keyboard alternative to every adjustment slider.
struct FilmSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let store: FilmStore
    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                TextField(label, value: $value, format: .number.precision(.fractionLength(0...3)))
                    .frame(width: 78).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
            }
            Slider(value: $value, in: range, onEditingChanged: { if $0 { store.beginEdit() } else { store.endEdit() } }).accessibilityLabel(label)
        }
    }
}

private struct FilmCanvasBorder: Equatable {
    let id: UUID
    let edge: FilmCropEdge
}

private struct FilmCanvasDisplayRequest: Equatable {
    let identity: FilmCanvasIdentity
    let sourceSize: CGSize
    let layout: FilmCanvasLayout
    let displayScale: CGFloat
    let enabled: Bool
}

struct FilmCanvas: View {
    let store: FilmStore
    @Binding var drawMode: Int
    @Environment(\.displayScale) private var displayScale
    @State private var dragRect: CGRect?
    @State private var dragTarget: (id: UUID, crop: FilmRect, edge: FilmCropEdge?)?
    @State private var hoveredBorder: FilmCanvasBorder?

    private func target(at point: CGPoint, in size: CGSize) -> (id: UUID, crop: FilmRect, edge: FilmCropEdge?)? {
        let frames = store.project.frames
        // Give the selected frame's border priority when crops overlap.
        if let selected = frames.first(where: { $0.id == store.selected }),
           let edge = Self.edge(at: point, of: selected.crop, in: size) {
            return (selected.id, selected.crop, edge)
        }
        for frame in frames.reversed() {
            if let edge = Self.edge(at: point, of: frame.crop, in: size) {
                return (frame.id, frame.crop, edge)
            }
        }
        let normalized = CGPoint(x: point.x / size.width, y: point.y / size.height)
        guard let frame = frames.last(where: { $0.crop.cgRect.contains(normalized) }) else { return nil }
        return (frame.id, frame.crop, nil)
    }

    static func edge(at point: CGPoint, of crop: FilmRect, in size: CGSize) -> FilmCropEdge? {
        let rect = CGRect(x: crop.x * size.width, y: crop.y * size.height,
                          width: crop.width * size.width, height: crop.height * size.height)
        // A border against the canvas edge needs a deeper inner hit band: its outer half is clipped.
        let candidates: [(FilmCropEdge, CGFloat, CGFloat)] = [
            (.left, abs(point.x - rect.minX), rect.minX <= 0.5 ? 24 : 8),
            (.right, abs(point.x - rect.maxX), rect.maxX >= size.width - 0.5 ? 24 : 8),
            (.top, abs(point.y - rect.minY), rect.minY <= 0.5 ? 24 : 8),
            (.bottom, abs(point.y - rect.maxY), rect.maxY >= size.height - 0.5 ? 24 : 8)
        ]
        return candidates.filter { edge, distance, limit in
            guard distance <= limit else { return false }
            switch edge {
            case .left, .right: return point.y >= rect.minY - 8 && point.y <= rect.maxY + 8
            case .top, .bottom: return point.x >= rect.minX - 8 && point.x <= rect.maxX + 8
            }
        }.min(by: { $0.1 < $1.1 })?.0
    }

    private func borderFeedback(for frame: FilmFrame, in size: CGSize) -> some View {
        let unresolved = store.unresolvedEdges(for: frame)
        let rect = CGRect(x: frame.crop.x * size.width, y: frame.crop.y * size.height,
                          width: frame.crop.width * size.width, height: frame.crop.height * size.height)
        return ZStack {
            ForEach(FilmCropEdge.allCases, id: \.self) { edge in
                // Keep feedback locked to the grabbed edge throughout a drag.
                let active = dragTarget.flatMap { target -> FilmCanvasBorder? in
                    target.edge.map { FilmCanvasBorder(id: target.id, edge: $0) }
                }
                let highlighted = (active ?? hoveredBorder) == FilmCanvasBorder(id: frame.id, edge: edge)
                let uncertain = unresolved.contains(edge)
                let focused = uncertain && store.reviewTarget == FilmStore.ReviewTarget(frameID: frame.id, edge: edge)
                let vertical = edge == .left || edge == .right
                let position = Self.gripPosition(for: edge, in: rect, canvas: size)
                if uncertain, let candidate = frame.detection, candidate.edges[edge] == .inferred {
                    // Highlight only the excess beyond the transport slot. The
                    // overlay belongs to the editor and never enters the renderer.
                    Path { path in
                        let slot = candidate.slot.cgRect
                        let area: CGRect
                        switch edge {
                        case .left:
                            area = CGRect(x: rect.minX, y: rect.minY, width: slot.minX * size.width - rect.minX, height: rect.height)
                        case .right:
                            let x = slot.maxX * size.width
                            area = CGRect(x: x, y: rect.minY, width: rect.maxX - x, height: rect.height)
                        case .top:
                            area = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: slot.minY * size.height - rect.minY)
                        case .bottom:
                            let y = slot.maxY * size.height
                            area = CGRect(x: rect.minX, y: y, width: rect.width, height: rect.maxY - y)
                        }
                        if area.size.width > 0 && area.size.height > 0 { path.addRect(area.intersection(rect)) }
                    }.fill(Color.orange.opacity(focused ? 0.30 : 0.16))
                }
                // The inset grips remain visible and draggable when a full-size crop meets the canvas edge.
                if rect.width >= 40 && rect.height >= 40 {
                    Capsule().fill(highlighted ? .yellow : .white)
                        .overlay(Capsule().stroke(.black.opacity(0.8), lineWidth: 1))
                        .frame(width: vertical ? 6 : 30, height: vertical ? 30 : 6)
                        .position(position)
                }
                if highlighted || uncertain {
                    Path { path in
                        switch edge {
                        case .left, .right:
                            let x = min(size.width - 2, max(2, edge == .left ? rect.minX : rect.maxX))
                            path.move(to: CGPoint(x: x, y: rect.minY))
                            path.addLine(to: CGPoint(x: x, y: rect.maxY))
                        case .top, .bottom:
                            let y = min(size.height - 2, max(2, edge == .top ? rect.minY : rect.maxY))
                            path.move(to: CGPoint(x: rect.minX, y: y))
                            path.addLine(to: CGPoint(x: rect.maxX, y: y))
                        }
                    }.stroke(highlighted ? Color.yellow : Color.orange,
                             style: StrokeStyle(lineWidth: highlighted || focused ? 3 : 2,
                                                dash: highlighted || focused ? [] : [3, 3]))
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private static func gripPosition(for edge: FilmCropEdge, in rect: CGRect, canvas: CGSize) -> CGPoint {
        let x = edge == .left ? rect.minX : edge == .right ? rect.maxX : rect.midX
        let y = edge == .top ? rect.minY : edge == .bottom ? rect.maxY : rect.midY
        return CGPoint(x: min(canvas.width - 10, max(10, x)), y: min(canvas.height - 10, max(10, y)))
    }

    var body: some View {
        GeometryReader { viewport in
            let size = FilmZoom.fittedSize(source: store.canvasSize, viewport: viewport.size, zoom: store.zoom)
            let layout = FilmCanvasLayout(imageSize: size, viewport: viewport.size)
            let request = FilmCanvasDisplayRequest(
                identity: FilmCanvasIdentity(sourceGeneration: store.sourceGeneration, showStrip: store.showStrip,
                                             frameID: store.showStrip ? nil : store.selected),
                sourceSize: store.canvasSize, layout: layout, displayScale: displayScale, enabled: store.canZoom)
            FilmCanvasScrollView(store: store, layout: layout, content: canvas(in: size))
                .task(id: request) {
                    // Read the local display scale, including when this window moves between displays.
                    store.displayNeeds(max(size.width, size.height) * max(1, displayScale))
                }
        }
        .background(.black.opacity(0.4))
        .onChange(of: drawMode) { _, _ in
            hoveredBorder = nil
            NSCursor.arrow.set()
        }
    }

    @ViewBuilder private func canvas(in size: CGSize) -> some View {
        if let image = store.image {
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
                if store.showStrip {
                    ForEach(store.project.frames) { frame in
                        Rectangle().stroke(store.selected == frame.id ? .white : .gray, style: StrokeStyle(lineWidth: 1.5, dash: [6, 3]))
                            .frame(width: frame.crop.width * size.width, height: frame.crop.height * size.height)
                            .overlay(alignment: .topLeading) { Text(frame.name).font(.caption).padding(3).background(.black.opacity(0.7)) }
                            .offset(x: frame.crop.x * size.width, y: frame.crop.y * size.height)
                            .allowsHitTesting(false)
                    }
                    if drawMode == 0, let selected = store.frame {
                        borderFeedback(for: selected, in: size)
                    }
                }
                if let dragRect { Rectangle().stroke(.yellow, lineWidth: 2).frame(width: dragRect.width, height: dragRect.height).offset(x: dragRect.minX, y: dragRect.minY) }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard store.showStrip, store.canImportScan else { return }
                if drawMode == 0 {
                    if dragTarget == nil, let target = target(at: value.startLocation, in: size) {
                        store.select(target.id)
                        dragTarget = target
                        store.beginEdit()
                    }
                    if let target = dragTarget {
                        store.updateFrame { frame in
                            if let edge = target.edge {
                                let delta: CGFloat = switch edge {
                                case .left, .right: value.translation.width / size.width
                                case .top, .bottom: value.translation.height / size.height
                                }
                                frame.crop = target.crop.resizing(edge, by: delta)
                            } else {
                                frame.crop.x = min(1 - target.crop.width, max(0, target.crop.x + value.translation.width / size.width))
                                frame.crop.y = min(1 - target.crop.height, max(0, target.crop.y + value.translation.height / size.height))
                            }
                        }
                    }
                } else if drawMode == 1 {
                    let x = min(size.width, max(0, min(value.startLocation.x, value.location.x)))
                    let y = min(size.height, max(0, min(value.startLocation.y, value.location.y)))
                    dragRect = CGRect(x: x, y: y, width: min(size.width - x, abs(value.location.x - value.startLocation.x)), height: min(size.height - y, abs(value.location.y - value.startLocation.y)))
                }
            }.onEnded { value in
                defer {
                    dragRect = nil
                    dragTarget = nil
                    hoveredBorder = nil
                    NSCursor.arrow.set()
                    store.endEdit()
                }
                guard store.showStrip, store.canImportScan else { return }
                if drawMode == 2 {
                    store.sampleFilmBase(at: CGPoint(x: value.location.x / size.width, y: value.location.y / size.height))
                    drawMode = 0
                    return
                }
                guard let rectangle = dragRect, rectangle.width >= 3, rectangle.height >= 3 else { return }
                let crop = FilmRect(x: rectangle.minX / size.width, y: rectangle.minY / size.height, width: rectangle.width / size.width, height: rectangle.height / size.height)
                guard crop.valid else { return }
                if drawMode == 1 { store.drawFrame(crop) }
            })
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard drawMode == 0, store.showStrip, store.canImportScan else {
                    hoveredBorder = nil
                    NSCursor.arrow.set()
                    return
                }
                if let edge = dragTarget?.edge {
                    switch edge {
                    case .left, .right: NSCursor.resizeLeftRight.set()
                    case .top, .bottom: NSCursor.resizeUpDown.set()
                    }
                    return
                }
                switch phase {
                case .active(let point):
                    if let target = target(at: point, in: size), let edge = target.edge {
                        hoveredBorder = FilmCanvasBorder(id: target.id, edge: edge)
                        switch edge {
                        case .left, .right: NSCursor.resizeLeftRight.set()
                        case .top, .bottom: NSCursor.resizeUpDown.set()
                        }
                    } else {
                        hoveredBorder = nil
                        NSCursor.arrow.set()
                    }
                case .ended:
                    hoveredBorder = nil
                    NSCursor.arrow.set()
                }
            }
        }
    }
}

extension FocusedValues { @Entry var filmStore: FilmStore? }

struct FilmCommands: Commands {
    // The film workbench is now a tab of the main window; these commands act on
    // the focused scene's film store whenever that tab is showing.
    @FocusedValue(\.filmStore) private var store
    private var canSave: Bool {
        guard let store else { return false }
        if let workspace = store.workspace { return workspace.canSave && (!workspace.items.isEmpty || workspace.dirty) }
        return store.info != nil && store.canImportScan
    }
    var body: some Commands {
        CommandMenu(filmText("胶片", "Film")) {
            Button(filmText("导入扫描…", "Import scan…")) { store?.openScan() }.keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!(store?.workspace?.canAdd ?? store?.canImportScan ?? false))
            Button(store?.workspace == nil ? filmText("保存项目", "Save project") : filmText("保存批次", "Save batch")) {
                store?.saveProject()
            }.keyboardShortcut("s").disabled(!canSave)
            Button(filmText("撤销胶片调整", "Undo film edit")) { store?.undo() }.keyboardShortcut("z").disabled(store?.undoStack.isEmpty != false || store?.canImportScan != true)
            Button(filmText("重做胶片调整", "Redo film edit")) { store?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(store?.redoStack.isEmpty != false || store?.canImportScan != true)
            Divider()
            Button(filmText("放大", "Zoom in")) { store?.zoomIn() }.keyboardShortcut("+", modifiers: .command)
                .disabled(store?.canZoom != true || (store?.zoom ?? 8) >= FilmZoom.levels.last!)
            Button(filmText("缩小", "Zoom out")) { store?.zoomOut() }.keyboardShortcut("-", modifiers: .command)
                .disabled(store?.canZoom != true || (store?.zoom ?? 1) <= FilmZoom.levels.first!)
            Button(filmText("适合", "Fit")) { store?.fitCanvas() }.keyboardShortcut("0", modifiers: .command)
                .disabled(store?.canZoom != true)
        }
    }
}

/// Retain the native window delegate and forward unhandled responsibilities to SwiftUI.
struct FilmWindowGuard: NSViewRepresentable {
    let store: FilmBatchStore
    func makeCoordinator() -> Coordinator { Coordinator(store: store) }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let dirty = store.dirty
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            store.window = window
            if context.coordinator.original == nil && window.delegate !== context.coordinator { context.coordinator.original = window.delegate; window.delegate = context.coordinator }
            window.isDocumentEdited = dirty
        }
    }
    final class Coordinator: NSObject, NSWindowDelegate {
        let store: FilmBatchStore
        // NSWindow's delegate is weak; retain the delegate we replace so native
        // sheet lifecycle callbacks can still reach SwiftUI through this proxy.
        var original: NSWindowDelegate?
        private var confirmedClose = false
        init(store: FilmBatchStore) { self.store = store }
        override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || original?.responds(to: selector) == true }
        override func forwardingTarget(for selector: Selector!) -> Any? { original }
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            // Consume one approved close without asking again when the user chose Don't Save.
            if confirmedClose { confirmedClose = false; return true }
            guard !store.blocksDocuments else { return false }
            guard !store.busy else { NSSound.beep(); return false }
            guard store.dirty else { return true }
            store.requestDiscard { accepted in
                if accepted { self.confirmedClose = true; sender.close() }
            }
            return false
        }
        func windowWillClose(_ notification: Notification) {
            store.closeSources()
            // Restore SwiftUI's delegate and release our ownership when this
            // window closes, so the retained delegate cannot keep it alive.
            let delegate = original
            if let window = notification.object as? NSWindow, window.delegate === self {
                window.delegate = delegate
            }
            original = nil
            store.window = nil
            delegate?.windowWillClose?(notification)
        }
    }
}
#endif

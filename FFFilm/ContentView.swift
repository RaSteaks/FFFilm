import SwiftUI

#if os(iOS)
import UIKit
#endif

/// SwiftUI may rebuild the root value for a locale or scene change. Keep the
/// stores window-local and construct each only when its route actually needs it.
@MainActor private final class WindowWorkspaces {
    lazy var calculator = CalculatorStore()
    #if os(iOS)
    lazy var negative: NegativeStore = {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["NEGATIVE_UI_CAMERA"] == "1" {
            return NegativeStore(camera: NegativeCameraFixture())
        }
        #endif
        return NegativeStore(defaults: .standard)
    }()
    #else
    lazy var film = FilmBatchStore()
    #endif
}

#if os(iOS)
/// TabView builds the tab descriptors up front. Resolve the store inside
/// the mounted tab so launching Calculate does not construct a second camera.
private struct NegativeTab: View {
    let workspaces: WindowWorkspaces
    var body: some View { NegativePreviewView(store: workspaces.negative) }
}
#endif

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    // Both calculator tabs share their model, while each page retains its own editor state.
    @State private var workspaces = WindowWorkspaces()
    private var store: CalculatorStore { workspaces.calculator }
    @State private var showsCameras = false
    @State private var linkedSettings: CaptureSettings?
    @State private var presentsConfiguration = false
    #if os(iOS)
    @State private var selectedTab: MobileTab = .rate
    @EnvironmentObject private var cameraScene: CameraLaunchScene
    private var camera: CameraLaunchRouter { cameraScene.router }
    @State private var configurationFromCamera = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #else
    private var filmStore: FilmBatchStore { workspaces.film }
    // Lags activeView by one update, which is what lets body read the direction of travel.
    @State private var previousPage: CalculatorView = .rate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            mobileWorkspace
            #else
            tools
            #endif
        }
        // Present outside the compact tab shell so iPad sheets retain their
        // native regular-width list/detail presentation and window adaptation.
        .onOpenURL { url in
            #if os(iOS)
            if #unavailable(iOS 26) { CameraIntentHandoff.shared.cancelPending() }
            if camera.handleCameraURL(url) { return }
            // An explicit incoming document or hand-off takes precedence over
            // the default homepage, without overwriting the user's preference.
            let wasCameraHome = camera.startPage == .camera && !camera.awaitingLaunchURL
            camera.show(.tools)
            #endif
            if url.scheme?.lowercased() == "fffilm" {
                linkedSettings = store.configuration(from: url)
                #if os(iOS)
                // Wait for the cover to actually dismiss. UIKit cannot present
                // an alert from the workspace while it still has a presented camera.
                if camera.showsFilmCamera {
                    configurationFromCamera = true
                    camera.showsFilmCamera = false
                    return
                }
                configurationFromCamera = wasCameraHome
                #endif
                presentsConfiguration = true
            } else {
                #if os(iOS)
                configurationFromCamera = false
                presentsConfiguration = false
                linkedSettings = nil
                camera.showsFilmCamera = false
                showsCameras = false; selectedTab = .negative
                workspaces.negative.openExternalFile(url)
                #endif
            }
        }
        .alert("handoff.configuration", isPresented: $presentsConfiguration) {
            if let linkedSettings {
                Button("action.apply") {
                    store.applyConfiguration(linkedSettings)
                    #if os(iOS)
                    configurationFromCamera = false
                    selectedTab = .rate
                    #endif
                    store.setActiveView(.rate)
                }.accessibilityIdentifier("handoff-apply")
            }
            Button("shutter.library.cancel", role: .cancel) {
                #if os(iOS)
                if configurationFromCamera {
                    configurationFromCamera = false
                    camera.showsFilmCamera = true
                }
                #endif
            }
        } message: {
            if let value = linkedSettings {
                let result = CalculatorEngine(catalog: store.catalog).calculate(settings: value)
                Text("\(result.camera.name) · \(result.resolution.label) · \(result.codec.name) · \(DisplayFormat.fps(result.captureFps)) fps · \(result.media.label) · \(DisplayFormat.plannedDuration(value.shootHours))")
            } else { Text("handoff.invalid") }
        }
        #if os(iOS)
        .cameraLaunchBarrier(while: presentsConfiguration) {
            configurationFromCamera = false
            presentsConfiguration = false
            linkedSettings = nil
        }
        .cameraIntentReceiver(camera, phase: scenePhase)
        .handlesExternalEvents(preferring: camera.showingCamera ? [CameraLaunchURL.camera.absoluteString] : [],
                               allowing: [CameraLaunchURL.camera.absoluteString])
        .environment(camera)
        #endif
        .tint(Palette.text)
        .workbenchSwitches()
        .preferredColorScheme(.dark)
    }

    private var tools: some View {
        Group {
            #if os(iOS)
            mobileTabs
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !camera.showsFilmCamera { DeliveryNotice(delivery: .shared) }
                }
                .sensoryFeedback(.selection, trigger: selectedTab)
                .onChange(of: selectedTab) { _, tab in
                    switch tab {
                    case .rate: store.setActiveView(.rate)
                    case .shutter: store.setActiveView(.shutter)
                    case .negative, .settings, .shoot: store.clearTransientState()
                    }
                }
            #else
            VStack(spacing: 0) {
                // A ZStack keeps both pages in one slot while they overlap; the identity gives
                // each workbench its own transition instead of an in-place content swap.
                ZStack {
                    workbenchPage
                        .transition(pageTransition)
                        .id(store.activeView)
                }
                .animation(reduceMotion ? WorkbenchMotion.fade : WorkbenchMotion.travel, value: store.activeView)
                // HSplitView's AppKit children do not consistently consume an inherited
                // safe-area inset. Reserve real layout space so bottom controls stay reachable.
                AppCopyrightFooter()
                    .padding(.horizontal, Layout.pageGutter)
                    .padding(.vertical, 8)
                    .background(Palette.background)
            }
            .frame(minWidth: store.activeView == .film ? FilmWorkbenchView.minimumWindowWidth : 760, minHeight: 560)
            .toolbar { MacWorkbenchToolbar(store: store) }
            .focusedSceneValue(\.calculatorStore, store)
            // Protect unsaved film documents even when another workbench is selected.
            .background(FilmWindowGuard(store: filmStore))
            .sensoryFeedback(.selection, trigger: store.activeView)
            // The desktop toolbar binds activeView directly, so clear page feedback here.
            .onChange(of: store.activeView) { _, view in
                previousPage = view
                store.clearTransientState()
            }
            #endif
        }
        // A window may stay open through midnight or sleep through the date change.
        // Refreshing preserves a manually extended shoot and a locally viewed archive.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in store.summary.refreshIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.summary.refreshIfNeeded() }
        }
        .sheet(isPresented: $showsCameras) { CameraLibraryView(store: store) }
        #if os(iOS)
        .cameraLaunchBarrier(while: showsCameras) { showsCameras = false }
        #endif
        .onChange(of: store.catalogSelection) { _, _ in showsCameras = false }
        // Every add-to-summary control (meter, panel, header, macOS toolbar) shares one confirmation.
        .sensoryFeedback(.success, trigger: store.summaryAdditions)
        .onChange(of: store.summaryAdditions) { _, _ in
            AccessibilityNotification.Announcement(AppText.summaryAdded(count: store.summary.entries.count)).post()
        }
        .sensoryFeedback(.selection, trigger: store.settings) { old, new in
            #if os(iOS)
            // Dials and the duration wheel play their own detent feedback, and duration presets
            // play theirs; changes confined to those fields must not add a second tick.
            return old.ignoringDialFields != new.ignoringDialFields
            #else
            true
            #endif
        }
    }

    #if os(macOS)
    @ViewBuilder private var workbenchPage: some View {
        if store.activeView == .film {
            FilmBatchView(workspace: filmStore)
        } else {
            CalculatorWorkbench(store: store, view: store.activeView, showsCameras: $showsCameras)
        }
    }

    /// The incoming page travels with the toolbar thumb. The outgoing page fades in place and
    /// faster, because its transition is captured before the direction is known and a slow
    /// fade would double-expose both forms.
    private var pageTransition: AnyTransition {
        let pages = CalculatorView.allCases
        let forward = (pages.firstIndex(of: store.activeView) ?? 0) >= (pages.firstIndex(of: previousPage) ?? 0)
        let travel = reduceMotion ? 0 : forward ? WorkbenchMotion.pageTravel : -WorkbenchMotion.pageTravel
        return .asymmetric(insertion: .offset(x: travel).combined(with: .opacity),
                           removal: .opacity.animation(WorkbenchMotion.pageExit))
    }
    #endif

    #if os(iOS)
    private enum MobileTab: Hashable {
        case rate, shutter, shoot, negative, settings
    }

    private var mobileWorkspace: some View {
        @Bindable var route = camera
        return Group {
            if camera.awaitingLaunchURL && camera.startPage != .camera {
                // Do not construct the tools or briefly show the home picker under a cold deep link.
                Color.black.ignoresSafeArea()
            } else {
                switch camera.startPage {
                case nil:
                    CameraHomeChoice { home in
                        CameraPreferences.shared.home = home
                        camera.show(home)
                    }
                case .camera:
                    // A default camera home can draw immediately, but an incoming file or
                    // configuration still gets first refusal before the sensor is requested.
                    FilmCameraView(onReturn: { camera.show(.tools) },
                                   confirmLaunch: camera.awaitingLaunchURL ? { camera.confirmCameraHome() } : nil)
                case .tools:
                    tools
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active, camera.awaitingLaunchURL, camera.startPage != .camera else { return }
            await Task.yield()
            guard !Task.isCancelled, camera.awaitingLaunchURL else { return }
            camera.finishLaunch()
        }
        .onChange(of: !camera.awaitingLaunchURL && camera.startPage != .camera && scenePhase == .active,
                  initial: true) { _, active in
            // Camera home waits for a picture. Other routes, including
            // incoming links, refresh after the window becomes active.
            if active { _ = FFFilmShortcuts.launchRefresh }
        }
        .fullScreenCover(isPresented: $route.showsFilmCamera, onDismiss: {
            if configurationFromCamera && camera.request == nil { presentsConfiguration = true }
        }) {
            FilmCameraView()
                .preferredColorScheme(.dark)
        }
    }

    private var mobileTabs: some View {
        // "Shoot" presents a cover and preserves the current tool. Coming
        // from camera home creates these tabs for the first time on Calculate.
        TabView(selection: Binding(get: { selectedTab }, set: { target in
            if target == .shoot { camera.showsFilmCamera = true }
            else { selectedTab = target }
        })) {
            Tab("nav.calculate", systemImage: "plus.forwardslash.minus", value: MobileTab.rate) {
                CalculatorWorkbench(store: store, view: .rate, showsCameras: $showsCameras)
                    .environment(\.horizontalSizeClass, horizontalSizeClass)
            }
            .accessibilityIdentifier("tab-rate")

            Tab("nav.shutter", systemImage: "camera.aperture", value: MobileTab.shutter) {
                CalculatorWorkbench(store: store, view: .shutter, showsCameras: $showsCameras)
                    .environment(\.horizontalSizeClass, horizontalSizeClass)
            }
            .accessibilityIdentifier("tab-shutter")

            Tab("camera.shoot", systemImage: "camera.fill", value: MobileTab.shoot) {
                Color.clear
            }
            .accessibilityIdentifier("tab-shoot")

            // Negative preview is a separate iOS workspace; calculator state stays untouched.
            Tab("negative.title", systemImage: "camera.filters", value: MobileTab.negative) {
                NegativeTab(workspaces: workspaces)
                    .environment(\.horizontalSizeClass, horizontalSizeClass)
            }
            .accessibilityIdentifier("tab-negative")

            Tab("nav.settings", systemImage: "gearshape", value: MobileTab.settings) {
                // Settings has its own navigation bar and is a persistent tab, not a sheet.
                NavigationStack {
                    SettingsView()
                        .navigationBarTitleDisplayMode(.large)
                }
                .environment(\.horizontalSizeClass, horizontalSizeClass)
            }
            .accessibilityIdentifier("tab-settings")
        }
        .tabViewStyle(.tabBarOnly)
        // Keep navigation at the bottom on iPad too. Restore the real size class
        // inside each tab so wide forms and camera-library split navigation survive.
        .environment(\.horizontalSizeClass, .compact)
    }
    #endif
}

/// Fixed page identity preserves scroll position and drafts when switching iOS tabs.
private struct CalculatorWorkbench: View {
    let store: CalculatorStore
    let view: CalculatorView
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var showsCameras: Bool
    // Owned here rather than by the meter or panel, which swap when a phone rotates.
    @State private var showsSummary = false
    @State private var shutterReadoutAboveViewport = false

    var body: some View {
        GeometryReader { geometry in
            #if os(iOS)
            let isPad = UIDevice.current.userInterfaceIdiom == .pad
            let maximumWidth: CGFloat = isPad ? Layout.maximumContentWidth : Layout.phoneMaximumContentWidth
            #else
            let maximumWidth = Layout.maximumContentWidth
            #endif
            let contentWidth = min(max(0, geometry.size.width - Layout.pageGutter * 2), maximumWidth)
            #if os(iOS)
            let isWide = contentWidth >= Layout.wideContentThreshold && !dynamicTypeSize.isAccessibilitySize
            // A single column of shutter fields takes less width than the
            // recording format grid. Keep light controls beside the growing
            // result on portrait iPads, even with technical details expanded.
            let shutterWide = isPad && contentWidth >= 760 && !dynamicTypeSize.isAccessibilitySize
            #else
            // The minimum Mac window still fits both panels with compact
            // format rows. Keep the estimate visible beside the duration.
            let isWide = true
            let shutterWide = false
            #endif
            #if os(iOS)
            // At accessibility sizes a pinned action row can push the answer
            // offscreen and leave too little space to scroll the controls.
            let usesMeter = !isPad && geometry.size.width < 600 && !dynamicTypeSize.isAccessibilitySize
            #else
            let usesMeter = false
            #endif

            ZStack(alignment: .top) {
                Palette.background.ignoresSafeArea()

                calculatorWorkbench(contentWidth: contentWidth,
                                    maximumWidth: maximumWidth,
                                    isWide: isWide,
                                    shutterWide: shutterWide,
                                    usesMeter: usesMeter)
                    #if os(iOS)
                    // Only the backdrop should extend under the status bar.
                    // These scrolling forms have no navigation bar to mask it.
                    .clipped()
                    #endif
            }
        }
        .sheet(isPresented: $showsSummary, onDismiss: {
            store.summary.refreshIfNeeded(returnToOpenDay: true)
        }) {
            SummarySheet(store: store)
        }
        #if os(iOS)
        .cameraLaunchBarrier(while: showsSummary) { showsSummary = false }
        #endif
    }

    /// The scrolling RATE/SHUTTER workbench; kept separate from the full-bleed film editor.
    private func calculatorWorkbench(contentWidth: CGFloat, maximumWidth: CGFloat, isWide: Bool,
                                     shutterWide: Bool, usesMeter: Bool) -> some View {
        ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: Layout.sectionSpacing) {
                        #if os(iOS)
                        // macOS keeps navigation and calculator actions in the window toolbar.
                        HeaderView(store: store, view: view, availableWidth: contentWidth)
                        #endif
                        FeedbackBanner(store: store)

                        if view == .rate {
                            RateView(store: store,
                                     showsCameras: $showsCameras,
                                     showsSummary: $showsSummary,
                                     contentWidth: contentWidth,
                                     isWide: isWide,
                                     usesMeter: usesMeter)
                        } else {
                            ShutterView(store: store, isWide: shutterWide, scrollProxy: proxy,
                                        readoutAboveViewport: $shutterReadoutAboveViewport)
                        }

                        // Shutter results carry their own model limits; recording provenance
                        // and storage caveats should not appear on the shutter calculator.
                        if view == .rate {
                            Text("footer.estimate")
                                .font(.system(.caption, design: .monospaced, weight: .medium))
                                .tracking(0.8)
                                .foregroundStyle(Palette.mutedDeep)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 4)
                                .accessibilityLabel(Text("footer.estimateAccessibility"))
                        }
                        #if os(iOS)
                        // Keep attribution in the page scroller above the native tab bar.
                        AppCopyrightFooter()
                            .padding(.top, 4)
                        #endif
                    }
                    .frame(maxWidth: maximumWidth)
                    .padding(.horizontal, Layout.pageGutter)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity)
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if usesMeter && view == .rate {
                        if store.calculation.hasEstimate {
                            RateMeter(store: store, showsSummary: $showsSummary)
                                .frame(maxWidth: maximumWidth)
                                .padding(.horizontal, Layout.pageGutter)
                                .padding(.top, 6)
                                .padding(.bottom, 8)
                        } else {
                            UnavailableRecordingResult(showsSummary: $showsSummary)
                        }
                    } else if usesMeter && view == .shutter && shutterReadoutAboveViewport {
                        Button { proxy.scrollTo(CalculatorView.shutter, anchor: .top) } label: {
                            ShutterQuickResult(store: store)
                        }
                        .buttonStyle(WorkbenchPressStyle())
                        .accessibilityIdentifier("shutter-live-result")
                        .accessibilityHint(Text("shutter.live.return"))
                        .padding(.horizontal, Layout.pageGutter)
                        .padding(.vertical, 6)
                    }
                }
                #endif
        }
    }
}

#if os(iOS)
private struct HeaderView: View {
    let store: CalculatorStore
    let view: CalculatorView
    let availableWidth: CGFloat
    @AppStorage(StorageUnit.preferenceKey) private var unit: StorageUnit = .decimal
    @State private var showsAlbum = false
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var usesCompactLayout: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact || availableWidth < 640 || dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    var body: some View {
        // Page actions stay near the result; top-level navigation lives in TabView.
        HStack(spacing: 8) {
            title
            Spacer(minLength: 4)
            actions
        }
        .padding(usesCompactLayout ? 12 : 14)
        .workbenchSurface(cornerRadius: 16)
        .sheet(isPresented: $showsAlbum) {
            NavigationStack {
                CameraAlbumView(delivery: .shared)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("negative.done") { showsAlbum = false }
                                .accessibilityIdentifier("camera-sheet-done")
                        }
                    }
            }
        }
        .cameraLaunchBarrier(while: showsAlbum) { showsAlbum = false }
        .onDisappear {
            copyResetTask?.cancel()
            copied = false
        }
    }

    private var title: some View {
        Text("app.title")
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .tracking(1.7)
            .lineLimit(1)
            .accessibilityIdentifier("app-title")
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 7) {
            // Review previous shoots from Tools without opening a capture
            // session or prompting for camera access.
            Button { showsAlbum = true } label: {
                actionLabel("camera.album", systemImage: "photo.stack")
            }
            .accessibilityIdentifier("tools-album")
            if view == .rate {
                // Compact layouts add from the result itself (meter or panel), next to the answer.
                if !usesCompactLayout {
                    Button {
                        store.addCurrentToSummary()
                    } label: {
                        HStack(spacing: 4) {
                            Label(store.addLabel, systemImage: "plus")
                            if !store.summary.entries.isEmpty {
                                Text(verbatim: AppText.summaryCount(store.summary.entries.count))
                                    .monospacedDigit()
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(Text(store.addLabel))
                    .accessibilityValue(Text(AppText.summaryCount(store.summary.entries.count)))
                    .disabled(!store.canShareRecording)
                    .accessibilityIdentifier("summary-add-header")
                    .accessibilityHint(Text("summary.addHint"))
                }

                Button(action: copyCurrent) {
                    actionLabel(copied ? "nav.copied" : "nav.copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(!store.canShareRecording)
                .accessibilityIdentifier("copy-action")
                .accessibilityHint(Text("copy.summaryHint"))
                .sensoryFeedback(.success, trigger: copied) { _, newValue in newValue }

                moreMenu
            } else if view == .shutter {
                Button(action: copyCurrent) {
                    actionLabel(copied ? "nav.copied" : "nav.copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(store.shutterCalculation.exposure == nil)
                .accessibilityIdentifier("copy-action")
                .accessibilityHint(Text("copy.shutterHint"))

                moreMenu
            }
        }
        .font(.system(size: 10, weight: .semibold, design: .monospaced))
    }

    private var moreMenu: some View {
        Menu {
            if view == .rate {
                Button("nav.copyLink", systemImage: "link") {
                    PlatformClipboard.copy(store.configurationText)
                }.disabled(!store.canShareRecording)
            }
            Button("nav.reset", systemImage: "arrow.counterclockwise") {
                store.resetActiveView()
            }
            .accessibilityIdentifier("reset-action")
        } label: {
            // IconOnly and TitleAndIcon are distinct label-style types, so the
            // compact decision branches instead of going through one ternary.
            if usesCompactLayout {
                Label("nav.more", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            } else {
                Label("nav.more", systemImage: "ellipsis.circle")
                    .labelStyle(.titleAndIcon)
                    .frame(minHeight: 44)
            }
        }
        .accessibilityIdentifier("more-action")
        .help(Text("nav.more"))
    }

    private func copyCurrent() {
        // Header copying is the same committed calculation as the result-panel action.
        if view == .shutter { store.rememberShutterResult() }
        let summary = view == .rate
            ? store.readableRecordingSummary(storageUnit: unit)
            : store.readableShutterSummary()
        PlatformClipboard.copy(summary)
        copied = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    @ViewBuilder
    private func actionLabel(_ key: LocalizedStringKey, systemImage: String) -> some View {
        if usesCompactLayout {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(Palette.controlSurface, in: Circle())
                .overlay { Circle().stroke(Palette.line) }
                .accessibilityLabel(Text(key))
        } else {
            Label(key, systemImage: systemImage)
                .labelStyle(.titleAndIcon)
                .frame(minHeight: Layout.controlHeight)
                .padding(.horizontal, 10)
                .background(Palette.controlSurface, in: Capsule())
                .overlay { Capsule().stroke(Palette.line) }
        }
    }
}
#endif

private struct FeedbackBanner: View {
    let store: CalculatorStore

    var body: some View {
        if let message = store.feedbackMessage {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label {
                    Text(message)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: store.resetUndoAvailable ? "arrow.triangle.2.circlepath" : "info.circle")
                }
                .font(.callout)
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, alignment: .leading)

                if store.resetUndoAvailable {
                    Button("nav.undo") { store.undoReset() }
                        .buttonStyle(.bordered)
                        .frame(minHeight: Layout.controlHeight)
                        .accessibilityIdentifier("reset-undo")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.line) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("feedback-banner")
        }
    }
}

private struct RateView: View {
    let store: CalculatorStore
    @Binding var showsCameras: Bool
    @Binding var showsSummary: Bool
    let contentWidth: CGFloat
    let isWide: Bool
    /// Portrait phones show the answer in the pinned meter instead of an in-page panel.
    let usesMeter: Bool

    var body: some View {
        VStack(spacing: Layout.sectionSpacing) {
            // Select the question first; changing it preserves both planning inputs.
            VStack(alignment: .leading, spacing: 6) {
                Picker("recording.task", selection: Binding(get: { store.recordingTask }, set: { store.recordingTask = $0 })) {
                    ForEach(RecordingTask.allCases) { task in
                        Text(task.label).tag(task)
                    }
                }
                .pickerStyle(.segmented)
                .frame(minHeight: Layout.controlHeight)
                .accessibilityIdentifier("recording-task-picker")
                // Field labels explain the task visually; keep extra guidance available to VoiceOver.
                .accessibilityHint(Text(store.recordingTask.hint))
            }
            if !usesMeter || !store.calculation.hasEstimate, let requested = store.requestedCaptureFps {
                CadenceConfirmation(store: store, requested: requested)
            }
            QuickStartView(store: store, showsCameras: $showsCameras)
            // Controls keep one layout identity whether or not the meter is used, so rotating
            // a phone never resets the duration wheel or other editor state.
            AdaptiveWorkbenchLayout(wide: isWide, resultFirstWhenStacked: !usesMeter, leadingFraction: 0.55) {
                CaptureControls(store: store, availableWidth: isWide ? (contentWidth - Layout.workbenchColumnSpacing) * 0.55 : contentWidth)
                if usesMeter {
                    Color.clear.frame(height: 0)
                } else if store.calculation.hasEstimate {
                    RateResults(store: store, showsSummary: $showsSummary,
                                narrowColumn: isWide && contentWidth < Layout.wideContentThreshold)
                        .accessibilitySortPriority(isWide ? 0 : 1)
                } else {
                    UnavailableRecordingResult(showsSummary: $showsSummary)
                }
            }
        }
    }
}

private struct CadenceConfirmation: View {
    let store: CalculatorStore
    let requested: Double

    var body: some View {
        Button { store.confirmCadence() } label: {
            VStack(spacing: 2) {
                Text("rate.confirmFPS").font(.caption2)
                Text(verbatim: "\(DisplayFormat.fps(requested)) → \(DisplayFormat.fps(store.calculation.captureFps)) fps")
                    .font(.system(.footnote, design: .monospaced, weight: .semibold))
            }
            .frame(minHeight: Layout.controlHeight)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("capture-confirm-fps")
    }
}

private struct UnavailableRecordingResult: View {
    @Binding var showsSummary: Bool

    var body: some View {
        VStack(spacing: 8) {
            Label("rate.unknown", systemImage: "questionmark.circle")
            Button("summary.view") { showsSummary = true }
        }.padding()
    }
}

/// Keep partial input local so dismissing the sheet cannot change an estimate,
/// overwrite a remembered rate or confirm a temporary card-speed fallback.
private struct SensorFPSInput: View {
    let store: CalculatorStore
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let rates = store.sensorRates
        let value = store.sensorFps(from: draft)
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("field.sensorFps", text: $draft,
                                  prompt: Text(verbatim: DisplayFormat.fps(store.settings.sensorFps)))
                            .monospacedDigit()
                            .numericKeyboard()
                            .focused($focused)
                            .accessibilityIdentifier("capture-sensor-fps-input")
                        Text(verbatim: "fps").foregroundStyle(.secondary)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let range = rates.range {
                            Text(verbatim: "\(DisplayFormat.fps(range.lowerBound)) – \(DisplayFormat.fps(range.upperBound)) fps")
                            Text("field.sensorFps.precision")
                        } else {
                            Text("field.sensorFps.fixed")
                            Text(verbatim: rates.presets.map { DisplayFormat.fps($0) }.joined(separator: " · "))
                        }
                        if !draft.isEmpty && value == nil {
                            Label("field.sensorFps.invalid", systemImage: "exclamationmark.circle")
                                .accessibilityIdentifier("capture-sensor-fps-error")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("field.sensorFps.enter")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("shutter.library.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("action.apply") {
                        guard let value else { return }
                        store.selectSensorFps(value)
                        dismiss()
                    }
                    .disabled(value == nil)
                    .accessibilityIdentifier("capture-sensor-fps-apply")
                }
            }
        }
        .frame(minWidth: 300, minHeight: 220)
        .onAppear { focused = true }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
}

private struct CaptureControls: View {
    let store: CalculatorStore
    let availableWidth: CGFloat
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var editingSensorFPS = false
    #if os(iOS)
    @State private var durationInitialized = false
    @State private var wheel = DurationComponents(hours: CaptureSettings.default.shootHours)
    @State private var quickDurationTaps = 0
    @State private var menuPicks = 0
    // Three rows: the selection and one neighbour on each side.
    @ScaledMetric(relativeTo: .title2) private var wheelHeight: CGFloat = 116
    #else
    @FocusState private var durationFocused: Bool
    private var durationDraft: Binding<String> {
        Binding(get: {
            store.durationDraft ?? store.settings.shootHours.formatted(.number.grouping(.never).precision(.fractionLength(0...12)))
        }, set: store.editDuration)
    }
    #endif

    private var usesCompactLayout: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact || availableWidth < 410 || dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            // Establish the recording format before entering the task-specific storage plan.
            ParameterGroup(title: "group.format") {
                formatFields
                Text(store.calculation.rateBasis).font(.callout).foregroundStyle(.secondary)
            }
            ParameterGroup(title: "group.storagePlan") {
                storageFields
                if store.currentCamera.id == "alexa35" { Text(verbatim: "CODEX Compact Drive").font(.caption) }
                if store.currentCamera.id == "venice2" { Text(verbatim: "Sony AXS-1TS66").font(.caption) }
                TextField("summary.rig", text: Bindable(store).recordingRig).textFieldStyle(.roundedBorder)
                if store.recordingTask == .capacity, store.calculation.hasEstimate {
                    RecordingPlanDetails(store: store)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture-controls")
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: menuPicks)
        .onAppear {
            guard !durationInitialized else { return }
            wheel = DurationComponents(hours: store.settings.shootHours)
            durationInitialized = true
        }
        .onChange(of: store.settings.shootHours) { _, value in
            let stored = DurationComponents(hours: value)
            if stored.totalSeconds != wheel.totalSeconds { wheel = stored }
        }
        #else
        // Leaving a tab dismisses editing without discarding an unfinished duration.
        .onDisappear { durationFocused = false }
        .onChange(of: store.recordingTask) { _, _ in
            // Commit valid edits before hiding the field; invalid drafts remain available on return.
            store.commitDurationDraft()
            durationFocused = false
        }
        #endif
    }

    @ViewBuilder
    private var formatFields: some View {
        #if os(macOS)
        if availableWidth < 480 {
            // Keep long raster names out of a half-width native menu.
            HStack { cameraField; modeField }
            resolutionField
            HStack { codecField; cadenceField }
        } else {
            formatGrid
        }
        #else
        if usesCompactLayout {
            VStack(spacing: 4) {
                cameraField
                modeField
                resolutionField
                codecField
                cadenceField
            }
        } else {
            formatGrid
        }
        #endif
    }

    private var formatGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
            cameraField
            modeField
            resolutionField
            codecField
            cadenceField
        }
    }

    @ViewBuilder
    private var storageFields: some View {
        if store.recordingTask == .capacity {
            durationField
            FieldCard("field.media") { mediaPicker }
        } else {
            #if os(iOS)
            let labels = Dictionary(uniqueKeysWithValues: store.availableMedia.map { ($0.id, $0.label) })
            dialField("field.media", values: store.availableMedia.map(\.id), selection: store.settings.mediaId,
                      spacing: 64, identifier: "capture-media-dial", label: { labels[$0] ?? $0 },
                      select: { store.selectMedia($0) }) { mediaPicker }
            #else
            FieldCard("field.media") { mediaPicker }
            #endif
        }
    }

    private var cameraField: some View {
        FieldCard(store.currentCamera.isStandaloneProRes ? "field.source" : "field.camera") {
            Picker("field.camera", selection: Binding(get: { store.settings.cameraId }, set: store.selectCamera)) {
                ForEach(CameraManufacturer.allCases, id: \.self) { manufacturer in
                    if let items = store.camerasByManufacturer[manufacturer] {
                        Section(manufacturer.rawValue) {
                            ForEach(items) { camera in
                                Text(verbatim: camera.name).tag(camera.id)
                            }
                        }
                    }
                }
            }
            .fieldPicker(compact: usesCompactLayout)
            .accessibilityIdentifier("capture-camera")
        }
    }

    private var modeField: some View {
        FieldCard(store.currentCamera.isStandaloneProRes ? "field.frame" : "field.mode") {
            Picker("field.mode", selection: Binding(get: { store.settings.modeId }, set: store.selectMode)) {
                ForEach(store.currentCamera.modes) { mode in
                    Text(verbatim: mode.label).tag(mode.id)
                }
            }
            .fieldPicker(compact: usesCompactLayout)
            .accessibilityIdentifier("capture-mode")
        }
    }

    private var resolutionField: some View {
        FieldCard(store.currentCamera.isStandaloneProRes ? "field.size" : "field.resolution") {
            Picker("field.resolution", selection: Binding(get: { store.settings.resolutionId }, set: store.selectResolution)) {
                ForEach(store.currentMode.resolutions) { resolution in
                    Text(verbatim: resolution.label).tag(resolution.id)
                }
            }
            .fieldPicker(compact: usesCompactLayout)
            .accessibilityIdentifier("capture-resolution")
        }
    }

    private var codecField: some View {
        FieldCard("field.codec") {
            if store.availableCodecs.isEmpty {
                Text("rate.unknown").font(.callout)
            } else {
                Picker("field.codec", selection: Binding(get: { store.settings.codecId }, set: store.selectCodec)) {
                    ForEach(store.availableCodecs) { codec in
                        Text(verbatim: codec.name).tag(codec.id)
                    }
                }
                .fieldPicker(compact: usesCompactLayout)
                .accessibilityIdentifier("capture-codec")
            }
        }
    }

    private var cadenceField: some View {
        Group {
            if store.currentCamera.isStandaloneProRes {
                #if os(iOS)
                dialField("field.projectFps", values: store.catalog.projectFrameRates, selection: store.settings.projectFps,
                          identifier: "capture-project-fps-dial", label: { DisplayFormat.fps($0) },
                          isNotch: { FrameRateNotch.contains($0) }, select: { store.selectProjectFps($0, persisting: false) },
                          settle: store.persistFormatSettings) { projectFpsPicker }
                #else
                FieldCard("field.projectFps") { projectFpsPicker }
                #endif
            } else {
                #if os(iOS)
                let current = store.settings.sensorCadence
                let stops = sensorStops
                dialField("field.sensorFps", values: stops, selection: current,
                          parking: stops.min { abs($0.fps - current.fps) < abs($1.fps - current.fps) },
                          identifier: "capture-sensor-fps-dial", label: { DisplayFormat.fps($0.fps) },
                          isNotch: { FrameRateNotch.contains($0.fps) }, select: { store.selectSensorFps($0.fps, persisting: false) },
                          settle: store.persistFormatSettings) { sensorFpsPicker }
                #else
                FieldCard("field.sensorFps") { sensorFpsPicker }
                #endif
            }
            if store.currentCamera.supportsSensorOverdrive == true {
                FieldCard("field.overdrive") {
                    Toggle("field.overdrive", isOn: Binding(get: { store.settings.sensorOverdrive }, set: store.setSensorOverdrive))
                        .accessibilityIdentifier("capture-overdrive")
                }
            }
        }
    }

    private var projectFpsPicker: some View {
        Picker("field.projectFps", selection: Binding(get: { store.settings.projectFps }, set: { pickFromMenu(); store.selectProjectFps($0) })) {
            ForEach(store.catalog.projectFrameRates, id: \.self) { fps in
                Text(DisplayFormat.fps(fps)).tag(fps)
            }
        }
        .fieldPicker(compact: usesCompactLayout)
        .accessibilityIdentifier("capture-project-fps")
    }

    private var sensorStops: [SensorCadence] {
        store.availableSensorFrameRates.map { SensorCadence(fps: $0) }
    }

    private var sensorFpsPicker: some View {
        let current = store.settings.sensorCadence
        let stops = sensorStops
        return HStack(spacing: 4) {
            Picker("field.sensorFps", selection: Binding(get: { store.settings.sensorCadence }, set: {
                pickFromMenu()
                store.selectSensorFps($0)
            })) {
                // Keep the literal tag distinct so selecting the nominal
                // preset with the very same digits switches back to NTSC.
                if !stops.contains(current) {
                    Text(DisplayFormat.fps(current.fps)).tag(current)
                }
                ForEach(stops, id: \.self) { stop in
                    if !current.typed || stop.fps != current.fps {
                        Text(DisplayFormat.fps(stop.fps)).tag(stop)
                    } else if stop.shutterFps != current.fps {
                        Text(verbatim: DisplayFormat.shutterFrameRate(stop.shutterFps)).tag(stop)
                    }
                }
            }
            .fieldPicker(compact: usesCompactLayout)
            .accessibilityIdentifier("capture-sensor-fps")
            Button { editingSensorFPS = true } label: {
                Image(systemName: "keyboard")
                    .frame(minWidth: Layout.controlHeight, minHeight: Layout.controlHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("field.sensorFps.enter")
            .help("field.sensorFps.enter")
            .accessibilityIdentifier("capture-sensor-fps-edit")
            .sheet(isPresented: $editingSensorFPS) { SensorFPSInput(store: store) }
            #if os(iOS)
            .cameraLaunchBarrier(while: editingSensorFPS)
            #endif
        }
    }

    private var mediaPicker: some View {
        Picker("field.media", selection: Binding(get: { store.settings.mediaId }, set: { pickFromMenu(); store.selectMedia($0) })) {
            ForEach(store.availableMedia) { media in
                Text(verbatim: media.label).tag(media.id)
            }
        }
        .fieldPicker(compact: usesCompactLayout)
        .accessibilityIdentifier("capture-media")
    }

    #if os(iOS)
    /// Catalog choices keep their native menu as the readout; the dial below reaches every
    /// preset with one swipe. A typed rate parks beside its nearest preset.
    private func dialField<Value: Hashable, Readout: View>(
        _ title: LocalizedStringKey, values: [Value], selection: Value, parking: Value? = nil, spacing: CGFloat = 56,
        identifier: String, label: @escaping (Value) -> String,
        isNotch: @escaping (Value) -> Bool = { _ in false }, select: @escaping (Value) -> Void,
        settle: @escaping () -> Void = {}, @ViewBuilder readout: () -> Readout
    ) -> some View {
        DialFieldCard(title, readout: readout) {
            // The dial owns detent feedback; the root skips settings changes the dials make.
            // Each detent recalculates; camera memory is saved once the dial settles.
            RulerDial(values: values, selection: values.contains(selection) ? selection : nil, parking: parking,
                      spacing: spacing, identifier: identifier, accessibilityLabel: Text(title),
                      label: label, accessibilityValue: label, customValueDescription: label(selection), isNotch: isNotch,
                      onSelect: select, onSettle: settle)
        }
    }

    private var durationField: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                Text("field.duration")
                    .font(.system(.caption2, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                DurationWheel(components: $wheel, onCommit: commitWheel)
                    .frame(maxWidth: .infinity)
                    .frame(height: wheelHeight)
                    .clipped()
            }
            .background(Palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            quickDurations
        }
        .sensoryFeedback(.selection, trigger: quickDurationTaps)
        .id("capture-duration-field")
    }

    /// Menu readouts beside the dials own their selection tick; the root feedback skips
    /// changes confined to dial-owned fields so dial detents do not tick twice.
    private func pickFromMenu() {
        menuPicks += 1
    }

    /// Every wheel position is a valid plan (24 hours collapses minutes and seconds to 0,
    /// and 00:00:00 means nothing recorded yet), so the wheel always shows the plan in use.
    private func commitWheel(_ duration: DurationComponents) {
        store.setShootHours(duration.totalHours)
    }

    private func applyQuickDuration(_ hours: Double) {
        quickDurationTaps += 1
        wheel = DurationComponents(hours: hours)
        store.setShootHours(hours)
    }
    #else
    private func pickFromMenu() {}

    private var durationField: some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldCard("field.duration") {
                HStack(spacing: 8) {
                    TextField("duration.placeholder", text: durationDraft)
                        .workbenchNumberStyle()
                        .focused($durationFocused)
                        .frame(maxWidth: .infinity, minHeight: Layout.controlHeight)
                        .onSubmit {
                            store.commitDurationDraft()
                            durationFocused = false
                        }
                        .onChange(of: durationFocused) { _, focused in
                            // Losing focus with a valid draft commits it.
                            if !focused { store.commitDurationDraft() }
                        }
                        .accessibilityLabel(Text("field.duration"))
                        .accessibilityHint(Text("duration.actualHint"))
                        .accessibilityIdentifier("capture-duration")
                    Text("duration.inputFormat")
                        .font(.caption)
                        .foregroundStyle(Palette.muted)
                    Stepper("duration.stepper", value: durationBinding, in: CaptureSettings.shootHoursRange, step: 0.25)
                        .labelsHidden()
                        .frame(minWidth: Layout.controlHeight, minHeight: Layout.controlHeight)
                        .accessibilityValue(Text(verbatim: DisplayFormat.plannedDuration(durationBinding.wrappedValue)))
                        .accessibilityIdentifier("duration-stepper")
                }
            }

            if let text = store.durationDraft, store.parsedDurationDraft == nil {
                Label(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "duration.empty" : "duration.invalid",
                      systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("duration-error")
            }
            quickDurations
        }
        .id("capture-duration-field")
    }

    private var durationBinding: Binding<Double> {
        Binding(get: { store.parsedDurationDraft ?? store.settings.shootHours },
                set: { store.setShootHours($0, preservingFormat: true) })
    }

    private func applyQuickDuration(_ hours: Double) {
        store.setShootHours(hours)
    }
    #endif

    private var quickDurations: some View {
        HStack(spacing: 6) {
            Text("duration.quick")
                .font(.caption)
                .foregroundStyle(Palette.muted)
            ForEach([1.0, 4.0, 8.0, 12.0], id: \.self) { hours in
                Button {
                    applyQuickDuration(hours)
                } label: {
                    Text(DisplayFormat.number(hours, decimals: 0))
                        .monospacedDigit()
                        .frame(minWidth: 38, minHeight: Layout.controlHeight)
                }
                .buttonStyle(PresetButtonStyle(selected: store.settings.shootHours == hours))
                .accessibilityLabel(Text("\(DisplayFormat.number(hours, decimals: 0)) hours"))
                .accessibilityIdentifier("duration-quick-\(Int(hours))")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RateResults: View {
    @AppStorage(StorageUnit.preferenceKey) private var unit: StorageUnit = .decimal
    let store: CalculatorStore
    @Binding var showsSummary: Bool
    let narrowColumn: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var usesCompactLayout: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        let result = store.calculation
        let actions = narrowColumn || dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: usesCompactLayout ? 12 : 16) {
            // The answer to the selected question is primary; rate remains a shared reference.
            VStack(alignment: .leading, spacing: 6) {
                Text(store.recordingTask.label)
                    .font(.caption)
                    .foregroundStyle(Palette.muted)
                Text(store.recordingTask == .capacity
                     ? DisplayFormat.compactStorage(result.dayTotalGb, unit: unit)
                     : DisplayFormat.cardRuntime(result.captureRuntimeHours))
                    .font(.system(size: usesCompactLayout ? 38 : 46, weight: .light, design: .monospaced))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(store.recordingTask == .capacity ? "plan-capacity-output" : "card-runtime-output")

            if store.recordingTask == .capacity {
                #if os(macOS)
                if store.durationDraftPending {
                    Label("duration.pending", systemImage: "clock")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("duration-pending")
                }
                #endif
                if result.requiredCards > 1 {
                    Label(AppText.cardChanges(result.requiredCards - 1), systemImage: "exclamationmark.triangle")
                }
                planningRow(title: "field.duration",
                            value: DisplayFormat.plannedDuration(store.settings.shootHours),
                            valueIdentifier: "record-time-output")
            } else {
                planningRow(title: "field.media",
                            value: DisplayFormat.compactStorage(result.media.capacityGb, unit: unit),
                            detail: result.media.label)
            }
            Text(verbatim: "\(DisplayFormat.fps(result.captureFps)) fps · \(result.rateBasis)")
                .font(.caption).foregroundStyle(Palette.muted)
            planningRow(title: "recording.hourlyData",
                        value: "\(DisplayFormat.hourlyRate(result.sensorGbPerHour, unit: unit)) \(unit.symbol)/h",
                        detail: "\(DisplayFormat.number(result.sensorMbps)) Mb/s")
            if !store.summary.entries.isEmpty {
                planningRow(title: store.summary.estimatedCount == store.summary.entries.count ? "summary.total" : "summary.title",
                            value: AppText.summaryAmount(store.summary, unit: unit),
                            detail: AppText.summaryCount(store.summary.entries.count))
                    .accessibilityIdentifier("summary-total")
            }

            actions {
                Button {
                    store.addCurrentToSummary()
                } label: {
                    if dynamicTypeSize.isAccessibilitySize {
                        Label("summary.add", systemImage: "plus")
                    } else {
                        Label(store.addLabel, systemImage: "plus")
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(Text(store.addLabel))
                .accessibilityHint(Text("summary.addHint"))
                .accessibilityValue(Text(AppText.summaryCount(store.summary.entries.count)))
                .disabled(!store.canShareRecording)
                .accessibilityIdentifier("summary-add")

                Button("summary.view") { showsSummary = true }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("summary-open")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(dynamicTypeSize.isAccessibilitySize ? .footnote : .system(size: 12, weight: .medium, design: .monospaced))
        .padding(usesCompactLayout ? 14 : 18)
        .workbenchSurface(cornerRadius: 18)
        .accessibilityElement(children: .contain)
        .textSelection(.enabled)
        .accessibilityIdentifier("rate-results")
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: result.sensorGbPerHour)
    }

    private func planningRow(title: LocalizedStringKey, value: String, detail: String? = nil,
                             valueIdentifier: String = "") -> some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(title)
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if !stacked { Spacer(minLength: 8) }
            VStack(alignment: stacked ? .leading : .trailing, spacing: 2) {
                // The value carries the identifier so it reads as the value, not the row title.
                Text(value)
                    .font(.system(.body, design: .monospaced))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityIdentifier(valueIdentifier)
                // Secondary text is optional when the row label already explains the value.
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Palette.muted)
                        .multilineTextAlignment(stacked ? .leading : .trailing)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if os(iOS)
/// iPhone keeps the answer in the thumb zone above the tab bar, next to the dials that move it,
/// so scrolling to any control never hides the result.
private struct RateMeter: View {
    @AppStorage(StorageUnit.preferenceKey) private var unit: StorageUnit = .decimal
    let store: CalculatorStore
    @Binding var showsSummary: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let result = store.calculation
        let capacity = store.recordingTask == .capacity
        let rate = "\(DisplayFormat.hourlyRate(result.sensorGbPerHour, unit: unit)) \(unit.symbol)/h"
        let spansDays = !capacity && result.captureRuntimeHours >= 24
        let count = store.summary.entries.count
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "\(AppText.resource(store.recordingTask.label)) · \(DisplayFormat.fps(result.captureFps)) fps")
                    .font(.caption)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityLabel(Text(store.recordingTask.label))
                    .accessibilityValue("\(DisplayFormat.fps(result.captureFps)) fps")
                Spacer(minLength: 8)
                Text(verbatim: "\(rate) · \(DisplayFormat.number(result.sensorMbps)) Mb/s")
                    .font(.system(.caption, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            HStack(alignment: .center, spacing: 10) {
                Text(capacity ? DisplayFormat.compactStorage(result.dayTotalGb, unit: unit)
                              : DisplayFormat.cardRuntime(result.captureRuntimeHours))
                    .font(.system(size: spansDays ? 28 : 34, weight: .light, design: .monospaced))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                    .accessibilityIdentifier(capacity ? "plan-capacity-output" : "card-runtime-output")
                Spacer(minLength: 8)
                if let requested = store.requestedCaptureFps {
                    // The format banner can be far above the card picker on a phone.
                    CadenceConfirmation(store: store, requested: requested)
                } else {
                    Button {
                        store.addCurrentToSummary()
                    } label: {
                        // A growing count must never squeeze the storage unit off
                        // a small phone. The summary link below already owns it.
                        VStack(spacing: 2) {
                            Label("summary.add", systemImage: "plus")
                            Text(verbatim: capacity ? DisplayFormat.plannedDuration(store.settings.shootHours) : result.media.label)
                                .font(.caption.monospacedDigit())
                        }
                        .font(.system(.footnote, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(minHeight: Layout.controlHeight)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text(store.addLabel))
                    .accessibilityValue(Text(AppText.summaryCount(count)))
                    .accessibilityHint(Text("summary.addHint"))
                    .disabled(!store.canShareRecording)
                    .accessibilityIdentifier("summary-add")
                }
            }
            if capacity && result.requiredCards > 1 {
                Label(AppText.cardChanges(result.requiredCards - 1), systemImage: "exclamationmark.triangle")
                    .font(.caption)
            }
            Text(result.rateBasis).font(.caption2).foregroundStyle(Palette.muted)
            // How the answer is derived: planned time × rate, or card capacity ÷ rate.
            HStack(spacing: 4) {
                if capacity {
                    Text(verbatim: DisplayFormat.plannedDuration(store.settings.shootHours))
                        .accessibilityIdentifier("record-time-output")
                    Text(verbatim: "× \(rate)")
                } else {
                    Text(verbatim: result.media.label)
                    if let minutes = result.referenceCardMinutes {
                        let reference = "\(DisplayFormat.number(minutes, decimals: 0)) min"
                        let scale = result.captureFps == 24 ? "" : " × 24/\(DisplayFormat.fps(result.captureFps))"
                        Text(verbatim: "· \(reference)\(scale)")
                    } else {
                        Text(verbatim: "÷ \(rate)")
                    }
                }
                Spacer(minLength: 8)
                Group {
                    Button { showsSummary = true } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: summaryButtonTitle)
                                .lineLimit(2)
                                .multilineTextAlignment(.trailing)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(Palette.text)
                        .frame(minHeight: Layout.controlHeight)
                        .contentShape(.rect)
                    }
                    .buttonStyle(WorkbenchPressStyle())
                    .accessibilityIdentifier("summary-open")
                }
            }
            .font(.system(.caption, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(Palette.muted)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(minHeight: Layout.controlHeight)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .workbenchSurface(cornerRadius: 18)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: result.dayTotalGb)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: result.captureRuntimeHours)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: count)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rate-results")
    }

    private var summaryButtonTitle: String {
        let count = store.summary.entries.count
        guard count > 0 else { return AppText.key("summary.view") }
        let amount = AppText.summaryAmount(store.summary, unit: unit)
        // Keep the amount with its unit when the summary wraps on a small screen.
        guard store.summary.estimatedCount == count else { return amount }
        return AppText.summaryLine(count: count, total: amount.replacingOccurrences(of: " ", with: "\u{00a0}"))
    }
}
#endif

/// The shooting-day summary: every added setup with its complete format and both estimates,
/// so the list still serves format comparison while its total answers "how much today".
private struct SummarySheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(StorageUnit.preferenceKey) private var unit: StorageUnit = .decimal
    let store: CalculatorStore
    @State private var projectName = ""
    @State private var createsDay = false
    @State private var dayToClear: UUID?
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?

    private var clearPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .destructiveAction
        #endif
    }

    private var copyButton: some View {
        Button {
            PlatformClipboard.copy(store.readableSummary(storageUnit: unit))
            copied = true
            copyResetTask?.cancel()
            copyResetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled else { return }
                copied = false
            }
        } label: {
            Label(copied ? "nav.copied" : "summary.copy", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .disabled(store.summary.entries.isEmpty)
        .accessibilityIdentifier("summary-copy")
    }

    var body: some View {
        let items = store.summaryItems
        let entries = store.summary.entries
        let displayUnit = store.summary.activeDay.archivedUnit ?? unit
        NavigationStack {
            List {
                Section {
                    Picker("summary.day", selection: Binding(get: { store.summary.activeDay.id }, set: { id in
                        if let day = store.summary.days.first(where: { $0.id == id }) { store.summary.selectDay(day) }
                    })) { ForEach(store.summary.days) { day in Text(day.title).tag(day.id) } }
                    HStack {
                        TextField("summary.project", text: $projectName)
                        Button("action.apply") { store.summary.renameDay(projectName) }.disabled(projectName == store.summary.activeDay.project)
                    }
                    .disabled(store.summary.activeDay.archivedUnit != nil)
                    .onChange(of: store.summary.activeDay, initial: true) { _, day in projectName = day.project }
                    Button("summary.newDay") { createsDay = true }
                    ForEach(entries.filter { $0.snapshot == nil }) { entry in
                        let details = AppText.unavailableSummaryDetails(entry)
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: details).fixedSize(horizontal: false, vertical: true)
                                Text("rate.unknown").font(.caption)
                            }
                            Spacer()
                            if store.summary.activeDay.archivedUnit == nil {
                                Button(role: .destructive) { store.removeSummaryEntry(id: entry.id) } label: {
                                    Label("summary.remove", systemImage: "trash").labelStyle(.iconOnly)
                                        .frame(minWidth: Layout.controlHeight, minHeight: Layout.controlHeight)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityValue(Text(verbatim: details))
                            }
                        }
                    }
                }
                if entries.isEmpty {
                    ContentUnavailableView {
                        Label("summary.empty", systemImage: "sum")
                    } description: {
                        Text("summary.emptyHint")
                    }
                } else {
                    Section {
                        Group {
                            if items.count == entries.count {
                                LabeledContent("summary.total", value: AppText.summaryAmount(store.summary, unit: displayUnit))
                            } else {
                                Label(AppText.summaryAmount(store.summary, unit: displayUnit), systemImage: "exclamationmark.triangle")
                            }
                        }.font(.headline.monospacedDigit())
                            .accessibilityIdentifier("summary-sheet-total")
                        if let backup = store.summary.dailyBackup {
                            LabeledContent("summary.firstDestination", value: DisplayFormat.compactStorage(backup.firstGb, unit: displayUnit))
                            LabeledContent("plan.allCopies", value: DisplayFormat.compactStorage(backup.allGb, unit: displayUnit))
                            if store.summary.activeDay.archivedUnit == nil,
                               let warning = store.destinationWarning(requiredGb: backup.firstGb, unit: displayUnit) {
                                Label(warning, systemImage: "exclamationmark.triangle")
                            }
                        } else {
                            Text("summary.backupUnavailable").font(.caption)
                        }
                        #if os(macOS)
                        // AppKit sheets omit primaryAction items. Keep the copy
                        // action beside the totals, including for archived days.
                        copyButton.buttonStyle(.bordered)
                        #endif
                    } footer: {
                        Text(verbatim: AppText.summaryCount(entries.count))
                            .accessibilityIdentifier("summary-sheet-count")
                    }
                    Section {
                        ForEach(items) { item in
                            SummaryEntryRow(store: store, item: item)
                        }
                    }
                }
            }
            .navigationTitle(AppText.localized("summary.title"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("nav.done") { dismiss() }
                        .accessibilityIdentifier("summary-done")
                }
                #if os(iOS)
                ToolbarItem(placement: .primaryAction) { copyButton }
                #endif
                // Keep the destructive action away from Done.
                ToolbarItem(placement: clearPlacement) {
                    Button("summary.clear", role: .destructive) { dayToClear = store.summary.activeDay.id }
                        .disabled(entries.isEmpty)
                        .disabled(store.summary.activeDay.archivedUnit != nil)
                        .accessibilityIdentifier("summary-clear")
                }
            }
            .onChange(of: store.summary.activeDay.id) { _, _ in dayToClear = nil }
            .confirmationDialog("summary.clearQuestion", isPresented: Binding(
                get: { dayToClear != nil }, set: { if !$0 { dayToClear = nil } }
            ), titleVisibility: .visible, presenting: dayToClear) { id in
                Button("summary.clearConfirm", role: .destructive) { store.clearSummary(dayID: id) }
                    .accessibilityIdentifier("summary-clear-confirm")
            }
        }
        .sheet(isPresented: $createsDay) { SummaryEditSheet(summary: store.summary, entry: nil) }
        #if os(iOS)
        .cameraLaunchBarrier(while: createsDay || dayToClear != nil || projectName != store.summary.activeDay.project)
        #endif
        .onAppear { store.summary.refreshIfNeeded() }
        .onDisappear { copyResetTask?.cancel() }
        .sensoryFeedback(.success, trigger: copied) { _, newValue in newValue }
        .tint(Palette.text)
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 700, minHeight: 520, idealHeight: 680)
        #else
        .presentationDetents([.large])
        #endif
    }
}

private struct SummaryEntryRow: View {
    let store: CalculatorStore
    let item: SummaryItem
    @State private var editing = false

    var body: some View {
        let unit = item.calculation.unit
        let settings = item.entry.settings
        let calculation = item.calculation
        // Catalog mode names are verbatim technical terms and never localized.
        let modeLabel = calculation.modeLabel
        let fps = calculation.captureFps
        // Standalone ProRes captures at project cadence; camera profiles use sensor cadence.
        let fpsLabel: LocalizedStringKey = calculation.standalone ? "field.projectFps" : "field.sensorFps"
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(calculation.cameraName)
                    .font(.headline)
                Spacer()
                Button { editing = true } label: { Label("summary.edit", systemImage: "pencil").labelStyle(.iconOnly) }
                    .buttonStyle(.borderless)
                    .disabled(store.summary.activeDay.archivedUnit != nil)
                    .accessibilityIdentifier("summary-edit-\(item.id.uuidString)")
                Button(role: .destructive) {
                    store.removeSummaryEntry(id: item.id)
                } label: {
                    // The symbol names the action visually; VoiceOver keeps the full label.
                    Label("summary.remove", systemImage: "trash")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: Layout.controlHeight, minHeight: Layout.controlHeight)
                }
                .buttonStyle(.borderless)
                .disabled(store.summary.activeDay.archivedUnit != nil)
                .accessibilityIdentifier("summary-remove-\(item.id.uuidString)")
            }
            Text("\(modeLabel) · \(calculation.resolutionLabel) · \(calculation.codecName)")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if let rig = item.entry.rig, !rig.isEmpty { Text(rig) }
            Text([calculation.basis, calculation.catalogRevision].compactMap { $0 }.joined(separator: " · ")).font(.caption)
            if calculation.reconstructed == true { Text("summary.reconstructed").font(.caption) }
            LabeledContent(fpsLabel, value: "\(DisplayFormat.fps(fps)) fps")
            LabeledContent("result.perHour", value: "\(DisplayFormat.hourlyRate(calculation.sensorGbPerHour, unit: unit)) \(unit.symbol)/h · \(DisplayFormat.number(calculation.sensorMbps)) Mb/s")
            if item.entry.cardAllocation == true {
                LabeledContent("summary.oneCard", value: DisplayFormat.compactStorage(calculation.dayTotalGb, unit: unit))
            } else {
                LabeledContent("result.planCapacity", value: "\(DisplayFormat.plannedDuration(settings.shootHours)) · \(DisplayFormat.compactStorage(calculation.dayTotalGb, unit: unit))")
            }
            LabeledContent("result.cardDuration", value: "\(DisplayFormat.cardRuntime(calculation.captureRuntimeHours)) · \(calculation.mediaLabel)")
            if let backup = item.entry.backup {
                LabeledContent("plan.backup", value: "\(DisplayFormat.compactStorage(backup.destinationGb(for: calculation.dayTotalGb), unit: unit)) × \(backup.copies) · \(AppText.key("plan.reserve")) \(backup.reservePercent)%")
                if backup.proxyGb > 0 {
                    LabeledContent("plan.proxy", value: DisplayFormat.proxyGigabytes(backup.proxyGb))
                }
            }
        }
        .sheet(isPresented: $editing) { SummaryEditSheet(summary: store.summary, entry: item.entry) }
        #if os(iOS)
        .cameraLaunchBarrier(while: editing)
        #endif
        .padding(.vertical, 6)
        .textSelection(.enabled)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("summary-entry-\(item.id.uuidString)")
    }
}

#if os(iOS)
/// A single tap returns to the full result. Preserve the distinction between
/// a theoretical exposure, a camera limit and an approximate flicker solution.
private struct ShutterQuickResult: View {
    let store: CalculatorStore

    var body: some View {
        let result = store.shutterCalculation
        HStack(spacing: 10) {
            if let exposure = result.exposure {
                if let limit = result.maximumExposure {
                    Image(systemName: "exclamationmark.triangle")
                    VStack(alignment: .leading) {
                        Text("shutter.primary.theoretical").font(.caption2)
                        Text("\(DisplayFormat.shutterNumber(exposure.angle))°")
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing) {
                        Text("shutter.field.maxAngle").font(.caption2)
                        Text("\(DisplayFormat.shutterNumber(limit.angle))° · \(DisplayFormat.shutterTime(limit))")
                    }
                } else {
                    if result.compromise != nil && store.shutterSettings.mode == .flicker {
                        Text("shutter.compromise.title").font(.caption)
                    } else {
                        Text("\(DisplayFormat.fps(store.shutterSettings.sensorFps)) fps")
                            .font(.caption).foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 0)
                    Text("\(DisplayFormat.shutterNumber(exposure.angle))° · \(DisplayFormat.shutterTime(exposure))")
                }
            } else {
                Text(result.status == .noCandidates ? "shutter.live.noCandidates" : "shutter.invalid")
                    .font(.callout)
                Spacer(minLength: 0)
            }
            Image(systemName: "arrow.up").font(.caption).accessibilityHidden(true)
        }
        .font(.system(.body, design: .monospaced))
        .monospacedDigit()
        .minimumScaleFactor(0.78)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: Layout.controlHeight)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .workbenchSurface(cornerRadius: 16)
    }
}
#endif

private struct ShutterView: View {
    let store: CalculatorStore
    let isWide: Bool
    let scrollProxy: ScrollViewProxy
    @Binding var readoutAboveViewport: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedInput: ShutterInputField?
    @State private var workspaceSheet: ShutterSheet?
    @State private var editingRig: ShutterRigID?
    @State private var resultHeight: CGFloat = 0
    @State private var editingResultHeight: CGFloat = 0
    @State private var importFeedback: (sensor: Double, project: Double?)?
    @State private var copyRevision = 0
    @State private var showsCopyConfirmation = false
    private var result: ShutterCalculation { store.shutterCalculation }

    private var usesCompactLayout: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        VStack(spacing: Layout.sectionSpacing) {
            HStack(spacing: 8) {
                Picker("shutter.rig.title", selection: Binding(get: { store.shutterWorkspace.selectedRig }, set: { next in
                    focusedInput = nil
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { store.selectShutterRig(next) }
                })) {
                    ForEach(ShutterRigID.allCases) { rig in Text(verbatim: rig.rawValue).tag(rig) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(minHeight: Layout.controlHeight)
                .accessibilityIdentifier("shutter-rig")
                Button("shutter.library.title", systemImage: "tray.full") {
                    focusedInput = nil
                    store.rememberShutterResult()
                    workspaceSheet = .library
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("shutter-library")
                Button { focusedInput = nil; workspaceSheet = .rig } label: {
                    Image(systemName: "slider.horizontal.3").frame(minWidth: Layout.controlHeight, minHeight: Layout.controlHeight)
                }
                .buttonStyle(WorkbenchPressStyle())
                .accessibilityLabel(Text("shutter.rig.configure"))
                .accessibilityIdentifier("shutter-rig-configure")
            }
            if !store.shutterWorkspace.active.cameraLabel.isEmpty {
                Text(store.shutterWorkspace.active.cameraLabel).font(.caption).foregroundStyle(Palette.muted)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Picker("shutter.field.mode", selection: switching(\.mode)) {
                ForEach(ShutterMode.allCases) { mode in Text(mode.label).tag(mode) }
            }
            .pickerStyle(.segmented)
            .frame(minHeight: Layout.controlHeight)
            .accessibilityIdentifier("shutter-mode")
            #if os(iOS)
            // A single layout keeps focused fields and draft text alive through
            // resizing. iPad and compact iPhone lead with the result; regular
            // iPhone width keeps the original controls-first stack.
            let resultFirstWhenStacked = UIDevice.current.userInterfaceIdiom == .pad || usesCompactLayout
            AdaptiveWorkbenchLayout(wide: isWide, resultFirstWhenStacked: resultFirstWhenStacked, leadingFraction: 0.55) {
                controls
                shutterResult.accessibilitySortPriority(!isWide && resultFirstWhenStacked ? 1 : 0)
            }
            #else
            VStack(spacing: Layout.sectionSpacing) {
                controls
                shutterResult
            }
            #endif
        }
        // Tab switches cancel focus-driven scrolling while preserving input drafts.
        .onDisappear { focusedInput = nil }
        .shutterInputToolbar(focusedInput: $focusedInput)
        .task(id: focusedInput) {
            #if os(iOS)
            guard let field = focusedInput else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled else { return }
            scrollProxy.scrollTo(field, anchor: .center)
            #endif
        }
        .onChange(of: focusedInput) { old, new in
            if let old, let editingRig {
                store.finishShutterField(old, rig: editingRig)
            }
            if old == nil, new != nil { editingResultHeight = resultHeight }
            editingRig = new == nil ? nil : store.shutterWorkspace.selectedRig
        }
        .onChange(of: store.shutterInputRevision) { _, _ in
            importFeedback = nil
            focusedInput = nil
            showsCopyConfirmation = false
        }
        .onChange(of: store.shutterSettings.mode) { _, _ in
            focusedInput = nil
            editingResultHeight = 0
            importFeedback = nil
        }
        .onChange(of: store.shutterWorkspace.selectedRig) { _, _ in
            focusedInput = nil; importFeedback = nil; showsCopyConfirmation = false
        }
        .alert("shutter.import", isPresented: $confirmsRateImport) {
            Button("\(AppText.key("field.sensorFps")) · \(DisplayFormat.fps(store.calculation.captureFps)) fps") {
                applyImportedRates(includeProject: false)
            }.accessibilityIdentifier("shutter-import-capture")
            Button("\(AppText.key("field.sensorFps")) + \(AppText.key("field.projectFps")) · \(DisplayFormat.fps(store.calculation.captureFps))/\(DisplayFormat.fps(store.settings.projectFps))") {
                applyImportedRates(includeProject: true)
            }.accessibilityIdentifier("shutter-import-both")
            Button("shutter.library.cancel", role: .cancel) {}
        } message: {
            let rig = store.shutterWorkspace.active
            Text(verbatim: "\(store.currentCamera.name) → \(rig.id.rawValue)" + (rig.cameraLabel.isEmpty ? "" : " · \(rig.cameraLabel)"))
        }
        .sheet(item: $workspaceSheet) { sheet in
            switch sheet {
            case .library: ShutterLibraryView(store: store)
            case .rig: ShutterRigView(store: store)
            case .save(let record): ShutterSaveView(store: store, snapshot: record)
            }
        }
        #if os(iOS)
        .cameraLaunchBarrier(while: confirmsRateImport) { confirmsRateImport = false }
        .cameraLaunchBarrier(while: workspaceSheet != nil) {
            // Rig labels and saved setups have drafts. Only the library can close automatically.
            if case .library = workspaceSheet { workspaceSheet = nil }
        }
        #endif
        .task(id: copyRevision) {
            guard showsCopyConfirmation else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            showsCopyConfirmation = false
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if usesCompactLayout {
                VStack(spacing: 8) { shutterFields }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 12)], alignment: .leading, spacing: 8) {
                    shutterFields
                }
            }
        }
        #if os(macOS)
        .padding(18)
        .workbenchSurface(cornerRadius: 12)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shutter-controls")
        #if os(iOS)
        // The ruler and preset strips scroll beyond their visible column.
        // Keep their hit and accessibility regions out of the adjacent result.
        .contentShape([.interaction, .accessibility], Rectangle())
        #endif
    }

    // Import is a secondary action of the camera FPS field, with a full accessible
    // label and tooltip so the compact icon remains understandable on every platform.
    @State private var confirmsRateImport = false
    private func applyImportedRates(includeProject: Bool) {
        focusedInput = nil
        showsCopyConfirmation = false
        importFeedback = store.importShutterFrameRates(includeProject: includeProject)
    }

    private var importFrameRatesButton: some View {
        Button { confirmsRateImport = true } label: {
            Label("shutter.import", systemImage: "arrow.down.doc")
                .labelStyle(.iconOnly)
                .frame(minWidth: Layout.controlHeight, minHeight: Layout.controlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchPressStyle())
        .accessibilityIdentifier("shutter-import")
        .accessibilityHint(Text("shutter.importHint"))
        .help(Text("shutter.import"))
    }

    @ViewBuilder
    private var shutterFields: some View {
        numberField("shutter.field.cameraFPS", field: .sensorFps, suffix: "FPS", presets: true)
        if store.shutterSettings.mode == .conversion {
            VStack(alignment: .leading, spacing: 8) {
                Picker("shutter.field.input", selection: switching(\.direction)) {
                    ForEach(ShutterDirection.allCases) { direction in Text(direction.label).tag(direction) }
                }
                .pickerStyle(.segmented)
                .frame(minHeight: Layout.controlHeight)
                .accessibilityIdentifier("shutter-direction")
                if store.shutterSettings.direction == .angleToTime {
                    numberField("shutter.field.angle", field: .angle, suffix: "°")
                        .transition(.opacity)
                } else {
                    numberField("shutter.field.time", field: .shutterDenominator, suffix: "")
                        .transition(.opacity)
                }
            }
            .transition(.opacity)
        }
        if store.shutterSettings.mode == .matching {
            numberField("shutter.field.projectFPS", field: .projectFps, suffix: "FPS", presets: true)
            FieldCard("shutter.field.match") {
                Picker("shutter.field.match", selection: value(\.match)) {
                    ForEach(ShutterMatch.allCases) { match in Text(match.label).tag(match) }
                }
                .fieldPicker(compact: usesCompactLayout)
                .accessibilityIdentifier("shutter-match")
            }
            numberField("shutter.field.baseline", field: .targetAngle, suffix: "°")
            FieldCard("shutter.field.lightCheck") {
                Toggle("shutter.field.lightCheck", isOn: value(\.checksFlicker))
                    .labelsHidden()
                    .accessibilityLabel(Text("shutter.field.lightCheck"))
                    .accessibilityIdentifier("shutter-light-check")
            }
        }
        if store.shutterSettings.mode == .flicker {
            numberField("shutter.field.preferred", field: .preferredAngle, suffix: "°")
        }
        numberField("shutter.field.maxAngle", field: .maxAngle, suffix: "°")
        if store.shutterSettings.needsLight {
            FieldCard("shutter.field.lightSource") {
                Picker("shutter.field.lightSource", selection: value(\.light)) {
                    ForEach(ShutterLight.allCases) { light in Text(light.label).tag(light) }
                }
                .fieldPicker(compact: usesCompactLayout)
                .accessibilityIdentifier("shutter-light-source")
            }
            if store.shutterSettings.light == .custom {
                numberField("shutter.field.lightPulseRate", field: .customLightHz, suffix: "Hz")
            }
            if store.shutterSettings.light == .displays {
                VStack(alignment: .leading, spacing: 4) {
                    FieldCard("shutter.field.displayRates") {
                        HStack {
                            TextField("shutter.displayPlaceholder", text: displayRefreshDraft)
                                .workbenchNumberStyle()
                                .frame(minHeight: Layout.controlHeight)
                                .focused($focusedInput, equals: .customLightHz)
                                .submitLabel(.done)
                                .onSubmit { focusedInput = nil }
                                .accessibilityLabel(Text("shutter.displayAccessibility"))
                                .accessibilityIdentifier("shutter-display-rates")
                            clearExpression(displayRefreshDraft, focus: .customLightHz,
                                            label: "shutter.clearDisplays", id: "shutter-clear-displays")
                        }
                    }
                    Text("shutter.displayHint")
                        .font(.caption)
                        .foregroundStyle(Palette.muted)
                    if store.shutterEditor.validatedFields.contains(.customLightHz), store.shutterSettings.displayRefreshMilliHz == nil {
                        Label(ShutterSettings.displayRefreshError, systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .id(ShutterInputField.customLightHz)
            }
        }
    }

    private var primaryReadout: some View {
        let calculation = result
        return VStack(alignment: .leading, spacing: 12) {
            if let exposure = calculation.exposure {
                if store.shutterSettings.mode == .conversion,
                   store.shutterSettings.direction == .angleToTime {
                    Text("shutter.primary.time")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Palette.muted)
                    Text(DisplayFormat.shutterTime(exposure))
                        .font(.system(size: usesCompactLayout ? 34 : 38, weight: .light, design: .monospaced))
                        .monospacedDigit()
                        .accessibilityIdentifier("shutter-time-primary")
                } else {
                    Text(calculation.status == .exceedsMaximum ? "shutter.primary.theoretical" :
                            store.shutterSettings.mode == .flicker
                            ? (calculation.compromise == nil ? "shutter.primary.recommended" : "shutter.compromise.title")
                            : "shutter.primary.angle")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Palette.muted)
                    Text("\(DisplayFormat.shutterNumber(exposure.angle))°")
                        .font(.system(size: usesCompactLayout ? 34 : 38, weight: .light, design: .monospaced))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: exposure.angle)
                        .accessibilityIdentifier("shutter-angle-output")
                }
            } else {
                switch calculation.status {
                case .invalidInput(let field):
                    statusLabel(field.error(for: store.shutterSettings[keyPath: field.keyPath]) ?? AppText.key("shutter.invalid"), symbol: "pencil.circle")
                case .invalidDisplays:
                    statusLabel(ShutterSettings.displayRefreshError, symbol: "pencil.circle")
                case .numericalLimit:
                    statusLabel(AppText.key("shutter.numericalLimit"), symbol: "exclamationmark.triangle")
                case .noCandidates:
                    noCandidates
                default:
                    EmptyView()
                }
            }
        }
        #if os(iOS)
        // Observe only the crossing, not every scroll offset. A bottom inset
        // leaves this upper edge stable as the user types or moves the dial.
        .onGeometryChange(for: Bool.self) { geometry in
            geometry.frame(in: .scrollView(axis: .vertical)).maxY <= 0
        } action: { above in
            readoutAboveViewport = above
        }
        #endif
    }

    private var shutterResult: some View {
        let calculation = result
        // A pending conversion hides the readout and its actions. On a
        // stacked phone keep the measured height through blur and rig
        // changes so the first valid tick cannot push the dial under the tabs.
        let pendingConversion = usesCompactLayout && store.shutterSettings.mode == .conversion && calculation.exposure == nil
        let reservedHeight = focusedInput != nil || pendingConversion ? editingResultHeight : 0
        return VStack(alignment: .leading, spacing: 12) {
            primaryReadout
            if let exposure = calculation.exposure {
                if !(store.shutterSettings.mode == .conversion && store.shutterSettings.direction == .angleToTime) {
                    Text(DisplayFormat.shutterTime(exposure))
                        .font(.system(.body, design: .monospaced))
                        .accessibilityIdentifier("shutter-time-output")
                } else {
                    Text("\(DisplayFormat.shutterNumber(exposure.angle))°")
                        .font(.system(.body, design: .monospaced))
                        .accessibilityIdentifier("shutter-angle-output")
                }
                if calculation.status == .exceedsMaximum {
                    // Critical feasibility stays beside the answer, outside collapsed details.
                    statusLabel(AppText.shutterOverLimit(store.shutterSettings.maxAngle), symbol: "exclamationmark.triangle")
                        .accessibilityIdentifier("shutter-over-limit")
                    if let alternative = calculation.maximumExposure,
                       let stops = calculation.maximumExposureDifferenceStops {
                        Text(AppText.shutterMaximumAlternative(alternative, stops: stops))
                            .font(.system(.caption, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("shutter-maximum-alternative")
                        if let matches = calculation.maximumMatchesLightCycles {
                            statusLabel(AppText.key(matches ? "shutter.limitAligned" : "shutter.limitPartial"),
                                        symbol: matches ? "checkmark.circle" : "info.circle")
                        }
                    }
                }
                HStack(spacing: 8) {
                    Button {
                        store.rememberShutterResult()
                        PlatformClipboard.copy(store.readableShutterSummary())
                        showsCopyConfirmation = true
                        copyRevision += 1
                    } label: {
                        // Reserve the full action label so completion feedback does not shift the button.
                        ZStack {
                            Label("shutter.copyResult", systemImage: "doc.on.doc").hidden()
                            Label(showsCopyConfirmation ? "shutter.copied" : "shutter.copyResult",
                                  systemImage: showsCopyConfirmation ? "checkmark" : "doc.on.doc")
                        }
                        .frame(minHeight: Layout.controlHeight)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("shutter-copy-action")
                    Button("shutter.library.save", systemImage: "bookmark") {
                        focusedInput = nil
                        if let record = store.currentShutterRecord() { workspaceSheet = .save(record) }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("shutter-save-setup")
                }
            }

            if store.shutterSettings.needsLight {
                Text(AppText.shutterLightModel(store.shutterSettings))
                    .font(.caption).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if !calculation.candidates.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(calculation.candidates) { candidate in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(DisplayFormat.shutterNumber(candidate.exposure.angle))° · \(DisplayFormat.shutterTime(candidate.exposure))")
                                    let target = store.shutterSettings.mode == .flicker ? store.shutterSettings.preferredAngle : calculation.exposure?.angle
                                    if let target, let stops = candidate.differenceStops(relativeTo: target) {
                                        Text(AppText.shutterCandidateDifference(stops))
                                            .font(.caption).foregroundStyle(Palette.muted)
                                    }
                                }
                                Spacer(minLength: 4)
                                if store.shutterSettings.mode == .flicker {
                                    Button("shutter.candidate.use") {
                                        focusedInput = nil
                                        store.shutterEditor.text.removeValue(forKey: .preferredAngle)
                                        store.chooseShutterCandidate(candidate)
                                    }
                                    .buttonStyle(.bordered)
                                    .frame(minHeight: Layout.controlHeight)
                                    .accessibilityLabel(Text("shutter.candidate.use") + Text(verbatim: " \(DisplayFormat.shutterNumber(candidate.exposure.angle))°"))
                                    .accessibilityIdentifier("shutter-candidate-\(candidate.cycles)")
                                }
                            }
                        }
                        Text("shutter.candidate.scope").font(.caption).foregroundStyle(Palette.muted)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("shutter-candidates")
                }
            }

            if calculation.compromise != nil {
                // Keep the qualification visible even when the details disclosure is collapsed.
                statusLabel(AppText.localized("shutter.compromise.notice"), symbol: "info.circle")
                    .accessibilityIdentifier("shutter-compromise-notice")
            }
            if calculation.exposure != nil {
                DisclosureGroup {
                    shutterDetails
                } label: {
                    Text("result.technicalDetails")
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: Layout.controlHeight, alignment: .leading)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("shutter-details")
            }
        }
        .frame(maxWidth: .infinity,
               minHeight: max(store.shutterSettings.mode == .conversion ? Layout.shutterResultMinimumHeight : 0,
                              reservedHeight), alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            resultHeight = height
            if focusedInput != nil { editingResultHeight = max(editingResultHeight, height) }
        }
        .padding(usesCompactLayout ? 14 : 18)
        .workbenchSurface(cornerRadius: 18)
        .accessibilityElement(children: .contain)
        .textSelection(.enabled)
        .accessibilityIdentifier("shutter-results")
        .id(CalculatorView.shutter)
    }

    private var shutterDetails: some View {
        let calculation = result
        return VStack(alignment: .leading, spacing: 12) {
            if let exposure = calculation.exposure {
                Text(DisplayFormat.exposureDuration(exposure))
                    .font(.system(.caption, design: .monospaced))
                if calculation.status != .exceedsMaximum {
                    Detail("shutter.withinLimit")
                }
                if let speed = calculation.playbackSpeed, let duration = calculation.durationMultiplier {
                    Text("\(DisplayFormat.shutterNumber(speed))× PLAYBACK · \(DisplayFormat.shutterNumber(duration))× DURATION")
                        .font(.system(.caption, design: .monospaced))
                        .accessibilityIdentifier("shutter-playback-output")
                    Detail(store.shutterSettings.match == .exposure
                           ? "shutter.matchesExposure"
                           : "shutter.keepsAngle")
                    Detail("shutter.frameByFrame")
                }
            }
            if store.shutterSettings.needsLight {
                if let matches = calculation.matchesLightCycles {
                    let completeKey = store.shutterSettings.light == .displays ? "shutter.displayComplete" : "shutter.complete"
                    let incompleteKey = store.shutterSettings.light == .displays ? "shutter.displayIncomplete" : "shutter.incomplete"
                    statusLabel(matches ? AppText.localized(String.LocalizationValue(completeKey))
                                : AppText.localized(String.LocalizationValue(incompleteKey)),
                                symbol: matches ? "checkmark.circle" : "info.circle")
                    if calculation.candidates.isEmpty && calculation.compromise == nil { noCandidates }
                }
                if let compromise = calculation.compromise {
                    Divider().overlay(Palette.line)
                    Text("shutter.compromise.title").font(.system(.caption, design: .monospaced))
                    Text("\(DisplayFormat.shutterNumber(compromise.exposure.angle))° · \(DisplayFormat.shutterTime(compromise.exposure))")
                        .accessibilityIdentifier("shutter-compromise-output")
                    Text(AppText.compromiseError(compromise.worstError))
                    ForEach(compromise.displays) { display in
                        Text(AppText.displayCycleMatch(display))
                            .font(.system(.caption, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Detail("shutter.compromise.method")
                    if compromise.approximateSearch { Detail("shutter.compromise.approximate") }
                    if store.shutterSettings.mode == .matching { Detail("shutter.referenceOnly") }
                }
                if !calculation.candidates.isEmpty {
                    Divider().overlay(Palette.line)
                    Text(store.shutterSettings.light == .displays ? "shutter.displayCandidates" : "shutter.candidates")
                        .font(.system(.caption, design: .monospaced))
                    ForEach(calculation.candidates) { candidate in
                        VStack(alignment: .leading, spacing: 4) {
                            if store.shutterSettings.light == .displays,
                               let rates = store.shutterSettings.displayRefreshMilliHz {
                                Text("\(DisplayFormat.shutterNumber(candidate.exposure.angle))°")
                                let cyclesLabel = AppText.localized("shutter.cycles")
                                Text(rates.map { rate in
                                    let hz = Double(rate) / 1_000
                                    return "\(DisplayFormat.shutterNumber(hz)) Hz × \(DisplayFormat.shutterNumber(candidate.exposure.exposureSeconds * hz)) \(cyclesLabel)"
                                }.joined(separator: " · "))
                            } else {
                                Text("\(DisplayFormat.shutterNumber(candidate.exposure.angle))° · \(DisplayFormat.shutterNumber(candidate.cycles)) LIGHT CYCLES")
                            }
                            Text(DisplayFormat.shutterTime(candidate.exposure))
                                .foregroundStyle(Palette.muted)
                            Text(DisplayFormat.exposureDuration(candidate.exposure))
                                .foregroundStyle(Palette.muted)
                        }
                        .font(.system(.caption, design: .monospaced))
                        .accessibilityElement(children: .contain)
                    }
                    if store.shutterSettings.mode == .matching {
                        Detail("shutter.referenceOnly")
                    }
                }
                if store.shutterSettings.light == .displays {
                    Detail("shutter.displayModel")
                } else {
                    Detail("shutter.periodicModel")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private var noCandidates: some View {
        statusLabel(store.shutterSettings.light == .displays
                    ? AppText.localized("shutter.noDisplayCandidates")
                    : AppText.resolve("shutter.noCandidates", defaultValue: "No complete light-cycle exposure fits the current angle limit. This does not prove that flicker will occur.", comment: "No candidate status."), symbol: "info.circle")
            .accessibilityIdentifier("shutter-no-candidates")
    }

    private func statusLabel(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("shutter-status")
    }

    private func numberField(_ title: LocalizedStringKey, field: ShutterInputField, suffix: String,
                             presets: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            #if os(iOS)
            // Frame rates swipe through every exact preset; the readout still accepts typed cadences.
            if presets {
                frameRateDialCard(title, field: field, suffix: suffix)
            } else {
                numberCard(title, field: field, suffix: suffix, presets: false)
            }
            #else
            numberCard(title, field: field, suffix: suffix, presets: presets)
            #endif
            if presets {
                #if os(macOS)
                quickPresets(field: field, values: ShutterFramePreset.quick.map { ($0.shortLabel, $0.fps, $0.label) })
                #endif
            } else if [.angle, .targetAngle, .preferredAngle].contains(field) {
                quickPresets(field: field, values: [90.0, 172.8, 180, 270].map {
                    (DisplayFormat.shutterNumber($0) + "°", $0, DisplayFormat.shutterNumber($0) + "°")
                })
            } else if field == .shutterDenominator {
                quickPresets(field: field, values: [48.0, 50, 60, 100].map {
                    ("1/" + DisplayFormat.shutterNumber($0), $0, "1/" + DisplayFormat.shutterNumber($0) + " s")
                })
                Text("shutter.timeInputHint")
                    .font(.caption).foregroundStyle(Palette.muted)
            }
            if field == .sensorFps, let importFeedback {
                Label(AppText.imported(sensorFps: importFeedback.sensor, projectFps: importFeedback.project),
                      systemImage: "checkmark.circle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("shutter-import-feedback")
            }
            if store.shutterEditor.validatedFields.contains(field), let error = field.error(for: store.shutterSettings[keyPath: field.keyPath]) {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("shutter-error-\(field.rawValue)")
            }
        }
        .id(field)
    }

    // Replacing a fraction or a list should not require selecting several text
    // tokens. Use the editing binding so clearing also invalidates the old result.
    private func clearExpression(_ text: Binding<String>, focus: ShutterInputField,
                                 label: LocalizedStringKey, id: String) -> some View {
        Button {
            text.wrappedValue = ""
            focusedInput = focus
        } label: {
            Image(systemName: "xmark.circle.fill")
                .frame(minWidth: Layout.controlHeight, minHeight: Layout.controlHeight)
        }
        .buttonStyle(WorkbenchPressStyle())
        .disabled(text.wrappedValue.isEmpty)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(id)
    }

    private func numberCard(_ title: LocalizedStringKey, field: ShutterInputField, suffix: String,
                            presets: Bool) -> some View {
        FieldCard(title) {
            HStack {
                numberInput(title, field: field, suffix: suffix,
                            alignment: usesCompactLayout ? .trailing : .leading)
                if field == .shutterDenominator {
                    clearExpression(draft(field), focus: field, label: "shutter.clearTime", id: "shutter-clear-time")
                }
                if !suffix.isEmpty { Text(verbatim: suffix).foregroundStyle(Palette.muted) }
                if presets {
                    Menu {
                        ForEach(ShutterFramePreset.dialPresets(for: field)) { preset in
                            Button(preset.label) { setNumber(preset.fps, field: field) }
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                            .frame(minWidth: Layout.controlHeight, minHeight: Layout.controlHeight)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    // Two preset menus can share the screen in matching mode, so
                    // the label names its field; both halves stay localized.
                    .accessibilityLabel(Text(title) + Text(verbatim: " · ") + Text("shutter.presets"))
                    .accessibilityIdentifier("shutter-presets-\(field.rawValue)")
                }
                if field == .sensorFps { importFrameRatesButton }
            }
        }
    }

    private func numberInput(_ title: LocalizedStringKey, field: ShutterInputField, suffix: String,
                             alignment: TextAlignment) -> some View {
        TextField(title, text: draft(field))
            .workbenchNumberStyle()
            .frame(minHeight: Layout.controlHeight)
            .multilineTextAlignment(alignment)
            .numericKeyboard(allowsTimeExpression: field == .shutterDenominator)
            .focused($focusedInput, equals: field)
            .submitLabel(.done)
            .onSubmit { store.shutterEditor.validatedFields.insert(field); focusedInput = nil }
            .accessibilityLabel(Text(title))
            .accessibilityHint(Text(suffix))
            .accessibilityIdentifier("shutter-\(field.rawValue)")
    }

    #if os(iOS)
    private func frameRateDialCard(_ title: LocalizedStringKey, field: ShutterInputField, suffix: String) -> some View {
        let presets = ShutterFramePreset.dialPresets(for: field)
        let value = store.shutterSettings[keyPath: field.keyPath]
        // Exact rational presets match exactly; typed cadences park beside the nearest stop.
        let selected = presets.first { $0.fps == value }
        let nearest = value.isFinite ? presets.min { abs($0.fps - value) < abs($1.fps - value) } : nil
        return DialFieldCard(title) {
            HStack(spacing: 8) {
                numberInput(title, field: field, suffix: suffix, alignment: .trailing)
                Text(verbatim: suffix).foregroundStyle(Palette.muted)
                if field == .sensorFps { importFrameRatesButton }
            }
        } dial: {
            RulerDial(values: presets, selection: selected, parking: nearest,
                      identifier: "shutter-dial-\(field.rawValue)",
                      accessibilityLabel: Text(title) + Text(verbatim: " · ") + Text("shutter.presets"),
                      label: \.shortLabel, accessibilityValue: \.label,
                      customValueDescription: value.isFinite ? "\(DisplayFormat.shutterNumber(value)) fps" : nil,
                      isNotch: { FrameRateNotch.contains($0.fps) },
                      onSelect: { preset in dialFrameRate(preset.fps, field: field) },
                      // Persistence and history record the settled cadence, not each detent passed.
                      onSettle: {
                          store.persistShutterChanges()
                          store.rememberShutterResult()
                      })
        }
    }

    private func dialFrameRate(_ fps: Double, field: ShutterInputField) {
        showsCopyConfirmation = false
        importFeedback = nil
        focusedInput = nil
        store.shutterEditor.text.removeValue(forKey: field)
        store.shutterEditor.validatedFields.remove(field)
        store.updateShutterSettings(fps, at: field.keyPath, persisting: false)
    }
    #endif

    private var displayRefreshDraft: Binding<String> {
        Binding(get: { store.shutterSettings.displayRefreshRates }, set: { text in
            // Update the live result and valid launch memory while typing; the shared
            // focus/submit handler records history only when editing is completed.
            showsCopyConfirmation = false
            store.updateShutterSettings(text, at: \.displayRefreshRates)
            store.shutterEditor.validatedFields.remove(.customLightHz)
        })
    }

    private func draft(_ field: ShutterInputField) -> Binding<String> {
        Binding(get: {
            if let draft = store.shutterEditor.text[field] { return draft }
            let number = store.shutterSettings[keyPath: field.keyPath]
            guard number.isFinite else { return "" }
            let formatted = DisplayFormat.shutterNumber(number)
            return field == .shutterDenominator ? "1/\(formatted) s" : formatted
        }, set: { text in
            // Clear feedback at the edit event; NaN draft settings are not an Equatable trigger.
            showsCopyConfirmation = false
            if field == .sensorFps || field == .projectFps { importFeedback = nil }
            store.shutterEditor.text[field] = text
            // A trailing decimal separator is an unfinished draft, never a silently committed integer.
            let separator = Locale.current.decimalSeparator ?? "."
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: separator, with: ".")
            let parsed = field == .shutterDenominator ? ShutterTimeInput.denominator(text)
                : (normalized.hasSuffix(".") ? nil : Double(normalized))
            store.updateShutterSettings(parsed ?? .nan, at: field.keyPath)
            store.shutterEditor.validatedFields.remove(field)
        })
    }

    private func setNumber(_ number: Double, field: ShutterInputField) {
        showsCopyConfirmation = false
        if field == .sensorFps || field == .projectFps { importFeedback = nil }
        focusedInput = nil
        store.shutterEditor.text.removeValue(forKey: field)
        store.shutterEditor.validatedFields.remove(field)
        store.updateShutterSettings(number, at: field.keyPath)
        store.rememberShutterResult()
    }

    /// Presets reuse the existing monochrome button style and exact model values.
    private func quickPresets(field: ShutterInputField, values: [(String, Double, String)]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(values, id: \.1) { title, number, accessibleLabel in
                    let selected = store.shutterSettings[keyPath: field.keyPath] == number
                    Button(title) { setNumber(number, field: field) }
                        .buttonStyle(PresetButtonStyle(selected: selected))
                        .accessibilityLabel(accessibleLabel)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("shutter-quick-\(field.rawValue)-\(number)")
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    /// Animate only explicit task/direction changes. Fields retain their identity and
    /// draft storage, and native SwiftUI transactions can be interrupted by another tap.
    private func switching<Value>(_ keyPath: WritableKeyPath<ShutterSettings, Value>) -> Binding<Value> {
        Binding(get: { store.shutterSettings[keyPath: keyPath] }, set: { next in
            focusedInput = nil
            showsCopyConfirmation = false
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                store.updateShutterSettings(next, at: keyPath)
            }
            store.rememberShutterResult()
        })
    }

    private func value<Value>(_ keyPath: WritableKeyPath<ShutterSettings, Value>) -> Binding<Value> {
        Binding(get: { store.shutterSettings[keyPath: keyPath] },
                set: {
                    showsCopyConfirmation = false
                    store.updateShutterSettings($0, at: keyPath)
                    store.rememberShutterResult()
                })
    }
}

#Preview("Regular Workbench") {
    ContentView().frame(width: 940, height: 760)
        #if os(iOS)
        .environmentObject(CameraLaunchScene())
        #endif
}

#Preview("Compact iPhone") {
    ContentView().frame(width: 393, height: 852)
        #if os(iOS)
        .environmentObject(CameraLaunchScene())
        #endif
}

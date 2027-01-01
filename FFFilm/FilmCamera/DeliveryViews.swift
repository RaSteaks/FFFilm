#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

extension RollPosition {
    /// "001 · 02/36" is unintelligible when read aloud.
    var spoken: String { String(format: AppText.key("camera.position"), roll, frame, Self.length) }
}

extension CameraShot {
    var title: String { recipe.look.name + " · " + position.label }

    /// Roll and frame numbers repeat across projects. Identify the owner of
    /// the staged shot even when recovery is opened from a different album.
    func projectLabel(in projects: [CameraProject]) -> String {
        let name = projects.first { $0.id == albumProjectID }?.albumTitle ?? albumProjectID.uuidString
        return String(format: AppText.key("camera.album.shotProject"), name)
    }

    /// Enough to find one photo among several from the same minute.
    var details: String {
        let locale = AppLanguagePreference.shared.language.locale
        let taken = date.formatted(.dateTime.month().day().hour().minute().second().locale(locale))
        return [taken, recipe.aspect.rawValue, recipe.signal.badge].joined(separator: " · ")
    }

    /// What one save adds to the album, so a pair is not mistaken for a duplicate.
    var versions: String {
        if originalOnly == true { return AppText.key("camera.version.original") }
        var names = [AppText.key("camera.version.framed")]
        if recipe.savePlain { names.append(AppText.key("camera.version.plain")) }
        if recipe.saveOriginal { names.append(AppText.key("camera.version.original")) }
        return names.formatted(.list(type: .and).locale(AppLanguagePreference.shared.language.locale))
    }

    var spoken: String { recipe.look.name + ", " + position.spoken }
}

private extension CameraDelivery.Issue {
    func message(_ cause: CameraDelivery.FailureCause?) -> String {
        switch self {
        case .permission: "camera.albumDenied"
        case .failed:
            switch cause {
            case .storage: "camera.failure.storage"
            case .original: "camera.failure.original"
            case .rendering: "camera.failure.rendering"
            case .journal: "camera.failure.journal"
            case .photos: "camera.failure.photos"
            case nil: "camera.notSaved"
            }
        case .uncertain: "camera.unknown"
        case .cleanup: "camera.cleanup"
        }
    }
}

/// Inline, in whichever workspace is visible. The camera shows save progress
/// beside its counter instead, so the finder never moves while shooting.
struct DeliveryNotice: View {
    let delivery: CameraDelivery
    var showsProgress = true
    @State private var reviewing = false

    var body: some View {
        // Keep the review's presentation host alive while the last visible
        // issue is being retried and the camera suppresses the progress bar.
        VStack(spacing: 0) {
            if delivery.waitingForStorage {
                strip {
                    Text("camera.memoryOnly").fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("camera-memory-only")
                } action: {
                    if delivery.canReview { reviewButton }
                    Button("camera.retry") { Task { await delivery.retryStaging() } }
                        .disabled(delivery.reserving)
                        .accessibilityIdentifier("camera-retry-staging")
                }
            } else if let warning = delivery.captureWarning {
                strip { Text(verbatim: AppText.key(warning)) } action: {
                    Button("negative.done") { delivery.captureWarning = nil }
                }
            } else if delivery.archiveUnavailable {
                strip { Text("camera.archiveError") } action: {
                    Button("camera.retry") { Task { await delivery.activate() } }
                }
            } else if let item = delivery.firstIssue {
                let message = item.issue.message(delivery.failureCauses[item.shot.id])
                let project = item.shot.projectLabel(in: delivery.projects)
                strip {
                    HStack(spacing: 10) {
                        ShotPreview(shot: item.shot, delivery: delivery).frame(width: 52, height: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.shot.title).font(.caption.monospaced().weight(.semibold))
                                .lineLimit(2).minimumScaleFactor(0.8)
                            Text(verbatim: project).font(.caption)
                            Text(LocalizedStringKey(message)).font(.caption)
                                .foregroundStyle(Palette.muted)
                            if delivery.unresolved.count > 1 {
                                Text(verbatim: String(format: AppText.key("camera.moreIssues"), delivery.unresolved.count - 1))
                                    .font(.caption2).foregroundStyle(Palette.muted)
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: [project, item.shot.spoken, AppText.key(message)].joined(separator: ". ")))
                } action: {
                    reviewButton
                }
            } else if showsProgress, !delivery.pending.isEmpty {
                DeliveryProgress(count: delivery.pending.count)
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                    .background(Palette.background)
            }
        }
        .sheet(isPresented: $reviewing) { DeliveryReview(delivery: delivery) }
        .cameraLaunchBarrier(while: reviewing)
    }

    private var reviewButton: some View {
        Button("camera.review") { reviewing = true }.accessibilityIdentifier("camera-review")
    }

    private func strip(@ViewBuilder _ content: () -> some View, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 12) {
            content().font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            action().font(.subheadline.bold()).frame(minWidth: 44, minHeight: 44)
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(Palette.controlSurface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-delivery-notice")
    }
}

struct DeliveryProgress: View {
    let count: Int
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            ProgressView().controlSize(.mini)
            if !compact { Text("camera.saving") }
            Text(verbatim: "\(count)").monospacedDigit()
        }
        .font(.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: AppText.key("camera.saving") + " \(count)"))
    }
}

/// The stored photo with its film look, or a film symbol if it cannot be read.
private struct ShotPreview: View {
    let shot: CameraShot
    let delivery: CameraDelivery
    @State private var image: CGImage?
    @State private var loaded = false

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if loaded {
                Image(systemName: "film").foregroundStyle(Palette.muted)
            } else { ProgressView().controlSize(.small) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: shot.id) {
            image = await delivery.preview(shot)
            loaded = true
        }
        .id(shot.originalOnly)
        .accessibilityHidden(true)
    }
}

/// A byte-preserving Files export. The picker owns a snapshot independent
/// of album retries and never receives a writable URL into the journal.
nonisolated struct CameraOriginalDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.image]
    let bytes: Data
    let contentType: UTType
    let name: String

    init(shot: CameraShot, bytes: Data) {
        self.bytes = bytes
        let suffix = (shot.recipe.signal.originalName as NSString).pathExtension
        contentType = UTType(filenameExtension: suffix) ?? .image
        name = "\(shot.recipe.look.id)-\(shot.position.roll)-\(shot.position.frame).\(suffix)"
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CameraPhotoError.original }
        bytes = data
        contentType = configuration.contentType
        name = configuration.file.preferredFilename ?? "original"
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

/// Every photo waiting for a decision. Only the album can tell whether an
/// interrupted save succeeded, so each entry shows what to look for there.
struct DeliveryReview: View {
    let delivery: CameraDelivery
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    // A retried photo stays listed until it is saved, or its new problem is known.
    @State private var listed: Set<UUID> = []
    @State private var confirmation: (shot: CameraShot, action: CameraDelivery.Resolution)?
    @State private var document: CameraOriginalDocument?
    @State private var exporting = false
    @State private var exportFailed = false

    private var shots: [CameraShot] {
        delivery.pending.filter { listed.contains($0.id) || delivery.issue(for: $0) != nil }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(shots) { shot in
                        entry(shot, delivery.issue(for: shot))
                            .onAppear { delivery.beginReview(shot.id) }
                            .onDisappear { delivery.endReview(shot.id) }
                    }
                }
                .padding(14)
                .frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .background(Palette.background)
            .navigationTitle("camera.reviewTitle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("negative.done") { dismiss() }.accessibilityIdentifier("camera-review-done")
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: delivery.unresolved.map(\.shot.id), initial: true) { _, ids in listed.formUnion(ids) }
        .onChange(of: shots.isEmpty && !exporting) { _, empty in if empty { dismiss() } }
        .fileExporter(isPresented: $exporting, document: document,
                      contentTypes: [document?.contentType ?? .image], defaultFilename: document?.name) { result in
            document = nil
            if case .failure = result { exportFailed = true }
        } onCancellation: {
            document = nil
        }
        .alert("camera.exportFailed", isPresented: $exportFailed) {
            Button("negative.done", role: .cancel) {}
        }
        .alert(confirmation?.action == .discard ? "camera.discardQuestion" : "camera.onlyOriginalQuestion",
               isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { choice in
            Button(choice.action == .discard ? "camera.discard" : "camera.onlyOriginal",
                   role: choice.action == .discard ? .destructive : nil) {
                Task { await delivery.resolve(choice.shot.id, action: choice.action) }
            }
            .accessibilityIdentifier("camera-confirm-recovery")
            Button("shutter.library.cancel", role: .cancel) {}
        } message: { choice in
            let key = choice.action == .discard ? "camera.discardHint" : "camera.onlyOriginalHint"
            Text(verbatim: [choice.shot.projectLabel(in: delivery.projects), choice.shot.title, AppText.key(key)].joined(separator: "\n"))
        }
    }

    private func entry(_ shot: CameraShot, _ issue: CameraDelivery.Issue?) -> some View {
        let project = shot.projectLabel(in: delivery.projects)
        return VStack(alignment: .leading, spacing: 10) {
            ShotPreview(shot: shot, delivery: delivery).frame(maxWidth: .infinity).frame(height: 210)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: shot.title).font(.headline.monospaced())
                Text(verbatim: project).font(.subheadline)
                Text(verbatim: shot.details).font(.caption.monospaced())
                Text(verbatim: shot.versions).font(.caption)
            }
            .foregroundStyle(Palette.text)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [project, shot.spoken, shot.details, shot.versions].joined(separator: ". ")))
            .accessibilityIdentifier("camera-review-shot")
            if let issue {
                let cause = delivery.failureCauses[shot.id]
                Text(LocalizedStringKey(issue == .uncertain ? "camera.verify" : issue.message(cause)))
                    .font(.subheadline).foregroundStyle(Palette.muted)
                if issue == .uncertain && cause != nil {
                    Text("camera.failure.journal").font(.caption).foregroundStyle(Palette.muted)
                }
            }
            if issue == nil {
                HStack { ProgressView(); Text("camera.saving") }
                    .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
            } else if issue == .permission {
                action("nav.settings", "gearshape", id: "camera-review-settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } else if issue == .uncertain {
                action("camera.alreadySaved", "checkmark", id: "camera-already-saved") {
                    await delivery.resolve(shot.id, action: .alreadySaved)
                }
                action("camera.resubmit", "arrow.clockwise", id: "camera-resubmit") {
                    await delivery.resolve(shot.id, action: .resubmit)
                }
            } else {
                action("camera.retry", "arrow.clockwise", id: "camera-retry-save") { await delivery.resolve(shot.id) }
            }
            if issue == .failed || issue == .permission || issue == .uncertain {
                action("camera.exportOriginal", "square.and.arrow.up", id: "camera-export-original") {
                    do {
                        let bytes = try await delivery.exportOriginal(shot)
                        document = CameraOriginalDocument(shot: shot, bytes: bytes)
                        exporting = true
                    } catch { exportFailed = true }
                }
            }
            if issue == .failed && shot.originalOnly != true {
                action("camera.onlyOriginal", "photo", id: "camera-only-original") {
                    confirmation = (shot, .originalOnly)
                }
            }
            if issue == .failed || issue == .permission {
                action("camera.discard", "trash", id: "camera-discard") {
                    confirmation = (shot, .discard)
                }
                .foregroundStyle(.red)
            }
        }
        .padding(12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).stroke(Palette.line) }
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, id: String,
                        perform: @escaping () async -> Void) -> some View {
        Button { Task { await perform() } } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Palette.controlSurface, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
#endif

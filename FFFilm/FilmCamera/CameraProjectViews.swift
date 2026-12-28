#if os(iOS)
import SwiftUI

/// Every project, with the one receiving new photos marked. Choosing another
/// changes where the next photo goes and which counts the camera continues,
/// so the list says so before the choice and confirms it afterwards.
struct CameraProjectList: View {
    let delivery: CameraDelivery
    @State private var switching: UUID?
    @State private var failed = false
    @State private var creating = false
    @State private var deleting: CameraProject?
    @State private var deletionFailure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(delivery.projects) { project in
                    row(project)
                        .buttonStyle(.borderless)
                        .listRowBackground(Palette.surface)
                        // Deleting lies behind a swipe to the left, out of reach of
                        // a tap meant for choosing. A full swipe never deletes, and
                        // the confirmation still follows.
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if delivery.canChangeProject {
                                // Not the destructive role: the list would start
                                // removing the row before the confirmation.
                                Button {
                                    if delivery.pending.contains(where: { $0.albumProjectID == project.id }) {
                                        deletionFailure = "camera.album.deletePending"
                                    } else {
                                        deleting = project
                                    }
                                } label: {
                                    Label("camera.album.deleteProject", systemImage: "trash")
                                }
                                .tint(.red)
                                .accessibilityLabel(Text(verbatim: String(format: AppText.key("camera.album.deleteNamed"),
                                                                          project.albumTitle)))
                                .accessibilityIdentifier("camera-album-delete-project")
                            }
                        }
                }
            } footer: {
                Text("camera.album.projectsFooter")
            }
            Section {
                Button { creating = true } label: {
                    Label("camera.album.newProject", systemImage: "plus").frame(minHeight: 44)
                }
                .disabled(!delivery.canChangeProject || switching != nil)
                .accessibilityIdentifier("camera-album-list-new-project")
                .listRowBackground(Palette.surface)
            } footer: {
                if delivery.reserving || delivery.waitingForStorage { Text("camera.album.locked") }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.background)
        .navigationTitle("camera.album.projects")
        .navigationBarTitleDisplayMode(.inline)
        // Back in the album, which already shows the new project.
        .cameraProjectCreation(isPresented: $creating, delivery: delivery) { dismiss() }
        .alert("camera.album.switchFailed", isPresented: $failed) {
            Button("negative.done", role: .cancel) {}
        } message: {
            Text("camera.album.unavailableHint")
        }
        .alert("camera.album.deleteProject", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { project in
            Button("camera.album.deleteProject", role: .destructive) {
                Task {
                    do { try await delivery.deleteProject(project.id) }
                    catch CameraPhotoError.projectHasPendingPhotos { deletionFailure = "camera.album.deletePending" }
                    catch { deletionFailure = "camera.album.unavailableHint" }
                }
            }
            .accessibilityIdentifier("camera-album-confirm-delete-project")
            Button("shutter.library.cancel", role: .cancel) {}
        } message: { project in
            Text(verbatim: deletionMessage(project))
        }
        .alert("camera.album.deleteFailed", isPresented: Binding(
            get: { deletionFailure != nil }, set: { if !$0 { deletionFailure = nil } }
        ), presenting: deletionFailure) { _ in
            Button("negative.done", role: .cancel) {}
        } message: { key in Text(LocalizedStringKey(key)) }
        .tint(Palette.text)
        .preferredColorScheme(.dark)
        .accessibilityIdentifier("camera-album-projects")
    }

    private func row(_ project: CameraProject) -> some View {
        let current = project.id == delivery.currentProject.id
        return Button { select(project) } label: {
            HStack(spacing: 12) {
                Image(systemName: current ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(current ? Palette.text : Palette.mutedDeep)
                    .accessibilityHidden(true)
                Text(verbatim: project.albumTitle)
                    .font(.body.weight(current ? .semibold : .regular))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if switching == project.id {
                    ProgressView()
                } else if current {
                    // Not colour alone: the badge names the state in words.
                    Text("camera.album.current")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.background)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Palette.text, in: Capsule())
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .foregroundStyle(Palette.text)
        // The current project stays at full strength; it only leads back.
        .disabled(!current && (switching != nil || !delivery.canChangeProject))
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityHint(current ? Text(verbatim: "") : Text("camera.album.switchHint"))
        .accessibilityIdentifier("camera-album-project-row")
    }

    private func deletionMessage(_ project: CameraProject) -> String {
        let message = String(format: AppText.key("camera.album.deleteHint"), project.albumTitle)
        guard project.id == delivery.currentProject.id else { return message }
        if let next = delivery.projects.first(where: { $0.id != project.id }) {
            return message + "\n\n" + String(format: AppText.key("camera.album.deleteNext"), next.albumTitle)
        }
        return message + "\n\n" + AppText.key("camera.album.deleteLast")
    }

    private func select(_ project: CameraProject) {
        guard project.id != delivery.currentProject.id else {
            dismiss()
            return
        }
        switching = project.id
        Task {
            defer { switching = nil }
            do {
                try await delivery.selectProject(project.id)
                CameraProjectFeedback.announce(project.albumTitle)
                dismiss()
            } catch {
                failed = true
            }
        }
    }
}

enum CameraProjectFeedback {
    /// The album changes in place, so VoiceOver hears where new photos now go.
    static func announce(_ title: String) {
        AccessibilityNotification.Announcement(CameraAlbumText.switched(to: title)).post()
    }
}

extension View {
    /// Asks for a name and creates a project, which then receives new photos.
    func cameraProjectCreation(isPresented: Binding<Bool>, delivery: CameraDelivery,
                               created: @escaping () -> Void = {}) -> some View {
        modifier(CameraProjectCreation(isPresented: isPresented, delivery: delivery, created: created))
    }
}

private struct CameraProjectCreation: ViewModifier {
    @Binding var isPresented: Bool
    let delivery: CameraDelivery
    let created: () -> Void
    @State private var name = ""
    @State private var failed = false

    private static let limit = 40
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    func body(content: Content) -> some View {
        content
            .alert("camera.album.newProject", isPresented: $isPresented) {
                TextField("camera.album.projectName", text: $name)
                    .accessibilityIdentifier("camera-album-project-name")
                Button("shutter.library.cancel", role: .cancel) {}
                Button("camera.album.create") { create() }
                    .disabled(trimmed.isEmpty)
                    .accessibilityIdentifier("camera-album-create")
            } message: {
                Text("camera.album.newProjectHint")
            }
            .alert("camera.album.createFailed", isPresented: $failed) {
                Button("negative.done", role: .cancel) {}
            } message: {
                Text("camera.album.unavailableHint")
            }
            .onChange(of: isPresented) { _, presented in
                if presented { name = "" }
            }
            .cameraLaunchBarrier(while: isPresented)
            .onChange(of: name) { _, text in
                if text.count > Self.limit { name = String(text.prefix(Self.limit)) }
            }
    }

    private func create() {
        let title = trimmed
        guard !title.isEmpty, delivery.canChangeProject else { return }
        Task {
            do {
                try await delivery.createProject(named: title)
                CameraProjectFeedback.announce(title)
                created()
            } catch {
                failed = true
            }
        }
    }
}
#endif

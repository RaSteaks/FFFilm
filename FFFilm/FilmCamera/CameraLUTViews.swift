#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct CameraLUTSettings: View {
    let library: CameraLUTLibrary
    @State private var importing = false
    @State private var loading = false
    @State private var editing: CameraLUT?
    @State private var deleting: CameraLUT?
    @State private var failure: LocalizedStringKey?

    var body: some View {
        List {
            Section {
                Button {
                    #if DEBUG && targetEnvironment(simulator)
                    if let file = CameraFixtureLibrary.current?.lutFile {
                        importFile(file)
                        return
                    }
                    #endif
                    importing = true
                } label: {
                    HStack {
                        Label("camera.lut.import", systemImage: "square.and.arrow.down")
                        if loading { Spacer(); ProgressView() }
                    }
                }
                .disabled(loading)
                .accessibilityIdentifier("camera-lut-import")
            } footer: {
                Text("camera.lut.hint")
            }
            Section("camera.lut.filter") {
                choice(nil)
                ForEach(library.items) { item in
                    HStack(spacing: 10) {
                        choice(item)
                        Menu {
                            Button("camera.lut.rename", systemImage: "pencil") { editing = item }
                            Button("camera.lut.delete", systemImage: "trash", role: .destructive) { deleting = item }
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(Text(verbatim: item.name))
                        .accessibilityIdentifier("camera-lut-actions-" + item.id.uuidString)
                    }
                }
            }
        }
        .navigationTitle("camera.lut.title")
        .navigationBarTitleDisplayMode(.inline)
        .tint(Palette.text)
        .preferredColorScheme(.dark)
        // Providers do not all assign a stable type to .cube files. Check the
        // extension and the actual contents before presenting the naming sheet.
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { importFile($0) }
        .sheet(item: $editing) { item in
            CameraLUTName(library: library, item: item)
                .presentationDetents(item.pixels == nil ? [.medium, .large] : [.large])
        }
        // Keep the same barrier from the Files handoff through the naming decision.
        .cameraLaunchBarrier(while: importing || loading || editing != nil || deleting != nil || failure != nil)
        .alert("camera.lut.delete", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { item in
            Button("camera.lut.delete", role: .destructive) {
                do { try library.remove(item) }
                catch { failure = "camera.lut.failed" }
            }
            Button("shutter.library.cancel", role: .cancel) {}
        } message: { item in
            Text(verbatim: item.name + "\n" + AppText.key("camera.lut.deleteHint"))
        }
        .alert(failure ?? "camera.lut.failed", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("negative.done", role: .cancel) {} }
    }

    private func importFile(_ result: Result<URL, Error>) {
        loading = true
        Task {
            defer { loading = false }
            do { editing = try await CameraLUT.read(result.get()) }
            catch CameraLUT.Failure.format { failure = "camera.lut.invalid" }
            catch let error as CocoaError where error.code == .userCancelled { return }
            catch { failure = "camera.lut.failed" }
        }
    }

    private func choice(_ item: CameraLUT?) -> some View {
        let selected = library.selected?.id == item?.id
        return Button {
            do { try library.select(item) }
            catch { failure = "camera.lut.failed" }
        } label: {
            HStack {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item?.name ?? AppText.key("camera.lut.none"))
                    if let item {
                        if let conversion = item.conversion {
                            Text(verbatim: conversion.label).font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("camera.lut.legacy").font(.caption)
                        }
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer()
                if let item {
                    Text(verbatim: "\(item.side)³").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(item?.isLegacy == true)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("camera-lut-" + (item?.id.uuidString ?? "none"))
    }
}

private struct CameraLUTName: View {
    let library: CameraLUTLibrary
    let item: CameraLUT
    @State private var draft: String
    @State private var input: CameraLUT.Input?
    @State private var output: CameraLUT.Output?
    @State private var failed = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    // Only a new import carries nodes. Renaming a saved descriptor cannot
    // change how the table's input and output are interpreted.
    private var importing: Bool { item.pixels != nil }

    private var conversion: CameraLUT.Conversion? {
        guard let input, let output else { return nil }
        return .init(input: input, output: output)
    }

    init(library: CameraLUTLibrary, item: CameraLUT) {
        self.library = library
        self.item = item
        _draft = State(initialValue: item.pixels == nil ? item.name : "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if importing {
                        LabeledContent("camera.lut.file", value: item.name + ".cube")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    TextField("camera.lut.name", text: $draft)
                        .focused($focused)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("camera-lut-name")
                } footer: { Text("camera.lut.nameHint") }
                // A .cube domain only describes numbers. Neither the filename
                // nor the table can decide how the photographer authored it.
                if importing {
                    Section {
                        Picker("camera.lut.input", selection: $input) {
                            Text("camera.lut.choose").tag(CameraLUT.Input?.none)
                            ForEach(CameraLUT.Input.allCases, id: \.self) { value in
                                Text(verbatim: value.label).tag(Optional(value))
                            }
                        }
                        .accessibilityIdentifier("camera-lut-input")
                        Picker("camera.lut.output", selection: $output) {
                            Text("camera.lut.choose").tag(CameraLUT.Output?.none)
                            ForEach(CameraLUT.Output.allCases, id: \.self) { value in
                                Text(verbatim: value.label).tag(Optional(value))
                            }
                        }
                        .accessibilityIdentifier("camera-lut-output")
                    } footer: { Text("camera.lut.profileHint") }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(LocalizedStringKey(importing ? "camera.lut.import" : "camera.lut.name"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("shutter.library.cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("action.apply") {
                        do {
                            try library.save(item, name: draft, conversion: conversion)
                            dismiss()
                        } catch { failed = true }
                    }
                    .disabled((importing && conversion == nil) || library.validName(draft, except: item.id) == nil)
                    .accessibilityIdentifier("camera-lut-save")
                }
            }
        }
        .onAppear { focused = !importing }
        .alert("camera.lut.failed", isPresented: $failed) { Button("negative.done", role: .cancel) {} }
    }
}
#endif

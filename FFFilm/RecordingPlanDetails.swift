import SwiftUI

struct RecordingPlanDetails: View {
    @Bindable var store: CalculatorStore
    @AppStorage(StorageUnit.preferenceKey) private var unit: StorageUnit = .decimal
    @FocusState private var focusedCapacity: String?

    var body: some View {
        let result = store.calculation
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("plan.cards", value: "\(result.requiredCards) × \(result.media.label)")
                .accessibilityIdentifier("plan-cards")
            Text("\(AppText.key("result.cardDuration")) · \(DisplayFormat.cardRuntime(result.captureRuntimeHours))")
                .font(.caption)
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    Stepper(value: $store.backupCopies, in: 1...8) { LabeledContent("plan.copies", value: "\(store.backupCopies)") }
                    Stepper(value: $store.reservePercent, in: 0...50, step: 5) { LabeledContent("plan.reserve", value: "\(store.reservePercent)%") }
                    capacityField("plan.proxy", text: $store.proxyDraft, prompt: "0", id: "plan-proxy")
                    capacityField("plan.free", text: $store.destinationFreeDraft, prompt: "GB", id: "plan-free")
                    if let required = store.destinationRequiredGb {
                        LabeledContent("plan.destination", value: DisplayFormat.compactStorage(required, unit: unit))
                            .accessibilityIdentifier("plan-destination")
                        LabeledContent("plan.allCopies", value: DisplayFormat.compactStorage(required * Double(store.backupCopies), unit: unit))
                            .accessibilityIdentifier("plan-all-copies")
                        if let warning = store.destinationWarning(requiredGb: required, unit: unit) {
                            Label(warning, systemImage: "exclamationmark.triangle")
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("plan-insufficient")
                        }
                    }
                    if let hde = result.hdeEstimateGb {
                        LabeledContent("plan.hde", value: "≈ " + DisplayFormat.compactStorage(hde, unit: unit))
                    }
                }.padding(.vertical, 6)
            } label: {
                Text("plan.backup")
                    .frame(minHeight: Layout.controlHeight, alignment: .leading)
                    .accessibilityIdentifier("plan-backup")
            }
            // A collapsed disclosure must still explain why Add and Copy are unavailable.
            if store.destinationRequiredGb == nil {
                Label("plan.invalidSpace", systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan-invalid-space")
            }
        }.font(.callout)
    }

    private func capacityField(_ title: LocalizedStringKey, text: Binding<String>, prompt: String, id: String) -> some View {
        // Expose the field's own hit region. LabeledContent combines the entire
        // row, whose center can land on the label on a narrow phone.
        HStack(spacing: 8) {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            #if os(iOS)
            // Keep the action beside the active field, including with a
            // hardware keyboard where no accessory bar is laid out.
            if focusedCapacity == id {
                Button { focusedCapacity = nil } label: {
                    Label("nav.done", systemImage: "keyboard.chevron.compact.down")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("plan-done")
            }
            #endif
            TextField(title, text: text, prompt: Text(verbatim: prompt))
                .numericKeyboard()
                .focused($focusedCapacity, equals: id)
                .onSubmit { focusedCapacity = nil }
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(minWidth: 88, maxWidth: 124, minHeight: Layout.controlHeight)
                .accessibilityLabel(Text(title))
                .accessibilityIdentifier(id)
        }
    }
}

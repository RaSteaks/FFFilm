import SwiftUI

struct SummaryEditSheet: View {
    let summary: RecordingSummary
    let entry: SummaryEntry?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var durationDraft: String?
    @FocusState private var durationFocused: Bool
    @State private var date = Date.now

    init(summary: RecordingSummary, entry: SummaryEntry?) {
        self.summary = summary; self.entry = entry
        _name = State(initialValue: entry.map { $0.rig ?? "" } ?? summary.activeDay.project)
    }

    var body: some View {
        // Only parse an actual edit. Changing a rig name must preserve the
        // exact stored hours, including a full card lasting more than a day.
        let hours = if let durationDraft {
            CalculatorStore.recordingHours(from: durationDraft)
        } else {
            entry?.settings.shootHours
        }
        NavigationStack {
            Form {
                TextField(entry == nil ? "summary.project" : "summary.rig", text: $name)
                if let entry {
                    if entry.cardAllocation != true {
                        // NumberFormatStyle can accept only the leading "1" of
                        // "1:30:00". Validate the entire draft before applying.
                        VStack(alignment: .leading, spacing: 6) {
                            Text("summary.hours").font(.caption).foregroundStyle(.secondary)
                            HStack {
                                TextField("duration.inputFormat", text: Binding(
                                    get: { durationDraft ?? DisplayFormat.plannedDuration(entry.settings.shootHours) },
                                    set: { durationDraft = $0 }
                                ))
                                .labelsHidden()
                                .monospacedDigit()
                                .numericKeyboard(allowsTimeExpression: true)
                                .focused($durationFocused)
                                .accessibilityLabel(Text("field.duration"))
                                .accessibilityIdentifier("summary-duration")
                                Button {
                                    durationDraft = ""
                                    durationFocused = true
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .frame(minWidth: Layout.controlHeight, minHeight: Layout.controlHeight)
                                }
                                .buttonStyle(.borderless)
                                .disabled(durationDraft == "")
                                .accessibilityLabel(Text("duration.clear"))
                                .accessibilityIdentifier("summary-clear-duration")
                            }
                            if hours == nil {
                                Label("duration.invalid", systemImage: "exclamationmark.circle")
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("summary-duration-error")
                            }
                        }
                    }
                } else {
                    DatePicker("summary.day", selection: $date, displayedComponents: .date)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(entry == nil ? "summary.newDay" : "summary.edit")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("shutter.library.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("action.apply") {
                        if let entry {
                            guard let hours else { return }
                            summary.edit(entry.id, rig: name, hours: hours)
                        } else {
                            summary.newDay(project: name, date: date)
                        }
                        dismiss()
                    }
                    .disabled(entry != nil && hours == nil)
                    .accessibilityIdentifier("summary-edit-apply")
                }
            }
        }.frame(minWidth: 300, minHeight: 220)
    }
}

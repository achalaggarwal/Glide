import SwiftUI

struct DictationSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: DictationSettings
    let save: (DictationSettings) -> Void

    init(settings: DictationSettings, save: @escaping (DictationSettings) -> Void) {
        _draft = State(initialValue: settings)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("TinyASR Settings").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 12) {
                GridRow {
                    Text("Capitalization")
                    Picker("Capitalization", selection: $draft.capitalization) {
                        ForEach(DictationSettings.Capitalization.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Punctuation")
                    Picker("Punctuation", selection: $draft.punctuation) {
                        ForEach(DictationSettings.Punctuation.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Color.clear.frame(width: 0, height: 0)
                    Toggle("Add a space after pasting", isOn: $draft.trailingSpace)
                }
            }
            Text(verbatim: draft.formatted("Hello, I’m on my way..."))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Preview")
                .accessibilityValue(draft.formatted("Hello, I’m on my way..."))
            VStack(alignment: .leading, spacing: 6) {
                Text("Keywords").fontWeight(.medium)
                TextField("Names and phrases, separated by commas", text: $draft.keywords, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(4...6)
                    .autocorrectionDisabled()
                if let error = draft.keywordError {
                    Text(error).foregroundStyle(.red)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    save(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.keywordError != nil)
            }
        }
        .padding(22)
        .frame(width: 390)
    }
}

import SwiftUI

/// Confirmation of the real job: how many videos, how much space, quality, what to do with the originals and,
/// right below the choice, every warning (iCloud storage full, Shared Library, text typed in Photos).
struct CompressSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var presetName: LocalizedStringKey {
        switch model.settings.preset {
        case .maximum: return "Maximum"
        case .balanced: return "Balanced"
        case .maxSavings: return "Maximum savings"
        }
    }

    var body: some View {
        let s = model.summary
        let count = s?.eligibleCount ?? 0
        VStack(alignment: .leading, spacing: 14) {
            Text("Compress \(count) videos?").font(.title2.bold())
            if let s {
                Text("\(s.eligibleBytes.bytes) → about \((s.eligibleBytes - s.estimatedSavings).bytes) · \(Text(presetName)) quality")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("After verification, the originals:").font(.headline)
                Picker("Originals", selection: $model.settings.deleteMode) {
                    Text("Delete automatically after verification").tag(DeleteMode.automatic)
                    Text("Collect them in an album, I'll delete them myself").tag(DeleteMode.manualReview)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
            SpaceWarning()
            SafetyWarnings(expanded: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .glassButton()
                Button("Compress") {
                    dismiss()
                    Task { await model.startAll() }
                }
                .glassButton(prominent: true)
                .disabled(!model.canStart || count == 0)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

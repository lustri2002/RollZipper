import SwiftUI

/// Conferma del lavoro definitivo: quanti video, quanto spazio, qualità, cosa fare degli originali e,
/// subito sotto la scelta, tutti gli avvisi (spazio iCloud pieno, Libreria condivisa, testi scritti in Foto).
struct CompressSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var presetName: LocalizedStringKey {
        switch model.settings.preset {
        case .maximum: return "Massima"
        case .balanced: return "Bilanciata"
        case .maxSavings: return "Massimo risparmio"
        }
    }

    var body: some View {
        let s = model.summary
        let count = s?.eligibleCount ?? 0
        VStack(alignment: .leading, spacing: 14) {
            Text("Comprimere \(count) video?").font(.title2.bold())
            if let s {
                Text("\(s.eligibleBytes.bytes) → circa \((s.eligibleBytes - s.estimatedSavings).bytes) · qualità \(Text(presetName))")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Dopo la verifica, gli originali:").font(.headline)
                Picker("Originali", selection: $model.settings.deleteMode) {
                    Text("Elimina automaticamente dopo la verifica").tag(DeleteMode.automatic)
                    Text("Raccogli in un album, li elimino io").tag(DeleteMode.manualReview)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
            SpaceWarning()
            SafetyWarnings(expanded: true)
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .glassButton()
                Button("Comprimi") {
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

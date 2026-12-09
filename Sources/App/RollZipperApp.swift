import Photos
import SwiftUI

@main
struct RollZipperApp: App {
    @StateObject private var model = AppModel()

    init() {
        // prima di tutto il resto: le preferenze salvate quando l'app si chiamava OSxPhotoCompressor
        LegacyName.migrateDefaults()
    }

    var body: some Scene {
        // una sola finestra: due finestre potrebbero avviare analisi e lavori in parallelo
        Window("RollZipper", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 600)
                .task { if case .scanning = model.phase { await model.scan() } }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .help) {
                Button("Copia rapporto diagnostico") { Task { await model.copyDiagnostics() } }
                Button("Segnala un problema…") { NSWorkspace.shared.open(AppInfo.newIssueURL) }
            }
        }

        // confronto originale/copia di un video della prova (una finestra per video)
        WindowGroup("Confronto", id: "compare", for: String.self) { $id in
            if let id {
                CompareView(jobId: id).environmentObject(model)
            }
        }
        .windowResizability(.contentMinSize)

        // Impostazioni (⌘,) raggiungibili anche senza accesso a Foto
        Settings {
            Form { UpdateToggle() }
                .padding(20)
                .frame(width: 460)
        }
    }
}

struct UpdateToggle: View {
    @AppStorage(UpdateChecker.enabledKey) private var enabled = true
    var body: some View {
        Toggle("Controlla gli aggiornamenti all'avvio (unica connessione di rete: una richiesta senza cookie né identificativi a GitHub, che vede l'indirizzo IP)",
               isOn: $enabled)
            .font(.footnote)
    }
}

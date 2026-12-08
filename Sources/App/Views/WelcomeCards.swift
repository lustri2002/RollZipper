import SwiftUI

// Schermate che vengono prima della libreria: una scheda di vetro centrata, con l'icona dell'app.

private struct WelcomeCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 96, height: 96)
                content()
            }
            .padding(36)
            .frame(maxWidth: 560)
            .glassSurface(cornerRadius: 28)
            .padding(40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PermissionCard: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        WelcomeCard {
            Text("Libera spazio su iCloud comprimendo i tuoi video").font(.title.bold()).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 8) {
                Label("Data, ora, fuso orario, posizione e album restano identici.", systemImage: "checkmark.seal")
                Label("Tutto avviene sul tuo Mac: nessun video lascia il computer.", systemImage: "lock.shield")
                Label("Gli originali vanno in \"Eliminati di recente\" solo dopo la verifica.", systemImage: "arrow.uturn.backward.circle")
            }
            .font(.callout)
            Button("Consenti l'accesso a Foto") { Task { await model.requestAccess() } }
                .glassButton(prominent: true).controlSize(.large)
            Text("Scegli \"Accesso completo\": serve per leggere gli originali e sostituirli.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct DeniedCard: View {
    var body: some View {
        WelcomeCard {
            Text("Serve l'accesso completo a Foto").font(.title2.bold())
            Text("Apri Impostazioni di Sistema → Privacy e sicurezza → Foto e imposta OSxPhotoCompressor su \"Accesso completo\", poi riapri l'app.")
                .multilineTextAlignment(.center)
            Button("Apri Impostazioni") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
            }
            .glassButton(prominent: true)
        }
    }
}

struct FirstScanCard: View {
    let progress: Double
    var body: some View {
        WelcomeCard {
            ProgressView(value: progress).tint(Palette.gold).frame(width: 320)
            Text("Analisi della libreria… \(Int(progress * 100)) %").foregroundStyle(.secondary)
        }
    }
}

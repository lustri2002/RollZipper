import Photos
import SwiftUI

/// App principale (MVP, SPEC fase 1). Per ora solo lo scheletro: permessi + conteggio libreria.
@main
struct OSxPhotoCompressorApp: App {
    var body: some Scene {
        WindowGroup("OSxPhotoCompressor") {
            ContentView()
                .frame(minWidth: 520, minHeight: 360)
        }
    }
}

struct ContentView: View {
    @State private var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var videoCount: Int?

    var body: some View {
        VStack(spacing: 16) {
            Text("OSxPhotoCompressor").font(.largeTitle.bold())
            Text("Comprimi i video della libreria Foto, conservando data, ora e posizione.")
                .foregroundStyle(.secondary)
            switch status {
            case .authorized:
                if let videoCount {
                    Text("\(videoCount) video nella libreria").font(.title2)
                } else {
                    ProgressView()
                }
            case .notDetermined:
                Button("Consenti l'accesso a Foto") {
                    Task {
                        status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                        refresh()
                    }
                }
                .buttonStyle(.borderedProminent)
            default:
                Text("Serve l'accesso completo a Foto: Impostazioni di Sistema → Privacy e sicurezza → Foto.")
                    .multilineTextAlignment(.center)
            }
        }
        .padding(32)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        guard status == .authorized else { return }
        videoCount = PHAsset.fetchAssets(with: .video, options: nil).count
    }
}

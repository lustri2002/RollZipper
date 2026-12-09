import Photos
import SwiftUI

@main
struct RollZipperApp: App {
    @StateObject private var model = AppModel()

    init() {
        // before anything else: the preferences saved when the app was called OSxPhotoCompressor
        LegacyName.migrateDefaults()
    }

    var body: some Scene {
        // a single window: two windows could start analyses and jobs in parallel
        Window("RollZipper", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 600)
                .task { if case .scanning = model.phase { await model.scan() } }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .help) {
                Button("Copy Diagnostic Report") { Task { await model.copyDiagnostics() } }
                Button("Report a Problem…") { NSWorkspace.shared.open(AppInfo.newIssueURL) }
            }
        }

        // original/copy comparison of a test video (one window per video)
        WindowGroup("Comparison", id: "compare", for: String.self) { $id in
            if let id {
                CompareView(jobId: id).environmentObject(model)
            }
        }
        .windowResizability(.contentMinSize)

        // Settings (⌘,) reachable even without access to Photos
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
        Toggle("Check for updates at launch (the only network connection: a request to GitHub without cookies or identifiers; GitHub sees your IP address)",
               isOn: $enabled)
            .font(.footnote)
    }
}

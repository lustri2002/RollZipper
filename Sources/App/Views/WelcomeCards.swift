import SwiftUI

// Screens that come before the library: a centred glass card, with the app icon.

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
            Text("Free up iCloud space by compressing photos and videos").font(.title.bold()).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 8) {
                Label("Choose which photos and videos to compress.", systemImage: "checkmark.seal")
                Label("The analysis reads file details without downloading originals.", systemImage: "lock.shield")
                Label("Originals go to \"Recently Deleted\" only after verification.", systemImage: "arrow.uturn.backward.circle")
            }
            .font(.callout)
            Button("Allow Access to Photos") { Task { await model.requestAccess() } }
                .glassButton(prominent: true).controlSize(.large)
            Text("Choose \"Full Access\": it's needed to read the originals and replace them.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct DeniedCard: View {
    var body: some View {
        WelcomeCard {
            Text("Full access to Photos is required").font(.title2.bold())
            Text("Open System Settings → Privacy & Security → Photos, set RollZipper to \"Full Access\", then reopen the app.")
                .multilineTextAlignment(.center)
            Button("Open Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
            }
            .glassButton(prominent: true)
        }
    }
}

struct FirstScanCard: View {
    let stage: AppModel.ScanStage
    var body: some View {
        WelcomeCard {
            Text("Analyzing the library").font(.title2.bold())
            LibraryScanStatus(stage: stage, progressWidth: 200)
        }
    }
}

struct LibraryScanStatus: View {
    @EnvironmentObject private var model: AppModel
    let stage: AppModel.ScanStage
    let progressWidth: CGFloat

    private var progress: Double {
        switch stage {
        case .videos(let progress): progress
        case .photos: model.photoScanProgress ?? 0
        }
    }

    private var title: LocalizedStringKey {
        switch stage {
        case .videos: "Analyzing videos…"
        case .photos: "Analyzing JPEG and PNG photos…"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(Palette.gold)
                .frame(width: progressWidth)
                .accessibilityLabel(title)
            Text(title)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityHidden(true)
        }
    }
}

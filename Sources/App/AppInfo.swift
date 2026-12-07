import AppKit
import Foundation
import OSLog

/// Informazioni sul progetto e controllo degli aggiornamenti (SPEC §9).
enum AppInfo {
    static let repository = "lustri2002/OSxPhotoCompressor"
    static var repositoryURL: URL { URL(string: "https://github.com/\(repository)")! }
    static var newIssueURL: URL { URL(string: "https://github.com/\(repository)/issues/new/choose")! }

    static var version: String {
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(release) (\(b))"
    }
    /// Versione completa, con l'eventuale pre-release (es. 0.2.0-beta.1).
    static var release: String {
        Bundle.main.object(forInfoDictionaryKey: "OSXPCRelease") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}

/// Controlla all'avvio se su GitHub c'è una versione più recente (anche pre-release, durante la beta).
/// È l'unica connessione di rete dell'app: una richiesta senza cookie né identificativi all'API pubblica di
/// GitHub (che vede comunque l'indirizzo IP), disattivabile. Qualunque errore equivale a "nessun avviso".
enum UpdateChecker {
    static let enabledKey = "checkForUpdates"
    private static let log = Logger(subsystem: "OSxPhotoCompressor", category: "updates")

    struct Release: Decodable { let tag_name: String; let html_url: String; let draft: Bool }

    static func latest() async -> (version: String, url: URL)? {
        // al primo avvio nessuna richiesta: l'utente vede prima l'opzione (Impostazioni, ⌘,)
        guard let enabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool else {
            UserDefaults.standard.set(true, forKey: enabledKey)
            return nil
        }
        guard enabled else { return nil }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(AppInfo.repository)/releases?per_page=10")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("OSxPhotoCompressor", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10
        req.httpShouldHandleCookies = false
        let session = URLSession(configuration: .ephemeral)   // niente cookie, cache o credenziali
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        do {
            let (d, resp) = try await session.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { log.notice("controllo aggiornamenti: HTTP \(status)"); return nil }
            data = d
        } catch {
            log.notice("controllo aggiornamenti non riuscito: \((error as NSError).domain) \((error as NSError).code)")
            return nil
        }
        guard let list = try? JSONDecoder().decode([Release].self, from: data),
              let newest = list.filter({ !$0.draft && ReleaseVersion.isValid($0.tag_name) }).max(by: { ReleaseVersion.isOlder($0.tag_name, than: $1.tag_name) }),
              ReleaseVersion.isOlder(AppInfo.release, than: newest.tag_name),
              let url = URL(string: newest.html_url)
        else { return nil }
        return (newest.tag_name, url)
    }
}

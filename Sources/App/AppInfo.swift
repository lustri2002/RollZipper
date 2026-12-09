import AppKit
import Foundation
import OSLog

/// Project information and update check (SPEC §9).
enum AppInfo {
    static let repository = "lustri2002/RollZipper"
    static var repositoryURL: URL { URL(string: "https://github.com/\(repository)")! }
    static var newIssueURL: URL { URL(string: "https://github.com/\(repository)/issues/new/choose")! }

    static var version: String {
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(release) (\(b))"
    }
    /// Full version, with the optional pre-release suffix (e.g. 0.2.0-beta.1).
    static var release: String {
        Bundle.main.object(forInfoDictionaryKey: "RollZipperRelease") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}

/// Checks at launch whether GitHub has a newer version (pre-releases too, during the beta).
/// It is the app's only network connection: a request without cookies or identifiers to GitHub's public API
/// (which still sees the IP address), and it can be turned off. Any error means "no notice".
enum UpdateChecker {
    static let enabledKey = "checkForUpdates"
    private static let log = Logger(subsystem: "RollZipper", category: "updates")

    struct Release: Decodable { let tag_name: String; let html_url: String; let draft: Bool }

    static func latest() async -> (version: String, url: URL)? {
        // no request on first launch: the user sees the option first (Settings, ⌘,)
        guard let enabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool else {
            UserDefaults.standard.set(true, forKey: enabledKey)
            return nil
        }
        guard enabled else { return nil }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(AppInfo.repository)/releases?per_page=10")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("RollZipper", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10
        req.httpShouldHandleCookies = false
        let session = URLSession(configuration: .ephemeral)   // no cookies, cache or credentials
        defer { session.finishTasksAndInvalidate() }
        let data: Data
        do {
            let (d, resp) = try await session.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { log.notice("controllo aggiornamenti: HTTP \(status)"); return nil }
            data = d
        } catch {
            log.notice("update check failed: \((error as NSError).domain) \((error as NSError).code)")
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

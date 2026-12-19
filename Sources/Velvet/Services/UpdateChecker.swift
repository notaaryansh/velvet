import Foundation
import Observation

/// Checks GitHub's latest release once per launch (and at most once a day
/// across relaunches) and exposes the newer version when there is one.
/// No telemetry: the only request is an anonymous GET to the public
/// releases API, the same call a browser makes on the releases page.
@MainActor
@Observable
final class UpdateChecker {
    static let shared = UpdateChecker()

    /// Newer version available ("0.2.0"), or nil.
    private(set) var available: String?
    var downloadURL: URL {
        URL(string: "https://github.com/notaaryansh/velvet/releases/latest/download/Velvet.dmg")!
    }

    private static let lastCheckKey = "velvet.lastUpdateCheck"
    private static let dismissedKey = "velvet.dismissedUpdate"

    private init() {}

    func checkOnLaunch() {
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        guard Date().timeIntervalSince1970 - last > 60 * 60 * 20 else { return }
        Task { await check() }
    }

    func dismiss() {
        if let available {
            UserDefaults.standard.set(available, forKey: Self.dismissedKey)
        }
        available = nil
    }

    private func check() async {
        guard let url = URL(string: "https://api.github.com/repos/notaaryansh/velvet/releases/latest"),
              let (data, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String
        else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)

        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        guard Self.isNewer(latest, than: current),
              UserDefaults.standard.string(forKey: Self.dismissedKey) != latest
        else { return }
        available = latest
    }

    /// Numeric dotted-version comparison; non-numeric parts compare as 0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let av = a.split(separator: ".").map { Int($0) ?? 0 }
        let bv = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(av.count, bv.count) {
            let x = i < av.count ? av[i] : 0
            let y = i < bv.count ? bv[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

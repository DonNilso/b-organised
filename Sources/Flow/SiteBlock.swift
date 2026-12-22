import AppKit

/// Blocks distracting websites while a focus session runs, in every browser: the
/// listed domains and their www. go to 0.0.0.0 in /etc/hosts. A small root helper does the writing
/// (Resources/siteblock/siteblock.sh, installed once from Settings with an admin password); it only adds or
/// removes its own tagged lines. The block is a lease: the app renews it every 15 minutes while focusing,
/// and a LaunchDaemon lifts it once it runs out, so a crash or quit never leaves sites blocked for long.
@MainActor
enum SiteBlock {
    static let helper = "/Library/PrivilegedHelperTools/app.borganised.siteblock"
    static let sudoers = "/etc/sudoers.d/borganised-siteblock"
    static let defaultSites = ["youtube.com", "instagram.com", "tiktok.com", "x.com", "reddit.com", "facebook.com"]
    /// How long one block lasts without being renewed.
    static let leaseMinutes = 45
    private static let renewEvery: TimeInterval = 15 * 60
    private static var timer: Timer?
    /// Helper runs go one after another, so "on" and "off" never overtake each other.
    private static let queue = DispatchQueue(label: "app.borganised.siteblock")

    static var sites: [String] {
        get { Config.defaults.stringArray(forKey: "blockedSites") ?? defaultSites }
        set { Config.defaults.set(newValue, forKey: "blockedSites"); apply() }
    }

    /// On by default once set up.
    static var enabled: Bool {
        get { Config.defaults.object(forKey: "blockSitesWhileFocusing") as? Bool ?? true }
        set { Config.defaults.set(newValue, forKey: "blockSitesWhileFocusing"); apply() }
    }

    static var installed: Bool {
        FileManager.default.fileExists(atPath: helper) && FileManager.default.fileExists(atPath: sudoers)
    }

    /// The installed helper differs from the one in this build: set up again to update it.
    static var outdated: Bool {
        guard installed, let bundled = Bundle.main.url(forResource: "siteblock", withExtension: "sh"),
              let a = try? Data(contentsOf: bundled), let b = FileManager.default.contents(atPath: helper) else { return false }
        return a != b
    }

    /// Adds a site from what was typed or pasted ("https://www.YouTube.com/watch?v=…" → "youtube.com").
    /// Returns false if it isn't a domain.
    @discardableResult static func add(_ input: String) -> Bool {
        guard let d = SiteName.normalize(input) else { return false }
        if !sites.contains(d) { sites.append(d) }
        return true
    }

    static func remove(_ site: String) { sites.removeAll { $0 == site } }

    /// Block while a focus session runs (and blocking is on), unblock otherwise. Called when focus starts
    /// or stops, at launch (which also clears a block left by a crash), at quit and when the list changes.
    static func apply() {
        guard installed else { return }
        let on = TaskStore.shared.focus != nil && enabled && !sites.isEmpty
        timer?.invalidate(); timer = nil
        if on {
            run(["on", String(leaseMinutes)] + sites)
            timer = Timer.scheduledTimer(withTimeInterval: renewEvery, repeats: true) { _ in
                MainActor.assumeIsolated { apply() }
            }
        } else {
            run(["off"])
        }
    }

    /// Unblocks right away, waiting for the helper (used at quit, before the app goes).
    static func unblockNow() {
        guard installed else { return }
        timer?.invalidate(); timer = nil
        let p = process(["off"])
        queue.sync {
            try? p.run()
            p.waitUntilExit()
        }
    }

    /// One-time setup: asks for an admin password (macOS's own prompt) and runs the installer.
    /// Returns an error message, or nil when it worked (or the person cancelled: nil and nothing changed).
    static func install() -> String? {
        guard let script = Bundle.main.path(forResource: "siteblock-install", ofType: "sh") else {
            return "The setup script is missing from this build."
        }
        let user = NSUserName()
        guard user.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else {
            return "Your user name has characters the setup can't use."
        }
        func lit(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let source = "do shell script \"/bin/bash \" & quoted form of \(lit(script)) & \" \" & quoted form of \(lit(user)) with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&err)
        if let err {
            if (err[NSAppleScript.errorNumber] as? Int) == -128 { return nil }   // cancelled
            return (err[NSAppleScript.errorMessage] as? String) ?? "Setup didn't work."
        }
        apply()
        return nil
    }

    private static func process(_ args: [String]) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", helper] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return p
    }

    private static func run(_ args: [String]) {
        let p = process(args)
        queue.async {
            try? p.run()
            p.waitUntilExit()
        }
    }
}

/// Turning what was typed into a plain domain, the same rule the helper checks.
enum SiteName {
    static func normalize(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let i = s.firstIndex(where: { "/?#:".contains($0) }) { s = String(s[..<i]) }
        if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
        while s.hasSuffix(".") { s.removeLast() }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        guard s.count <= 253, !s.hasSuffix(".local"),
              s.range(of: "^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$",
                      options: .regularExpression) != nil else { return nil }
        return s
    }
}

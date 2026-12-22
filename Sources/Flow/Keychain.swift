import Foundation
import Security

/// Secrets live in a private file (~/Library/Application Support/b-organised/secrets.json, mode 600).
/// The Keychain ties access to the app's code signature, and every local rebuild has a new one,
/// so it asked for permission after each build. Old Keychain values are moved over once.
enum Keychain {
    private static let service = Bundle.main.bundleIdentifier ?? "app.borganised"
    private static var cache: [String: String]?

    private static var file: URL {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = AppFolder.url.appendingPathComponent("secrets.json")
        // Moved from the TaskBar days.
        let old = support.appendingPathComponent("TaskBar/secrets.json")
        if !fm.fileExists(atPath: url.path), fm.fileExists(atPath: old.path) { try? fm.moveItem(at: old, to: url) }
        return url
    }

    private static func load() -> [String: String] {
        if let cache { return cache }
        var dict = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        if dict.isEmpty {
            for key in ["notionToken", "agentSecret"] { if let v = legacyGet(key) { dict[key] = v } }
            if !dict.isEmpty { write(dict) }
        }
        cache = dict
        return dict
    }

    private static func write(_ dict: [String: String]) {
        guard let data = try? JSONEncoder().encode(dict) else { return }
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func get(_ key: String) -> String? { load()[key] }

    static func set(_ value: String, for key: String) {
        var dict = load()
        dict[key] = value.isEmpty ? nil : value
        cache = dict
        write(dict)
    }

    private static func legacyGet(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// The app's folder in Application Support (secrets, journal, focus log, task cache). Older versions used
/// "Flow"; that folder is moved over once.
enum AppFolder {
    static let url: URL = {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("b-organised", isDirectory: true)
        let old = support.appendingPathComponent("Flow", isDirectory: true)
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.appendingPathComponent("secrets.json").path) {
            try? fm.moveItem(at: old, to: dir)
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }()
}

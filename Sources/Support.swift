import AppKit

/// A small log on disk, so "it broke" can become something fixable.
enum Log {
    private static let queue = DispatchQueue(label: "clipbin.log")
    static let file = URL.libraryDirectory.appending(path: "Logs/Clip Bin/Clip Bin.log")
    private static let limit = 512 * 1024

    static func write(_ text: String) {
        let line = "\(Date.now.ISO8601Format())  \(text.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size > limit {
                let old = file.appendingPathExtension("old")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: file, to: old)
            }
            if let h = try? FileHandle(forWritingTo: file) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: Data(line.utf8))
            } else { try? Data(line.utf8).write(to: file) }
        }
    }

    /// Everything needed to work out what went wrong. The home folder is shortened so it doesn't show the user's name.
    static func diagnostics() async -> String {
        let ytdlp = await Tools.version()
        let log = queue.sync { (try? String(contentsOf: file, encoding: .utf8)) ?? "(empty)" }
        let d = UserDefaults.standard
        let text = """
        Clip Bin \(App.version) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        yt-dlp \(ytdlp.isEmpty ? "NOT RUNNING" : ytdlp) · quality \(d.string(forKey: "quality") ?? "default") · sign-in \(d.string(forKey: "browser") ?? "none")
        Free space: \(freeSpace())

        \(log.split(separator: "\n", omittingEmptySubsequences: false).suffix(150).joined(separator: "\n"))
        """
        return text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private static func freeSpace() -> String {
        let v = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "unknown"
    }

    enum App {
        static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    }
}

/// The original app, before 0.1.0, stored its settings under a placeholder app ID. Bring them across once.
enum Migration {
    static let oldID = "local.clipbin"
    static let keys = ["libraryPath", "projects", "quality", "browser", "lastUpdate"]

    static func run(into d: UserDefaults = .standard, from old: [String: Any]? = UserDefaults.standard.persistentDomain(forName: oldID)) {
        guard !d.bool(forKey: "migrated") else { return }
        for k in keys where d.object(forKey: k) == nil {
            if let v = old?[k] { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "migrated")
    }
}

/// Removes half-finished work left behind if the app was quit or crashed partway through.
enum Leftovers {
    static let prefix = ".clipbin-"

    static func isOurs(_ name: String) -> Bool {
        name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var inUse: Set<String> = []

    /// A name for a temporary item, protected from cleaning until `end`.
    static func begin() -> String {
        let name = prefix + UUID().uuidString
        lock.withLock { _ = inUse.insert(name) }
        return name
    }
    static func end(_ name: String) { lock.withLock { _ = inUse.remove(name) } }

    static func clean(_ folders: [URL]) {
        let fm = FileManager.default
        for folder in folders {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where isOurs(name) {
                if lock.withLock({ inUse.contains(name) }) { continue }
                do { try fm.removeItem(at: folder.appending(path: name)); Log.write("Removed leftover \(name)") }
                catch { Log.write("Couldn't remove leftover \(name): \(error.localizedDescription)") }
            }
        }
    }

    /// Another running copy may own the files, including one from before the app ID changed.
    @MainActor static var safeToClean: Bool {
        let ids = [Migration.oldID, Bundle.main.bundleIdentifier].compactMap { $0 }
        return ids.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .allSatisfy { $0.processIdentifier == getpid() }
    }
}

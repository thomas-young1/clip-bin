import Foundation

/// The command line programs the app drives. They ship inside the app and are copied to
/// Application Support on first launch, so yt-dlp can update itself.
enum Tools {
    static let names = ["yt-dlp", "ffmpeg", "ffprobe", "deno"]

    static var support: URL {
        URL.applicationSupportDirectory.appending(path: "Clip Bin", directoryHint: .isDirectory)
    }
    static var dir: URL {
        if let dev = ProcessInfo.processInfo.environment["CLIPBIN_TOOLS"] { return URL(filePath: dev) }
        return support.appending(path: "tools", directoryHint: .isDirectory)
    }
    static func path(_ name: String) -> URL { dir.appending(path: name) }

    /// Copies the bundled tools into place after a first launch or an app update.
    static func install() async throws {
        guard ProcessInfo.processInfo.environment["CLIPBIN_TOOLS"] == nil,
              let bundled = Bundle.main.resourceURL?.appending(path: "tools") else { return }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        try await install(from: bundled, to: dir, build: build,
                          ytdlp: Bundle.main.object(forInfoDictionaryKey: "ClipBinYTDLPVersion") as? String ?? "",
                          installed: version)
    }

    static func install(from bundled: URL, to dir: URL, build: String, ytdlp: String,
                        installed: () async -> String) async throws {
        let fm = FileManager.default
        let marker = dir.appending(path: ".build")
        let current = try? String(contentsOf: marker, encoding: .utf8)
        func exists(_ name: String) -> Bool { fm.isExecutableFile(atPath: dir.appending(path: name).path) }
        if current == build, names.allSatisfy(exists) { return }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in names {
            // yt-dlp updates itself between app releases, so the installed one is often newer than ours.
            if name == "yt-dlp", exists(name), !isOlder(await installed(), than: ytdlp) { continue }
            let dest = dir.appending(path: name), tmp = dir.appending(path: ".new-" + name)
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: bundled.appending(path: name), to: tmp)
            removexattr(tmp.path, "com.apple.quarantine", 0)
            guard rename(tmp.path, dest.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        try build.write(to: marker, atomically: true, encoding: .utf8)
        Log.write("Installed tools for build \(build)")
    }

    /// An empty version means the installed copy doesn't run, which counts as older.
    static func isOlder(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedAscending }

    static func version() async -> String {
        let r = await Job().run("yt-dlp", ["--version"])
        return r.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Sites change constantly; an out-of-date yt-dlp is the usual reason downloads break.
    static func update() async -> Bool {
        let r = await Job().run("yt-dlp", ["--ignore-config", "-U"])
        Log.write("yt-dlp update (\(r.status)): \(r.output) \(r.errors)")
        return r.status == 0
    }
}

/// One child process that can be cancelled.
final class Job: @unchecked Sendable {
    struct Result { var status: Int32; var output: String; var errors: String }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var running: [ObjectIdentifier: Job] = [:]
    private let process = Process()
    private var cancelled = false

    static func cancelAll() {
        lock.lock(); let jobs = Array(running.values); lock.unlock()
        jobs.forEach { $0.cancel() }
    }

    func cancel() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        cancelled = true
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        // yt-dlp starts ffmpeg itself, so stop the whole group when it has one.
        if getpgid(pid) == pid { kill(-pid, SIGTERM) } else { process.terminate() }
    }

    func run(_ tool: String, _ args: [String],
             onLine: (@Sendable (String) -> Void)? = nil) async -> Result {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: self.runSync(tool, args, onLine: onLine))
            }
        }
    }

    private func runSync(_ tool: String, _ args: [String],
                         onLine: (@Sendable (String) -> Void)?) -> Result {
        let out = Pipe(), err = Pipe()
        process.executableURL = Tools.path(tool)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        var env = ProcessInfo.processInfo.environment
        // Only macOS's own programs, so it behaves the same whatever else is installed on this Mac.
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        env["LANG"] = "en_US.UTF-8"
        env["PYTHONUTF8"] = "1"
        process.environment = env

        Self.lock.lock()
        if cancelled { Self.lock.unlock(); return Result(status: -1, output: "", errors: "Cancelled") }
        do { try process.run() } catch {
            Self.lock.unlock()
            return Result(status: -1, output: "", errors: "ERROR: \(error.localizedDescription)")
        }
        Self.running[ObjectIdentifier(self)] = self
        Self.lock.unlock()

        var errData = Data()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            errData = err.fileHandleForReading.readDataToEndOfFile()
        }
        var all = Data(), pending = Data()
        while case let chunk = out.fileHandleForReading.availableData, !chunk.isEmpty {
            guard let onLine else { all.append(chunk); continue }
            pending.append(chunk)
            while let nl = pending.firstIndex(of: 10) {
                onLine(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
                pending = Data(pending[(nl + 1)...])
            }
        }
        group.wait()
        process.waitUntilExit()
        Self.lock.lock(); Self.running[ObjectIdentifier(self)] = nil; Self.lock.unlock()
        return Result(status: process.terminationStatus,
                      output: String(decoding: all, as: UTF8.self),
                      errors: String(decoding: errData, as: UTF8.self))
    }
}

struct MediaInfo: Codable, Sendable {
    var video: String?, audio: String?, pixels: String?
    var width = 0, height = 0
    var duration = 0.0
    var fps = 30.0

    static func probe(_ url: URL) async -> MediaInfo? {
        let r = await Job().run("ffprobe", ["-v", "error", "-print_format", "json",
                                            "-show_format", "-show_streams", url.path])
        guard r.status == 0,
              let json = try? JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: Any],
              let streams = json["streams"] as? [[String: Any]] else { return nil }
        var info = MediaInfo()
        for s in streams {
            let codec = s["codec_name"] as? String
            let cover = (s["disposition"] as? [String: Any])?["attached_pic"] as? Int == 1
            if s["codec_type"] as? String == "video", info.video == nil, !cover {
                info.video = codec
                info.pixels = s["pix_fmt"] as? String
                info.width = s["width"] as? Int ?? 0
                info.height = s["height"] as? Int ?? 0
                let rate = (s["avg_frame_rate"] as? String ?? "").split(separator: "/").compactMap { Double($0) }
                if rate.count == 2, rate[0] > 0, rate[1] > 0 { info.fps = rate[0] / rate[1] }
            } else if s["codec_type"] as? String == "audio", info.audio == nil {
                info.audio = codec
            }
        }
        info.duration = Double((json["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
        return info
    }
}

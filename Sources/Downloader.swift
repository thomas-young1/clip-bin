import Foundation
import SwiftUI

enum Quality: String, CaseIterable, Identifiable {
    case hd = "1080p", uhd = "4K", audio = "Audio only"
    var id: String { rawValue }

    /// H.264 + AAC is preferred at the chosen size because it needs no converting.
    var arguments: [String] {
        switch self {
        case .hd:  ["-f", "bv*+ba/b", "-S", "res:1080,vcodec:h264,hdr:sdr,channels:2,acodec:aac", "--merge-output-format", "mp4/mkv"]
        case .uhd: ["-f", "bv*+ba/b", "-S", "res:2160,hdr:sdr,vcodec:h264,channels:2,acodec:aac", "--merge-output-format", "mp4/mkv"]
        case .audio: ["-f", "ba/b", "-S", "channels:2", "-x", "--audio-format", "wav"]
        }
    }
}

@MainActor
final class DownloadItem: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case queued, preparing, downloading, converting, done, failed(String)
    }
    let id = UUID()
    let link: String
    let playlistIndex: Int?
    let quality: Quality
    let folder: URL
    let project: URL?
    @Published var title: String
    @Published var phase: Phase = .queued
    @Published var progress = 0.0
    var job: Job?
    var cancelled = false

    init(link: String, playlistIndex: Int? = nil, title: String, quality: Quality, folder: URL, project: URL?) {
        self.link = link; self.playlistIndex = playlistIndex; self.title = title
        self.quality = quality; self.folder = folder; self.project = project
    }
    var isActive: Bool {
        switch phase { case .preparing, .downloading, .converting: true; default: false }
    }
}

struct PlaylistEntry { var link: String; var index: Int?; var title: String }

enum Failure: Error { case message(String) }

@MainActor
final class Downloader: ObservableObject {
    @Published var items: [DownloadItem] = []
    @Published var checking = false
    @Published var updating = false
    var onFinish: ((URL, DownloadItem) async -> Void)?
    private var finishing = 0
    private let limit = 2
    private var idleActions: [() -> Void] = []

    /// Downloads are running, waiting, or being looked up.
    var isBusy: Bool { checking || finishing > 0 || items.contains { $0.isActive || $0.phase == .queued } }
    var isIdle: Bool { !isBusy && !updating }

    func whenIdle(_ action: @escaping () -> Void) {
        idleActions.append(action)
        runIdleActions()
    }
    private func runIdleActions() {
        guard isIdle, !idleActions.isEmpty else { return }
        let actions = idleActions
        idleActions = []
        actions.forEach { $0() }
    }

    /// Puts the tools in place. Downloads wait for it.
    func prepare() async throws {
        guard !updating, !isBusy else { return }
        updating = true
        defer { updating = false; pump() }
        try await Tools.install()
    }

    /// yt-dlp can't be used while it's being replaced.
    func waitUntilReady() async {
        while updating { try? await Task.sleep(for: .milliseconds(200)) }
    }

    nonisolated static func baseArguments() -> [String] {
        var a = ["--ignore-config", "--no-colors", "--encoding", "utf-8",
                 "--ffmpeg-location", Tools.dir.path,
                 "--js-runtimes", "deno:" + Tools.path("deno").path]
        if let b = UserDefaults.standard.string(forKey: "browser"), !b.isEmpty {
            a += ["--cookies-from-browser", b]
        }
        return a
    }

    /// Pulls web links out of whatever was pasted; several links at once are fine.
    static func links(in text: String) -> [String] {
        text.components(separatedBy: .whitespacesAndNewlines).compactMap { word in
            guard !word.isEmpty else { return nil }
            let s = word.contains("://") ? word : "https://" + word
            guard let u = URL(string: s), let scheme = u.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), let host = u.host(), host.contains(".") else { return nil }
            return s
        }
    }

    nonisolated static func isSingleVideo(_ link: String) -> Bool {
        guard let u = URLComponents(string: link), let host = u.host?.lowercased() else { return false }
        if host == "youtu.be" { return true }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return false }
        return u.path.hasPrefix("/shorts/") || (u.path == "/watch" && u.queryItems?.contains { $0.name == "v" } == true)
    }

    /// Playlists, channels and multi-video posts come back as several entries.
    nonisolated static func entries(for link: String) async throws -> [PlaylistEntry] {
        let single = [PlaylistEntry(link: link, index: nil, title: link)]
        if isSingleVideo(link) { return single }
        let r = await Job().run("yt-dlp", baseArguments() + ["--flat-playlist", "--no-playlist", "-J", "--", link])
        guard r.status == 0 else {
            Log.write("Lookup failed (\(r.status)) \(link): \(r.errors.suffix(4000))")
            throw Failure.message(explain(r.errors))
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: Any] else { return single }
        guard let list = json["entries"] as? [[String: Any]] else {
            return [PlaylistEntry(link: link, index: nil, title: json["title"] as? String ?? link)]
        }
        return list.enumerated().map { i, e in
            let title = e["title"] as? String ?? "Video \(i + 1)"
            if (e["_type"] as? String ?? "").hasPrefix("url"), let u = e["url"] as? String, u.hasPrefix("http") {
                return PlaylistEntry(link: u, index: nil, title: title)
            }
            return PlaylistEntry(link: link, index: i + 1, title: title)
        }
    }

    func enqueue(_ entries: [PlaylistEntry], quality: Quality, folder: URL, project: URL?) {
        items += entries.map {
            DownloadItem(link: $0.link, playlistIndex: $0.index, title: $0.title,
                         quality: quality, folder: folder, project: project)
        }
        pump()
    }

    func remove(_ item: DownloadItem) {
        item.cancelled = true
        item.job?.cancel()
        items.removeAll { $0.id == item.id }
        pump()
    }

    func retry(_ item: DownloadItem) {
        item.progress = 0
        item.phase = .queued
        pump()
    }

    func clearFinished() { items.removeAll { $0.phase == .done } }

    /// Runs only while nothing is downloading, since it replaces the yt-dlp file.
    func update() async -> Bool {
        guard !updating, !checking, !items.contains(where: \.isActive) else { return false }
        updating = true
        let ok = await Tools.update()
        updating = false
        pump()
        return ok
    }

    private func pump() {
        guard !updating else { return }
        defer { runIdleActions() }
        while items.filter(\.isActive).count < limit, let next = items.first(where: { $0.phase == .queued }) {
            next.phase = .preparing
            Task {
                do {
                    let url = try await fetch(next)
                    next.phase = .done
                    finishing += 1
                    pump()
                    await onFinish?(url, next)
                    finishing -= 1
                } catch Failure.message(let m) {
                    next.phase = .failed(m)
                    if !next.cancelled { Log.write("Failed \(next.link): \(m)") }
                } catch {
                    next.phase = .failed(error.localizedDescription)
                    Log.write("Failed \(next.link): \(error)")
                }
                pump()
            }
        }
    }

    func fetch(_ item: DownloadItem) async throws -> URL {
        let fm = FileManager.default
        // Work in a hidden folder on the same disk so half-finished files never show in the library.
        let hidden = Leftovers.begin()
        defer { Leftovers.end(hidden) }
        let work = item.folder.appending(path: hidden, directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var args = Self.baseArguments() + item.quality.arguments + [
            "--newline", "--progress", "--no-simulate", "--no-mtime",
            "--retries", "5", "--concurrent-fragments", "4",
            "--progress-template", "download:CB_P|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(info.vcodec)s",
            "--print", "before_dl:CB_T|%(title)s",
            "--print", "after_move:CB_F|%(webpage_url)s|%(filepath)s",
            "-o", work.path.replacingOccurrences(of: "%", with: "%%") + "/%(title).120B.%(ext)s",
        ]
        if let i = item.playlistIndex { args += ["--yes-playlist", "--playlist-items", String(i)] }
        else { args += ["--no-playlist"] }
        args += ["--", item.link]

        final class Box: @unchecked Sendable { var file: String?; var page: String? }
        let box = Box()
        let onLine: @Sendable (String) -> Void = { line in
            if line.hasPrefix("CB_F|") {
                let p = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
                if p.count == 3 { box.page = String(p[1]); box.file = String(p[2]) }
            } else if line.hasPrefix("CB_T|") {
                let title = String(line.dropFirst(5))
                Task { @MainActor in item.title = title }
            } else if line.hasPrefix("CB_P|") {
                let p = line.components(separatedBy: "|")
                guard p.count >= 5, let got = Double(p[1]), let total = Double(p[2]) ?? Double(p[3]), total > 0 else { return }
                // The picture arrives first and is nearly all of the data; the sound follows.
                let f = min(got / total, 1)
                let overall = item.quality == .audio ? f : (p[4] == "none" ? 0.92 + 0.08 * f : 0.92 * f)
                Task { @MainActor in
                    if item.phase == .preparing { item.phase = .downloading }
                    item.progress = max(item.progress, overall)
                }
            }
        }
        // Sites sometimes hand out a dead link (403). Asking again gets a fresh one and resumes.
        var r = Job.Result(status: -1, output: "", errors: "")
        for attempt in 1...3 {
            let job = Job()
            item.job = job
            r = await job.run("yt-dlp", args, onLine: onLine)
            if item.cancelled { throw Failure.message("Cancelled") }
            guard r.status != 0, r.errors.contains("HTTP Error 403"), attempt < 3 else { break }
            try? await Task.sleep(for: .seconds(2))
            if item.cancelled { throw Failure.message("Cancelled") }
        }
        guard r.status == 0, let path = box.file else {
            Log.write("yt-dlp failed (\(r.status)) \(item.quality.rawValue) \(item.link): \(r.errors.suffix(4000))")
            throw Failure.message(Self.explain(r.errors))
        }

        let ready = try await makeEditable(URL(filePath: path), item: item)
        if item.cancelled { throw Failure.message("Cancelled") }
        let dest = Files.unique(item.folder.appending(path: ready.lastPathComponent))
        try fm.moveItem(at: ready, to: dest)
        let page = box.page ?? ""
        Files.setSource(page.hasPrefix("http") ? page : item.link, on: dest)
        Log.write("Downloaded \(item.quality.rawValue) \(item.link)")
        return dest
    }

    /// Every video ends up as H.264 and AAC in an MP4, which plays and edits everywhere.
    func makeEditable(_ file: URL, item: DownloadItem) async throws -> URL {
        guard item.quality != .audio else { return file }
        guard let info = await MediaInfo.probe(file) else { throw Failure.message("The downloaded file couldn't be read.") }
        guard let video = info.video else { return file }

        let videoOK = video == "h264" && ["yuv420p", "yuvj420p"].contains(info.pixels ?? "yuv420p")
        let audioOK = info.audio == nil || info.audio == "aac"
        if videoOK, audioOK, ["mp4", "m4v"].contains(file.pathExtension.lowercased()) { return file }

        item.phase = .converting
        item.progress = 0
        let outDir = file.deletingLastPathComponent().appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let out = outDir.appending(path: file.deletingPathExtension().lastPathComponent + ".mp4")

        // Copying is instant and loses nothing, so only re-encode the parts that need it.
        let sound = audioOK ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "320k"]
        var attempts: [[String]] = videoOK ? [["-c:v", "copy"]] : []
        if !videoOK {
            let rate = max(Double(info.width * info.height) * info.fps * 0.25, 1_000_000)
            let need = Int64(rate * info.duration / 8)
            let free = (try? outDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? .max
            if free > 0, need + 5_000_000_000 > free {
                let size = ByteCountFormatter.string(fromByteCount: need, countStyle: .file)
                throw Failure.message("Not enough disk space: this would be about \(size). Try 1080p.")
            }
            // H.264 needs even dimensions. The Mac's own encoder is fast; x264 is the fallback.
            let even = ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-pix_fmt", "yuv420p"]
            attempts = [["-c:v", "h264_videotoolbox", "-profile:v", "high", "-b:v", String(Int(rate))] + even,
                        ["-c:v", "libx264", "-preset", "fast", "-crf", "16"] + even]
        }
        var last = ""
        for codec in attempts {
            let job = Job()
            item.job = job
            let duration = info.duration
            let r = await job.run("ffmpeg", ["-hide_banner", "-loglevel", "error", "-nostats", "-y", "-i", file.path,
                                             "-map", "0:v:0", "-map", "0:a:0?"] + codec +
                                            sound + ["-movflags", "+faststart", "-progress", "pipe:1", out.path]) { line in
                guard duration > 0, line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)) else { return }
                Task { @MainActor in item.progress = min(us / 1_000_000 / duration, 1) }
            }
            if item.cancelled { throw Failure.message("Cancelled") }
            if r.status == 0 { return out }
            last = r.errors
            Log.write("Convert failed (\(codec[1]), \(video) \(info.pixels ?? "?") \(info.width)x\(info.height)): \(r.errors)")
        }
        if last.contains("No space left") { throw Failure.message("This disk is full.") }
        throw Failure.message("Couldn't convert this clip.")
    }

    nonisolated static func explain(_ errors: String) -> String {
        let e = errors.lowercased()
        if e.contains("no space left") { return "This disk is full." }
        if e.contains("drm") { return "This video is copy-protected and can't be downloaded." }
        if e.contains("not a bot") || e.contains("sign in to confirm") || e.contains("login required") || e.contains("log in") {
            return "This site wants you signed in. Choose your browser in Settings, then try again."
        }
        if e.contains("operation not permitted") && e.contains("cookies") {
            return "macOS blocked access to Safari's login. Choose Chrome or Firefox in Settings."
        }
        if e.contains("private video") { return "This video is private." }
        if e.contains("unsupported url") { return "No video found at this link." }
        if e.contains("resolve host") || e.contains("nodename nor servname") || e.contains("network is unreachable") {
            return "Couldn't reach the site. Check the internet connection."
        }
        if e.contains("http error 403") { return "The site refused the download. Update the downloader in Settings, then try again." }
        let line = errors.components(separatedBy: "\n").last { $0.hasPrefix("ERROR:") }
        return line.map { String($0.dropFirst(6).trimmingCharacters(in: .whitespaces).prefix(220)) }
            ?? "The download didn't finish. Try again."
    }
}

import AppKit
import SwiftUI

enum Files {
    static let video: Set<String> = ["mp4", "mov", "m4v", "mkv", "webm", "mxf", "avi"]
    static let audio: Set<String> = ["wav", "mp3", "m4a", "aac", "aif", "aiff", "flac"]
    private static let whereFrom = "com.apple.metadata:kMDItemWhereFroms"

    static func isMedia(_ u: URL) -> Bool {
        let e = u.pathExtension.lowercased()
        return video.contains(e) || audio.contains(e)
    }

    static func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent(), ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        for n in 2... {
            let u = dir.appending(path: "\(stem) (\(n))" + (ext.isEmpty ? "" : "." + ext))
            if !fm.fileExists(atPath: u.path) { return u }
        }
        return url
    }

    /// Finder's own "Where from" field, so the source link stays with the file when it's copied.
    static func setSource(_ link: String, on url: URL) {
        guard let d = try? PropertyListSerialization.data(fromPropertyList: [link], format: .binary, options: 0) else { return }
        _ = d.withUnsafeBytes { setxattr(url.path, whereFrom, $0.baseAddress, d.count, 0, 0) }
    }

    static func source(of url: URL) -> URL? {
        let n = getxattr(url.path, whereFrom, nil, 0, 0, 0)
        guard n > 0 else { return nil }
        var d = Data(count: n)
        let got = d.withUnsafeMutableBytes { getxattr(url.path, whereFrom, $0.baseAddress, n, 0, 0) }
        guard got > 0, let list = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String],
              let first = list.first, first.hasPrefix("http") else { return nil }
        return URL(string: first)
    }

    static func scan(_ folder: URL, recursive: Bool) -> [Clip] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: options) else { return [] }
        var clips: [Clip] = []
        for case let u as URL in e where isMedia(u) {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            clips.append(Clip(url: u.standardizedFileURL, size: Int64(v.fileSize ?? 0),
                              added: v.addedToDirectoryDate ?? v.creationDate ?? .distantPast,
                              modified: v.contentModificationDate ?? .distantPast))
        }
        return clips.sorted { $0.added > $1.added }
    }
}

struct Clip: Hashable, Sendable {
    let url: URL
    let size: Int64
    let added: Date
    let modified: Date
    var name: String { url.deletingPathExtension().lastPathComponent }
    var isAudio: Bool { Files.audio.contains(url.pathExtension.lowercased()) }
}

enum Place: Hashable {
    case all, bin(URL), project(URL)
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var root: URL
    @Published private(set) var bins: [URL] = []
    @Published private(set) var projects: [URL] = []
    @Published private(set) var clips: [Clip] = []
    @Published var place: Place = .all { didSet { if place != oldValue { selection = []; refresh() } } }
    @Published var selection: Set<URL> = []
    @Published var notice: Notice?
    @Published var problem: String?
    private var generation = 0

    struct Notice: Equatable { let id = UUID(); var text: String; var reveal: [URL] }

    init() {
        let d = UserDefaults.standard
        root = d.string(forKey: "libraryPath").map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.moviesDirectory.appending(path: "Clip Bin", directoryHint: .isDirectory)
        projects = (d.stringArray(forKey: "projects") ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) }
        refresh()
    }

    func setRoot(_ url: URL) {
        root = url
        UserDefaults.standard.set(url.path, forKey: "libraryPath")
        place = .all
        refresh()
    }

    /// The folder new downloads are saved in.
    var downloadFolder: URL { if case .bin(let u) = place { u } else { root } }
    var currentProject: URL? { if case .project(let u) = place { u } else { nil } }

    func refresh() {
        let fm = FileManager.default
        do { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
        catch { problem = "The library folder isn't available: \(root.path)" }
        let subs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        bins = subs.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map { URL(filePath: $0.path, directoryHint: .isDirectory) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if case .bin(let u) = place, !bins.contains(u) { place = .all; return }

        generation += 1
        let mine = generation, folder: URL, recursive: Bool
        switch place {
        case .all: folder = root; recursive = true
        case .bin(let u): folder = u; recursive = true
        case .project(let u): folder = u; recursive = false
        }
        let cleanable = Leftovers.safeToClean ? (currentProject.map { [$0] } ?? [root] + bins) : []
        Task {
            let found = await Task.detached {
                Leftovers.clean(cleanable)
                return Files.scan(folder, recursive: recursive)
            }.value
            guard mine == generation else { return }
            if clips != found { clips = found }
            selection.formIntersection(found.map(\.url))
        }
    }

    func addBin(_ name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty, !clean.hasPrefix(".") else { return }
        let url = root.appending(path: clean, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            refresh()
            place = .bin(URL(filePath: url.path, directoryHint: .isDirectory))
        } catch { problem = error.localizedDescription }
    }

    @discardableResult
    func chooseProject() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = "Choose the folder where this project keeps its footage."
        p.prompt = "Add Project"
        guard p.runModal() == .OK, let u = p.url else { return nil }
        let url = URL(filePath: u.path, directoryHint: .isDirectory)
        if !projects.contains(url) { projects.append(url); saveProjects() }
        return url
    }

    /// Only takes it off the list; the folder is left alone.
    func forgetProject(_ url: URL) {
        if place == .project(url) { place = .all }
        projects.removeAll { $0 == url }
        saveProjects()
    }
    private func saveProjects() { UserDefaults.standard.set(projects.map(\.path), forKey: "projects") }

    /// Copies are instant and take no extra space when both folders are on the same Mac disk.
    @discardableResult
    func copy(_ urls: [URL], toProject project: URL) -> Task<Void, Never>? {
        guard !urls.isEmpty else { return nil }
        return Task {
            let result = await Task.detached { () -> ([URL], Int, String?) in
                let fm = FileManager.default
                var done: [URL] = [], skipped = 0
                guard fm.fileExists(atPath: project.path) else {
                    return ([], 0, "“\(project.lastPathComponent)” can't be found. If it's on an external drive, plug it in.")
                }
                for u in urls {
                    let want = project.appending(path: u.lastPathComponent)
                    if want.standardizedFileURL == u.standardizedFileURL { skipped += 1; continue }
                    if fm.fileExists(atPath: want.path), fm.contentsEqual(atPath: u.path, andPath: want.path) { skipped += 1; continue }
                    // Copy under a hidden name first so an interrupted copy never looks finished.
                    let hidden = Leftovers.begin()
                    defer { Leftovers.end(hidden) }
                    let tmp = project.appending(path: hidden)
                    do {
                        try fm.copyItem(at: u, to: tmp)
                        let dest = Files.unique(want)
                        try fm.moveItem(at: tmp, to: dest)
                        done.append(dest)
                    } catch {
                        try? fm.removeItem(at: tmp)
                        return (done, skipped, error.localizedDescription)
                    }
                }
                return (done, skipped, nil)
            }.value
            if let e = result.2 { problem = e }
            let name = project.lastPathComponent
            if !result.0.isEmpty {
                notice = Notice(text: "Copied \(Self.count(result.0.count)) to \(name)", reveal: result.0)
            } else if result.1 > 0, result.2 == nil {
                notice = Notice(text: "Already in \(name)", reveal: [])
            }
            refresh()
        }
    }

    /// Clips already in the library move; files from anywhere else are copied in.
    func add(_ urls: [URL], toFolder folder: URL) {
        let base = root.standardizedFileURL.path
        let rootPath = base.hasSuffix("/") ? base : base + "/"
        let media = urls.filter { $0.isFileURL && Files.isMedia($0) }
        guard !media.isEmpty else { return }
        Task {
            let error = await Task.detached { () -> String? in
                for u in media {
                    let want = folder.appending(path: u.lastPathComponent)
                    if want.standardizedFileURL == u.standardizedFileURL { continue }
                    do {
                        if u.standardizedFileURL.path.hasPrefix(rootPath) {
                            try FileManager.default.moveItem(at: u, to: Files.unique(want))
                        } else {
                            try FileManager.default.copyItem(at: u, to: Files.unique(want))
                        }
                    } catch { return error.localizedDescription }
                }
                return nil
            }.value
            if let error { problem = error }
            refresh()
        }
    }

    func trash(_ urls: [URL]) {
        NSWorkspace.shared.recycle(urls) { _, error in
            Task { @MainActor in
                if let error { self.problem = error.localizedDescription }
                self.refresh()
            }
        }
    }

    static func count(_ n: Int) -> String { n == 1 ? "1 clip" : "\(n) clips" }
}

/// Makes and caches a poster frame plus size and length for each clip.
final class Thumbnails: @unchecked Sendable {
    static let shared = Thumbnails()
    struct Entry { let image: NSImage?; let info: MediaInfo? }
    private let memory = NSCache<NSString, Box>()
    private final class Box { let e: Entry; init(_ e: Entry) { self.e = e } }
    private let gate = Gate(3)
    private let dir = URL.cachesDirectory.appending(path: "Clip Bin", directoryHint: .isDirectory)

    private func key(_ c: Clip) -> String {
        var h: UInt64 = 5381
        for b in "\(c.url.lastPathComponent)|\(c.size)|\(c.modified.timeIntervalSince1970)".utf8 { h = h &* 33 &+ UInt64(b) }
        return String(h, radix: 36)
    }
    func cached(_ c: Clip) -> Entry? { memory.object(forKey: key(c) as NSString)?.e }

    func load(_ c: Clip) async -> Entry {
        if let e = cached(c) { return e }
        await gate.enter()
        let e = Task.isCancelled ? Entry(image: nil, info: nil) : await make(c)
        await gate.leave()
        return e
    }

    private func make(_ c: Clip) async -> Entry {
        let k = key(c)
        let jpg = dir.appending(path: k + ".jpg"), meta = dir.appending(path: k + ".json")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var info = (try? Data(contentsOf: meta)).flatMap { try? JSONDecoder().decode(MediaInfo.self, from: $0) }
        if info == nil, let fresh = await MediaInfo.probe(c.url) {
            info = fresh
            try? JSONEncoder().encode(fresh).write(to: meta)
        }
        if info?.video != nil, !FileManager.default.fileExists(atPath: jpg.path) {
            let at = String(format: "%.2f", (info?.duration ?? 0) * 0.2)
            _ = await Job().run("ffmpeg", ["-v", "error", "-y", "-ss", at, "-i", c.url.path, "-frames:v", "1",
                                           "-vf", "scale=640:-2", "-q:v", "3", jpg.path])
        }
        let e = Entry(image: NSImage(contentsOf: jpg), info: info)
        if info != nil { memory.setObject(Box(e), forKey: k as NSString) }
        return e
    }
}

actor Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ n: Int) { free = n }
    func enter() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}

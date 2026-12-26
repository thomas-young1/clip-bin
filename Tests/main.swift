// Run through ./test.sh
import AppKit
setvbuf(stdout, nil, _IONBF, 0)
let which = CommandLine.arguments[1], dir = URL(filePath: CommandLine.arguments[2], directoryHint: .isDirectory)
let fm = FileManager.default
nonisolated(unsafe) var failures = 0

func check(_ ok: Bool, _ what: String, _ detail: Any = "") {
    print(ok ? "  ok   " : "  FAIL ", what, ok ? "" : "→ \(detail)")
    if !ok { failures += 1 }
}
func folder(_ name: String) -> URL {
    let u = dir.appending(path: name, directoryHint: .isDirectory)
    try! fm.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}
func names(_ u: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).sorted() }
@MainActor func until(_ seconds: Double = 10, _ done: () -> Bool) async {
    let end = Date.now.addingTimeInterval(seconds)
    while !done(), Date.now < end { try? await Task.sleep(for: .milliseconds(50)) }
}

// MARK: Live downloads

let bunny = "https://www.youtube.com/watch?v=aqz-KE-bpKQ" // Big Buck Bunny, CC-BY, 4K60
let zoo = "https://www.youtube.com/watch?v=jNQXAC9IVRw"
@MainActor func fetch(_ link: String, _ q: Quality) async {
    let item = DownloadItem(link: link, title: link, quality: q, folder: dir, project: nil)
    do {
        let u = try await Downloader().fetch(item)
        let i = await MediaInfo.probe(u)
        print("  got:", u.lastPathComponent, i?.video ?? "-", i?.audio ?? "-", "\(i?.width ?? 0)x\(i?.height ?? 0)", Int(i?.duration ?? 0), "s")
        if q == .audio { check(u.pathExtension == "wav" && i?.audio != nil, "\(which): WAV") }
        else { check(u.pathExtension == "mp4" && i?.video == "h264" && i?.audio == "aac", "\(which): H.264 and AAC in MP4", i as Any) }
        check(Files.source(of: u) != nil, "\(which): source link saved")
        check(names(dir) == [u.lastPathComponent], "\(which): nothing left behind", names(dir))
    } catch { check(false, which, error) }
}

// MARK: Offline

/// Makes a small clip with the bundled ffmpeg.
func make(_ name: String, _ args: [String], size: String = "320x240", sound: Bool = true) async -> URL {
    let u = folder("made").appending(path: name)
    var a = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=\(size):rate=24:duration=1"]
    if sound { a += ["-f", "lavfi", "-i", "sine=duration=1"] }
    let r = await Job().run("ffmpeg", a + args + [u.path])
    check(r.status == 0, "made \(name)", r.errors)
    return u
}

@MainActor func converting() async {
    print("Converting")
    let h264 = ["-c:v", "libx264", "-pix_fmt", "yuv420p"]
    let cases: [(URL, Bool)] = [
        (await make("ready.mp4", h264 + ["-c:a", "aac"]), true),
        (await make("vp9.webm", ["-c:v", "libvpx-vp9", "-c:a", "libopus"]), false),
        (await make("av1.mkv", ["-c:v", "libsvtav1", "-c:a", "libopus"]), false),
        (await make("hevc.mp4", ["-c:v", "libx265", "-c:a", "aac"]), false),
        (await make("opus.mp4", h264 + ["-c:a", "libopus"]), false),
        (await make("box.mkv", h264 + ["-c:a", "aac"]), false),
        (await make("chroma.mp4", ["-c:v", "libx264", "-pix_fmt", "yuv444p", "-c:a", "aac"]), false),
        (await make("odd.webm", ["-c:v", "libvpx-vp9", "-c:a", "libopus"], size: "321x241"), false),
        (await make("silent.webm", ["-c:v", "libvpx-vp9"], sound: false), false),
    ]
    for (file, untouched) in cases {
        let item = DownloadItem(link: "x", title: "x", quality: .uhd, folder: dir, project: nil)
        let n = file.lastPathComponent
        do {
            let u = try await Downloader().makeEditable(file, item: item)
            let i = await MediaInfo.probe(u)
            check(u.pathExtension == "mp4" && i?.video == "h264" && i?.pixels == "yuv420p" && [nil, "aac"].contains(i?.audio), "\(n) → H.264/AAC MP4", i as Any)
            check((i?.audio == nil) == n.hasPrefix("silent"), "\(n) sound")
            check((u == file) == untouched, untouched ? "\(n) left alone" : "\(n) converted")
            check(abs((i?.duration ?? 0) - 1) < 0.2, "\(n) length", i?.duration as Any)
        } catch { check(false, n, error) }
    }
}

@MainActor func tools() async throws {
    print("Installing tools")
    let bundled = folder("bundled"), dest = folder("installed")
    func put(_ text: String, _ folder: URL) {
        for n in Tools.names {
            let u = folder.appending(path: n)
            try! Data(text.utf8).write(to: u); chmod(u.path, 0o755)
        }
    }
    func read(_ n: String) -> String { (try? String(contentsOf: dest.appending(path: n), encoding: .utf8)) ?? "missing" }
    put("one", bundled)
    try await Tools.install(from: bundled, to: dest, build: "1", ytdlp: "2026.01.01", installed: { "" })
    check(Tools.names.allSatisfy { read($0) == "one" }, "first launch installs everything")
    put("two", bundled)
    try await Tools.install(from: bundled, to: dest, build: "2", ytdlp: "2026.01.01", installed: { "2026.02.02" })
    check(read("ffmpeg") == "two", "app update replaces ffmpeg")
    check(read("yt-dlp") == "one", "app update keeps a newer yt-dlp")
    put("three", bundled)
    try await Tools.install(from: bundled, to: dest, build: "3", ytdlp: "2026.03.03", installed: { "2026.02.02" })
    check(read("yt-dlp") == "three", "app update replaces an older yt-dlp")
    put("four", bundled)
    try await Tools.install(from: bundled, to: dest, build: "4", ytdlp: "2026.03.03", installed: { "" })
    check(read("yt-dlp") == "four", "app update replaces a broken yt-dlp")
    check(names(dest).filter { $0.hasPrefix(".new-") }.isEmpty, "no temporary files")
}

func leftovers() {
    print("Leftovers")
    let f = folder("leftovers"), old = Leftovers.prefix + UUID().uuidString, live = Leftovers.begin()
    for n in [old, live, ".clipbin-notes", "clip.mp4", ".hidden"] { try! Data().write(to: f.appending(path: n)) }
    Leftovers.clean([f])
    check(names(f) == [".clipbin-notes", ".hidden", live, "clip.mp4"].sorted(), "removes only abandoned work", names(f))
    Leftovers.end(live)
    Leftovers.clean([f])
    check(!names(f).contains(live), "removes it once finished with")
}

func migration() {
    print("Settings from the original app")
    let name = "clipbin.test.\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
    defer { d.removePersistentDomain(forName: name) }
    Migration.run(into: d, from: ["projects": ["/a"], "libraryPath": "/b", "convertFormat": "prores"])
    check(d.stringArray(forKey: "projects") == ["/a"] && d.string(forKey: "libraryPath") == "/b", "projects and library carried over")
    check(d.object(forKey: "convertFormat") == nil, "dropped settings stay behind")
    d.set(["/c"], forKey: "projects")
    Migration.run(into: d, from: ["projects": ["/a"]])
    check(d.stringArray(forKey: "projects") == ["/c"], "only runs once")
}

@MainActor func links() {
    print("Links")
    check(Downloader.links(in: "youtu.be/x\n https://a.com/b  nope javascript:alert(1) file:///etc/passwd") == ["https://youtu.be/x", "https://a.com/b"],
          "keeps only web links", Downloader.links(in: "youtu.be/x\n https://a.com/b  nope javascript:alert(1) file:///etc/passwd"))
    check(Downloader.isSingleVideo(bunny) && Downloader.isSingleVideo("https://youtube.com/shorts/abc"), "single videos")
    check(!Downloader.isSingleVideo("https://www.youtube.com/playlist?list=x"), "playlists")
}

@MainActor func library() async {
    print("Library")
    let root = folder("library"), trailers = folder("library/Trailers"), project = folder("project")
    let clip = root.appending(path: "Color bars.mp4").standardizedFileURL
    let ready = await make("ready.mp4", ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac"])
    try! fm.copyItem(at: ready, to: clip)
    try! fm.createDirectory(at: root.appending(path: Leftovers.prefix + UUID().uuidString), withIntermediateDirectories: true)
    UserDefaults.standard.setVolatileDomain(["libraryPath": root.path], forName: UserDefaults.argumentDomain)
    Files.setSource("https://example.com/v", on: clip)
    let lib = Library()
    await until { !lib.clips.isEmpty }
    check(lib.clips.map(\.name) == ["Color bars"] && lib.bins.map(\.lastPathComponent) == ["Trailers"], "finds clips and bins")
    if Leftovers.safeToClean { check(names(root) == ["Color bars.mp4", "Trailers"], "cleans up at launch", names(root)) }
    let copied = project.appending(path: "Color bars.mp4")
    await lib.copy([clip], toProject: project)?.value
    check(fm.fileExists(atPath: copied.path) && fm.fileExists(atPath: clip.path), "copies to project")
    check(Files.source(of: copied)?.absoluteString == "https://example.com/v", "copy keeps source link")
    await lib.copy([clip], toProject: project)?.value
    check(names(project) == ["Color bars.mp4"], "copying twice doesn't duplicate", names(project))
    try! Data("different".utf8).write(to: copied)
    await lib.copy([clip], toProject: project)?.value
    check(names(project) == ["Color bars (2).mp4", "Color bars.mp4"], "never overwrites a different file", names(project))
    lib.add([clip], toFolder: trailers)
    await until { names(trailers) == ["Color bars.mp4"] }
    check(names(trailers) == ["Color bars.mp4"] && !fm.fileExists(atPath: clip.path), "moves between bins")
    await lib.copy([trailers.appending(path: "Color bars.mp4")], toProject: URL(filePath: "/Volumes/Nope/Film"))?.value
    check(lib.problem?.contains("external drive") == true, "explains a missing drive", lib.problem as Any)
}

@MainActor func idle() async {
    print("Waiting for downloads")
    let d = Downloader()
    var fired = 0
    d.checking = true
    d.whenIdle { fired += 1 }
    check(fired == 0 && d.isBusy, "update waits while busy")
    d.checking = false
    d.enqueue([], quality: .hd, folder: dir, project: nil)
    check(fired == 1 && d.isIdle, "then goes ahead once")
    d.enqueue([], quality: .hd, folder: dir, project: nil)
    check(fired == 1, "and only once")
}

switch which {
case "convert": await converting()
case "rest":
    for t in ["yt-dlp", "deno"] {
        let r = await Job().run(t, ["--version"])
        check(r.status == 0, "\(t) runs", r.errors)
    }
    try await tools()
    leftovers()
    migration()
    links()
    await library()
    await idle()
    Log.write("hello from \(NSHomeDirectory())/x")
    let text = await Log.diagnostics()
    check(text.contains("hello from ~/x") && !text.contains(NSHomeDirectory()), "diagnostics hide the home folder")
case "hd": await fetch(zoo, .hd)
case "hd60": await fetch(bunny, .hd)
case "uhd": await fetch(bunny, .uhd)
case "audio": await fetch(zoo, .audio)
case "bad":
    let item = DownloadItem(link: "https://example.com/", title: "x", quality: .hd, folder: dir, project: nil)
    do { _ = try await Downloader().fetch(item); check(false, "page without a video") }
    catch Failure.message(let m) { check(m == "No video found at this link.", "page without a video", m) }
case "playlist":
    let e = try await Downloader.entries(for: "https://www.youtube.com/playlist?list=PLzH6n4zXuckpfMu_4Ff8E7Z1behQks5ba")
    check(e.count > 1, "playlist", e.count)
case "cancel": // through the real queue, as the app does it
    let d = Downloader()
    d.enqueue([PlaylistEntry(link: bunny, index: nil, title: "x")], quality: .uhd, folder: dir, project: nil)
    let item = d.items[0]
    await until(90) { item.progress > 0.02 }
    check(item.progress > 0.02, "started", item.phase)
    d.remove(item)
    await until { names(dir).isEmpty }
    check(names(dir).isEmpty && d.isIdle, "cancel leaves nothing behind", names(dir))
default: print("Unknown test"); failures += 1
}
print(failures == 0 ? "PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

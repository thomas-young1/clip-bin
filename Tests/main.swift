// Engine test: CLIPBIN_TOOLS=vendor enginetest <case> <folder>
import Foundation
setvbuf(stdout, nil, _IONBF, 0)
let which = CommandLine.arguments[1], dir = URL(filePath: CommandLine.arguments[2], directoryHint: .isDirectory)
let yt = "https://www.youtube.com/watch?v=aqz-KE-bpKQ" // Big Buck Bunny, CC-BY, 4K60
@MainActor func fetch(_ link: String, _ q: Quality) async {
    let item = DownloadItem(link: link, title: link, quality: q, folder: dir, project: nil)
    do {
        let u = try await Downloader().fetch(item)
        let i = await MediaInfo.probe(u)
        print(which, "OK", u.lastPathComponent, i?.video ?? "-", i?.audio ?? "-", "\(i?.width ?? 0)x\(i?.height ?? 0)", Int(i?.duration ?? 0), "| source:", Files.source(of: u)?.absoluteString ?? "none", "| title:", item.title)
    } catch { print(which, "FAILED", error) }
}
switch which {
case "hd": await fetch("https://www.youtube.com/watch?v=jNQXAC9IVRw", .hd)
case "hd60": await fetch(yt, .hd)
case "audio": await fetch("https://www.youtube.com/watch?v=jNQXAC9IVRw", .audio)
case "bad": await fetch("https://example.com/", .hd)
case "playlist":
    do { let e = try await Downloader.entries(for: "https://www.youtube.com/playlist?list=PLzH6n4zXuckpfMu_4Ff8E7Z1behQks5ba"); print("playlist", e.count, e.first as Any) } catch { print("playlist FAILED", error) }
case "convert":  // local file; no network
    let item = await DownloadItem(link: "x", title: "x", quality: .uhd, folder: dir, project: nil)
    do { let u = try await Downloader().makeEditable(URL(filePath: CommandLine.arguments[3]), item: item); print("convert", u.lastPathComponent, await MediaInfo.probe(u) as Any) } catch { print("convert FAILED", CommandLine.arguments[3], error) }
case "cancel":  // through the real queue, as the app does it
    let d = await Downloader()
    await d.enqueue([PlaylistEntry(link: yt, index: nil, title: "x")], quality: .uhd, folder: dir, project: nil)
    let item = await d.items[0]
    while await item.progress < 0.02 { try? await Task.sleep(for: .milliseconds(200)) }
    print("cancelling at", await item.phase, await item.progress)
    await d.remove(item)
    try? await Task.sleep(for: .seconds(3))
    print("cancel -> items:", await d.items.count, "phase:", await item.phase, "left:", (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
case "library":  // folder = scratch library; run with -libraryPath <folder>
    let proj = URL(filePath: CommandLine.arguments[3], directoryHint: .isDirectory)
    let lib = await Library()
    func pause() async { try? await Task.sleep(for: .seconds(1)) }
    await pause()
    let clip = await lib.clips.first { $0.name == "Color bars" }!.url
    Files.setSource("https://example.com/v", on: clip)
    await lib.copy([clip], toProject: proj); await pause()
    print("copy:", await lib.notice?.text ?? "-", "| source kept:", Files.source(of: proj.appending(path: "Color bars.mp4"))?.absoluteString ?? "LOST", "| original still there:", FileManager.default.fileExists(atPath: clip.path))
    await lib.copy([clip], toProject: proj); await pause()
    print("copy again:", await lib.notice?.text ?? "-")
    try! Data("different".utf8).write(to: proj.appending(path: "Color bars.mp4"))
    await lib.copy([clip], toProject: proj); await pause()
    print("name clash:", try! FileManager.default.contentsOfDirectory(atPath: proj.path).sorted())
    await lib.add([clip], toFolder: dir.appending(path: "Trailers", directoryHint: .isDirectory)); await pause()
    print("move:", await lib.clips.first { $0.name == "Color bars" }?.url.deletingLastPathComponent().lastPathComponent ?? "MISSING", "count", await lib.clips.count, "problem:", await lib.problem ?? "none")
    await lib.copy([clip], toProject: URL(filePath: "/Volumes/Nope/Film")); await pause()
    print("missing drive:", await lib.problem ?? "none")
default: break
}

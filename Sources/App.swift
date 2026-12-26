import SwiftUI

/// The macOS 27 SDK turns @State into a macro that only full Xcode can expand; this names the wrapper directly.
typealias ViewState = SwiftUI.State

@main
struct ClipBinApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject private var library = Library()
    @StateObject private var downloader = Downloader()
    @StateObject private var updater = Updater()

    init() {
        Migration.run()
        Log.write("Clip Bin \(Log.App.version) started")
    }

    var body: some Scene {
        Window("Clip Bin", id: "main") {
            ContentView(library: library, downloader: downloader)
                .frame(minWidth: 760, minHeight: 480)
                .onAppear {
                    delegate.downloader = downloader
                    updater.onWaiting = { library.notice = .init(text: "The update will install when your downloads finish", reveal: []) }
                    updater.start(downloader)
                }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                if updater.available { Button("Check for Updates…") { updater.check() } }
            }
            CommandGroup(replacing: .help) {
                Button("Copy Diagnostics") { copyDiagnostics() }
                Button("Show Log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Log.file]) }
            }
        }
        .defaultSize(width: 1080, height: 720)
        Settings { SettingsView(library: library, downloader: downloader) }
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    weak var downloader: Downloader?
    private var busy: Bool { downloader?.isBusy == true }

    /// Closing the window mid-download leaves it running; click the Dock icon to get back.
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { !busy }

    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Downloads are still running"
        a.informativeText = "If you quit now, unfinished downloads are cancelled."
        a.addButton(withTitle: "Keep Downloading")
        a.addButton(withTitle: "Quit Anyway")
        return a.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ n: Notification) { Job.cancelAll() }
}

@MainActor func copyDiagnostics() {
    Task {
        let text = await Log.diagnostics()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct ContentView: View {
    @ObservedObject var library: Library
    @ObservedObject var downloader: Downloader
    @AppStorage("quality") private var quality = Quality.hd
    @ViewState private var link = ""
    @ViewState private var search = ""
    @ViewState private var naming = false
    @ViewState private var binName = ""
    @ViewState private var playlist: [PlaylistEntry] = []
    @ViewState private var playlistTarget: (folder: URL, project: URL?)?
    @ViewState private var confirmPlaylist = false
    @FocusState private var linkFocused: Bool

    private var shown: [Clip] {
        search.isEmpty ? library.clips : library.clips.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            VStack(spacing: 0) {
                addBar
                Divider()
                if shown.isEmpty { empty } else { ClipGrid(library: library, clips: shown) }
                if !downloader.items.isEmpty {
                    Divider()
                    DownloadList(downloader: downloader)
                }
            }
            .overlay(alignment: .bottom) { noticeView }
            .dropDestination(for: URL.self) { urls, _ in
                let web = urls.filter { !$0.isFileURL }.map(\.absoluteString)
                if !web.isEmpty { start(web.joined(separator: "\n")) }
                return !web.isEmpty
            }
            .navigationTitle(title)
            .searchable(text: $search, prompt: "Search clips")
            .toolbar {
                ToolbarItem {
                    Menu {
                        ForEach(library.projects.filter { library.place != .project($0) }, id: \.self) { p in
                            Button(p.lastPathComponent) { library.copy(selected, toProject: p) }
                        }
                        Divider()
                        Button("Choose Folder…") {
                            let urls = selected
                            if let p = library.chooseProject() { library.copy(urls, toProject: p) }
                        }
                    } label: {
                        Label("Copy to Project", systemImage: "folder.badge.plus").labelStyle(.titleAndIcon)
                    }
                    .disabled(library.selection.isEmpty)
                    .help("Copy the selected clips into a project folder")
                }
            }
        }
        .task {
            downloader.onFinish = { url, item in
                library.refresh()
                if let p = item.project { await library.copy([url], toProject: p)?.value }
            }
            do { try await downloader.prepare() }
            catch { Log.write("Setup failed: \(error)"); library.problem = "Clip Bin couldn't set itself up: \(error.localizedDescription)" }
            linkFocused = true
            let last = UserDefaults.standard.double(forKey: "lastUpdate")
            if Date.now.timeIntervalSince1970 - last > 86_400, await downloader.update() {
                UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: "lastUpdate")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in library.refresh() }
        .alert("New Bin", isPresented: $naming) {
            TextField("Name", text: $binName)
            Button("Create") { library.addBin(binName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Download \(playlist.count) videos?", isPresented: $confirmPlaylist) {
            Button("Download All") {
                if let t = playlistTarget { downloader.enqueue(playlist, quality: quality, folder: t.folder, project: t.project) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This link has more than one video.") }
        .alert("Something went wrong", isPresented: Binding(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })) {
            Button("OK") {}
        } message: { Text(library.problem ?? "") }
    }

    private var selected: [URL] { library.clips.map(\.url).filter(library.selection.contains) }

    private var title: String {
        switch library.place {
        case .all: "All Clips"
        case .bin(let u), .project(let u): u.lastPathComponent
        }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { Optional(library.place) }, set: { if let p = $0 { library.place = p } })) {
            Section("Library") {
                Label("All Clips", systemImage: "square.grid.2x2").tag(Place.all)
                ForEach(library.bins, id: \.self) { b in
                    Label(b.lastPathComponent, systemImage: "tray").tag(Place.bin(b))
                        .dropDestination(for: URL.self) { urls, _ in library.add(urls, toFolder: b); return true }
                        .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([b]) } }
                }
                Button { binName = ""; naming = true } label: { Label("New Bin…", systemImage: "plus") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Section("Projects") {
                ForEach(library.projects, id: \.self) { p in
                    Label(p.lastPathComponent, systemImage: "film.stack").tag(Place.project(p))
                        .dropDestination(for: URL.self) { urls, _ in
                            library.copy(urls.filter { $0.isFileURL && Files.isMedia($0) }, toProject: p); return true
                        }
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([p]) }
                            Button("Remove from List") { library.forgetProject(p) }
                        }
                }
                Button { library.chooseProject() } label: { Label("Add Project…", systemImage: "plus") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
    }

    private var addBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(.secondary)
                TextField("Paste a video link", text: $link)
                    .textFieldStyle(.plain).font(.system(size: 14))
                    .focused($linkFocused)
                    .onSubmit { start(link) }
                if downloader.checking { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
            Picker("Quality", selection: $quality) {
                ForEach(Quality.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            Button("Download") { start(link) }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || downloader.checking)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private var empty: some View {
        Group {
            if !search.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if let p = library.currentProject {
                ContentUnavailableView("No clips in this project yet", systemImage: "film.stack",
                    description: Text("Drag clips onto “\(p.lastPathComponent)” in the sidebar to copy them here."))
            } else {
                ContentUnavailableView("No clips yet", systemImage: "film",
                    description: Text("Paste a link above. Finished clips appear here, ready to drag into your editor."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var noticeView: some View {
        if let n = library.notice {
            HStack(spacing: 12) {
                Text(n.text)
                if !n.reveal.isEmpty {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(n.reveal) }.buttonStyle(.link)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
            .padding(.bottom, 20)
            .task(id: n.id) {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled, library.notice?.id == n.id { library.notice = nil }
            }
        }
    }

    private func start(_ text: String) {
        let links = Downloader.links(in: text)
        guard !links.isEmpty else { library.problem = "That doesn't look like a web link."; return }
        guard !downloader.checking else { return }
        let folder = library.downloadFolder, project = library.currentProject, q = quality
        downloader.checking = true
        link = ""
        Task {
            await downloader.waitUntilReady()
            var found: [PlaylistEntry] = [], failed: [String] = []
            for l in links {
                do {
                    let e = try await Downloader.entries(for: l)
                    if e.count > 1, links.count == 1 {
                        playlist = e; playlistTarget = (folder, project); confirmPlaylist = true
                    } else { found += e }
                } catch Failure.message(let m) { failed.append(l); library.problem = m }
                catch { failed.append(l); library.problem = error.localizedDescription }
            }
            downloader.checking = false
            if link.isEmpty { link = failed.joined(separator: " ") }
            downloader.enqueue(found, quality: q, folder: folder, project: project)
        }
    }
}

struct DownloadList: View {
    @ObservedObject var downloader: Downloader
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                if downloader.updating { Text("Updating downloader…").foregroundStyle(.secondary) }
                Button("Clear Finished") { downloader.clearFinished() }
                    .buttonStyle(.link)
                    .disabled(!downloader.items.contains { $0.phase == .done })
            }
            .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 4)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(downloader.items) { DownloadRow(item: $0, downloader: downloader) }
                }
            }
            .frame(height: min(CGFloat(downloader.items.count) * 44, 176))
            .padding(.bottom, 8)
        }
    }
}

struct DownloadRow: View {
    @ObservedObject var item: DownloadItem
    let downloader: Downloader

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                if case .failed(let m) = item.phase {
                    Text(m).font(.caption).foregroundStyle(.red).lineLimit(1).help(m)
                } else {
                    Text(status).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            if item.isActive {
                Group {
                    if item.phase == .preparing { ProgressView() } else { ProgressView(value: item.progress) }
                }
                .progressViewStyle(.linear).frame(width: 160)
            }
            if case .failed = item.phase { Button("Try Again") { downloader.retry(item) } }
            Button { downloader.remove(item) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help(item.isActive ? "Cancel" : "Remove from list")
                .accessibilityLabel(item.isActive ? "Cancel" : "Remove from list")
        }
        .padding(.horizontal, 20).frame(height: 44)
    }

    private var status: String {
        switch item.phase {
        case .queued: "Waiting"
        case .preparing: "Getting video…"
        case .downloading: "Downloading \(Int(item.progress * 100))%"
        case .converting: "Converting \(Int(item.progress * 100))%"
        case .done: "Done"
        case .failed(let m): m
        }
    }
}

struct SettingsView: View {
    @ObservedObject var library: Library
    @ObservedObject var downloader: Downloader
    @AppStorage("browser") private var browser = ""
    @ViewState private var version = ""
    @ViewState private var updateFailed = false
    @ViewState private var copied = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Library folder") {
                    HStack {
                        Text(library.root.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Change…") {
                            let p = NSOpenPanel()
                            p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                            if p.runModal() == .OK, let u = p.url { library.setRoot(u) }
                        }
                    }
                }
            } footer: { Text("Existing clips stay in the old folder.").foregroundStyle(.secondary) }
            Section {
                Picker("Use sign-in from", selection: $browser) {
                    Text("None").tag("")
                    Text("Chrome").tag("chrome"); Text("Firefox").tag("firefox"); Text("Safari").tag("safari")
                }
            } footer: { Text("Only needed when a site asks you to sign in. Safari also needs Full Disk Access in System Settings.").foregroundStyle(.secondary) }
            Section {
                LabeledContent("Downloader") {
                    HStack {
                        Text(updateFailed ? "Couldn't update" : version).foregroundStyle(.secondary)
                        Button(downloader.updating ? "Updating…" : "Update") {
                            Task {
                                updateFailed = !(await downloader.update())
                                version = await Tools.version()
                            }
                        }
                        .disabled(downloader.updating || downloader.items.contains(where: \.isActive))
                    }
                }
            } footer: { Text("Updates itself daily. If downloads stop working, try this first.").foregroundStyle(.secondary) }
            Section {
                LabeledContent("Clip Bin") {
                    HStack {
                        Text(Log.App.version).foregroundStyle(.secondary)
                        Button(copied ? "Copied" : "Copy Diagnostics") { copyDiagnostics(); copied = true }
                    }
                }
            } footer: { Text("If something breaks, copy this and send it over. It includes the links you recently downloaded.").foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .task { version = await Tools.version() }
    }
}

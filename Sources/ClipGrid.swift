import AppKit
import Quartz
import SwiftUI

/// AppKit grid: gives Finder-style selection and real file drags, which Resolve accepts.
struct ClipGrid: NSViewRepresentable {
    @ObservedObject var library: Library
    var clips: [Clip]

    func makeCoordinator() -> Coordinator { Coordinator(library) }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = GridLayout()
        layout.minimumInteritemSpacing = 14
        layout.minimumLineSpacing = 18
        layout.sectionInset = NSEdgeInsets(top: 18, left: 20, bottom: 24, right: 20)
        let grid = GridView()
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.backgroundColors = [.clear]
        grid.register(ClipCell.self, forItemWithIdentifier: ClipCell.id)
        grid.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.dataSource = context.coordinator
        grid.delegate = context.coordinator
        grid.coordinator = context.coordinator
        context.coordinator.grid = grid
        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.show(clips) }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate,
                             @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
        let library: Library
        weak var grid: GridView?
        var clips: [Clip] = []
        init(_ l: Library) { library = l }

        var selected: [URL] {
            (grid?.selectionIndexPaths ?? []).sorted().compactMap { $0.item < clips.count ? clips[$0.item].url : nil }
        }

        func show(_ new: [Clip]) {
            guard let grid else { return }
            if new != clips {
                clips = new
                grid.reloadData()
            }
            let want = Set(clips.indices.filter { library.selection.contains(clips[$0].url) }.map { IndexPath(item: $0, section: 0) })
            if grid.selectionIndexPaths != want { grid.selectionIndexPaths = want }
        }

        private func selectionChanged() {
            let s = Set(selected)
            DispatchQueue.main.async { if self.library.selection != s { self.library.selection = s } }
            if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible,
               QLPreviewPanel.shared().dataSource === self { QLPreviewPanel.shared().reloadData() }
        }

        func collectionView(_ v: NSCollectionView, numberOfItemsInSection s: Int) -> Int { clips.count }
        func collectionView(_ v: NSCollectionView, itemForRepresentedObjectAt i: IndexPath) -> NSCollectionViewItem {
            let cell = v.makeItem(withIdentifier: ClipCell.id, for: i) as! ClipCell
            cell.show(clips[i.item])
            return cell
        }
        func collectionView(_ v: NSCollectionView, didSelectItemsAt: Set<IndexPath>) { selectionChanged() }
        func collectionView(_ v: NSCollectionView, didDeselectItemsAt: Set<IndexPath>) { selectionChanged() }
        func collectionView(_ v: NSCollectionView, canDragItemsAt: Set<IndexPath>, with: NSEvent) -> Bool { true }
        func collectionView(_ v: NSCollectionView, pasteboardWriterForItemAt i: IndexPath) -> NSPasteboardWriting? {
            clips[i.item].url as NSURL
        }

        func numberOfPreviewItems(in p: QLPreviewPanel!) -> Int { selected.count }
        func previewPanel(_ p: QLPreviewPanel!, previewItemAt i: Int) -> QLPreviewItem! { selected[i] as NSURL }
        func previewPanel(_ p: QLPreviewPanel!, handle e: NSEvent!) -> Bool {
            guard e.type == .keyDown, let grid else { return false }
            grid.keyDown(with: e)
            return true
        }

        func menu() -> NSMenu? {
            let urls = selected
            guard !urls.isEmpty else { return nil }
            let m = NSMenu()
            let copy = NSMenuItem(title: "Copy to Project", action: nil, keyEquivalent: "")
            copy.submenu = NSMenu()
            for p in library.projects where library.place != .project(p) {
                copy.submenu!.addItem(Item(p.lastPathComponent) { self.library.copy(urls, toProject: p) })
            }
            if !copy.submenu!.items.isEmpty { copy.submenu!.addItem(.separator()) }
            copy.submenu!.addItem(Item("Choose Folder…") {
                if let p = self.library.chooseProject() { self.library.copy(urls, toProject: p) }
            })
            m.addItem(copy)
            if library.currentProject == nil, !library.bins.isEmpty {
                let move = NSMenuItem(title: "Move to Bin", action: nil, keyEquivalent: "")
                move.submenu = NSMenu()
                for b in library.bins {
                    move.submenu!.addItem(Item(b.lastPathComponent) { self.library.add(urls, toFolder: b) })
                }
                move.submenu!.addItem(.separator())
                move.submenu!.addItem(Item("No Bin") { self.library.add(urls, toFolder: self.library.root) })
                m.addItem(move)
            }
            m.addItem(.separator())
            m.addItem(Item("Quick Look") { self.grid?.togglePreview() })
            m.addItem(Item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) })
            if urls.count == 1, let page = Files.source(of: urls[0]) {
                m.addItem(Item("Open Original Page") { NSWorkspace.shared.open(page) })
                m.addItem(Item("Copy Original Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(page.absoluteString, forType: .string)
                })
            }
            m.addItem(.separator())
            m.addItem(Item("Move to Trash") { self.library.trash(urls) })
            return m
        }
    }
}

final class Item: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

/// Stretches columns to fill the width.
final class GridLayout: NSCollectionViewFlowLayout {
    override func prepare() {
        if let w = collectionView?.enclosingScrollView?.contentSize.width, w > 0 {
            let room = w - sectionInset.left - sectionInset.right
            let columns = max(1, floor((room + minimumInteritemSpacing) / (210 + minimumInteritemSpacing)))
            let width = max(120, floor((room - (columns - 1) * minimumInteritemSpacing) / columns))
            let size = NSSize(width: width, height: floor(width * 9 / 16) + 48)
            if itemSize != size { itemSize = size }
        }
        super.prepare()
    }
    override func shouldInvalidateLayout(forBoundsChange b: NSRect) -> Bool {
        b.width != collectionView?.bounds.width
    }
}

final class GridView: NSCollectionView {
    weak var coordinator: ClipGrid.Coordinator?

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = indexPathForItem(at: p) else { return nil }
        if !selectionIndexPaths.contains(i) {
            selectionIndexPaths = [i]
            coordinator?.collectionView(self, didSelectItemsAt: [i])
        }
        return coordinator?.menu()
    }
    override func mouseDown(with e: NSEvent) {
        super.mouseDown(with: e)
        if e.clickCount == 2, indexPathForItem(at: convert(e.locationInWindow, from: nil)) != nil { togglePreview() }
    }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 49: togglePreview()
        case 51, 117: if let c = coordinator, !c.selected.isEmpty { c.library.trash(c.selected) }
        default: super.keyDown(with: e)
        }
    }
    func togglePreview() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.orderOut(nil) }
        else if coordinator?.selected.isEmpty == false {
            window?.makeFirstResponder(self)
            panel.makeKeyAndOrderFront(nil)
        }
    }
    override func acceptsPreviewPanelControl(_ p: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ p: QLPreviewPanel!) { p.dataSource = coordinator; p.delegate = coordinator }
    override func endPreviewPanelControl(_ p: QLPreviewPanel!) { p.dataSource = nil; p.delegate = nil }
}

final class ClipCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("clip")
    private let poster = PosterView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private var task: Task<Void, Never>?

    override func loadView() {
        view = NSView()
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        for v in [poster, name, detail] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            poster.topAnchor.constraint(equalTo: view.topAnchor),
            poster.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            poster.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            poster.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -48),
            name.topAnchor.constraint(equalTo: poster.bottomAnchor, constant: 8),
            name.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
            name.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
            detail.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2),
            detail.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: name.trailingAnchor),
        ])
    }
    override var isSelected: Bool { didSet { poster.selected = isSelected } }
    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { poster.selected = isSelected || highlightState == .forSelection }
    }
    override func prepareForReuse() { super.prepareForReuse(); task?.cancel() }

    func show(_ clip: Clip) {
        task?.cancel()
        name.stringValue = clip.name
        view.toolTip = clip.name
        view.setAccessibilityLabel(clip.name)
        apply(Thumbnails.shared.cached(clip), clip)
        guard Thumbnails.shared.cached(clip) == nil else { return }
        task = Task { [weak self] in
            let e = await Thumbnails.shared.load(clip)
            if !Task.isCancelled { self?.apply(e, clip) }
        }
    }

    private func apply(_ e: Thumbnails.Entry?, _ clip: Clip) {
        poster.set(e?.image, audio: clip.isAudio)
        poster.time = e?.info.map { Self.time($0.duration) }
        var parts: [String] = []
        if let i = e?.info, i.width > 0 { parts.append("\(i.width)×\(i.height)") }
        if let v = e?.info?.video { parts.append(["h264": "H.264", "hevc": "HEVC", "prores": "ProRes", "vp9": "VP9", "av1": "AV1"][v] ?? v.uppercased()) }
        if clip.isAudio { parts.append(clip.url.pathExtension.uppercased()) }
        parts.append(ByteCountFormatter.string(fromByteCount: clip.size, countStyle: .file))
        detail.stringValue = parts.joined(separator: "  ·  ")
    }

    static func time(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

final class PosterView: NSView {
    private let picture = CALayer(), ring = CALayer()
    private let icon = NSImageView()
    private let badge = NSTextField(labelWithString: "")
    var selected = false { didSet { style() } }
    var time: String? { didSet { badge.stringValue = time.map { " \($0) " } ?? ""; badge.isHidden = time == nil } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer!.cornerRadius = 8
        layer!.masksToBounds = true
        picture.contentsGravity = .resizeAspect
        layer!.addSublayer(picture)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 26, weight: .regular)
        badge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        badge.textColor = .white
        badge.wantsLayer = true
        badge.layer!.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        badge.layer!.cornerRadius = 3
        for v in [icon, badge] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            badge.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
        ring.cornerRadius = 8
        ring.zPosition = 10
        layer!.addSublayer(ring)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ image: NSImage?, audio: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.contents = image
        CATransaction.commit()
        icon.image = NSImage(systemSymbolName: audio ? "waveform" : "film", accessibilityDescription: nil)
        icon.isHidden = image != nil
        hasImage = image != nil
        style()
    }
    private var hasImage = false
    private func style() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer!.backgroundColor = hasImage ? NSColor.black.cgColor : NSColor.quaternarySystemFill.cgColor
            ring.borderColor = NSColor.controlAccentColor.cgColor
        }
        ring.borderWidth = selected ? 3 : 0
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); style() }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.frame = bounds; ring.frame = bounds
        CATransaction.commit()
    }
}

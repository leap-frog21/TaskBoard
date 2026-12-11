import AppKit
import Foundation
import SwiftUI

struct GPUHostConfig: Codable, Equatable {
    var alias: String
    var label: String
}

struct BoardConfig: Codable {
    var pageOrder: [String] = [PanelState.gpuPageID]
    var gpuHosts: [GPUHostConfig] = []

    init(pageOrder: [String] = [PanelState.gpuPageID], gpuHosts: [GPUHostConfig] = []) {
        self.pageOrder = pageOrder
        self.gpuHosts = gpuHosts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.pageOrder = try container.decodeIfPresent([String].self, forKey: .pageOrder) ?? [PanelState.gpuPageID]
        self.gpuHosts = try container.decodeIfPresent([GPUHostConfig].self, forKey: .gpuHosts) ?? []
    }
}

enum BoardConfigStore {
    static let directory = URL.applicationSupportDirectory
        .appendingPathComponent("GPULight", isDirectory: true)
    static let fileURL = directory.appendingPathComponent("config.json")
    static let debugLogURL = directory.appendingPathComponent("ssh_debug.log")

    static func load() -> BoardConfig {
        guard let data = try? Data(contentsOf: fileURL),
              let config = try? JSONDecoder().decode(BoardConfig.self, from: data) else {
            return BoardConfig()
        }
        return config
    }

    static func save(_ config: BoardConfig) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: fileURL, options: .atomic)
    }

    static func ensureConfigFileExists() {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? save(BoardConfig())
        }
    }
}

@MainActor
final class PanelState: ObservableObject {
    nonisolated static let gpuPageID = "gpu"

    @Published var pageOrder: [String]
    @Published var selectedPageID: String
    @Published var showingHistory = false
    @Published var isPinned = false
    @Published private(set) var configError: String?

    init() {
        let loaded = BoardConfigStore.load().pageOrder
        let initial = loaded.isEmpty ? [Self.gpuPageID] : loaded
        self.pageOrder = initial
        self.selectedPageID = initial.first ?? Self.gpuPageID
    }

    func syncTasks(_ taskIDs: [String]) {
        let validTasks = Set(taskIDs)
        var seen: Set<String> = []
        var next: [String] = []
        for id in pageOrder {
            guard (id == Self.gpuPageID || validTasks.contains(id)), seen.insert(id).inserted else { continue }
            next.append(id)
        }
        if !seen.contains(Self.gpuPageID) {
            next.insert(Self.gpuPageID, at: 0)
            seen.insert(Self.gpuPageID)
        }
        for id in taskIDs where seen.insert(id).inserted {
            next.append(id)
        }
        if next != pageOrder {
            pageOrder = next
            persist()
        }
        if !next.contains(selectedPageID) {
            selectedPageID = next.first ?? Self.gpuPageID
        }
    }

    func movePageToFront(_ id: String) {
        guard let index = pageOrder.firstIndex(of: id), index > 0 else { return }
        pageOrder.remove(at: index)
        pageOrder.insert(id, at: 0)
        persist()
    }

    func movePageLeft(_ id: String) {
        guard let index = pageOrder.firstIndex(of: id), index > 0 else { return }
        pageOrder.swapAt(index, index - 1)
        persist()
    }

    func movePageRight(_ id: String) {
        guard let index = pageOrder.firstIndex(of: id), index + 1 < pageOrder.count else { return }
        pageOrder.swapAt(index, index + 1)
        persist()
    }

    private func persist() {
        do {
            var config = BoardConfigStore.load()
            config.pageOrder = pageOrder
            try BoardConfigStore.save(config)
            configError = nil
        } catch {
            configError = "当前顺序未保存 · \(error.localizedDescription)"
        }
    }
}

final class WeakWindowRef {
    weak var window: NSWindow?
}

private final class FloatingBoardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PinnedWindowController: NSObject, NSWindowDelegate {
    private var panel: FloatingBoardPanel?
    private var onCloseHandler: (() -> Void)?

    func show<Content: View>(rootView: Content, anchorFrame: NSRect?, onClose: @escaping () -> Void) {
        self.onCloseHandler = onClose
        if let existing = panel {
            existing.contentView = NSHostingView(rootView: rootView)
            existing.orderFrontRegardless()
            existing.makeKey()
            return
        }

        let hostingView = NSHostingView(rootView: rootView)
        let fitting = hostingView.fittingSize
        let size = NSSize(width: max(300, fitting.width), height: max(520, fitting.height))

        let panel = FloatingBoardPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.backgroundColor = .windowBackgroundColor
        panel.delegate = self
        panel.contentView = hostingView

        if let anchorFrame {
            let origin = NSPoint(
                x: anchorFrame.maxX - size.width,
                y: anchorFrame.maxY - size.height
            )
            panel.setFrame(clampedFrame(NSRect(origin: origin, size: size)), display: false)
        } else if let screen = NSScreen.main?.visibleFrame {
            let origin = NSPoint(x: screen.maxX - size.width - 16, y: screen.maxY - size.height - 16)
            panel.setFrame(NSRect(origin: origin, size: size), display: false)
        }

        self.panel = panel
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func close() {
        let current = panel
        panel = nil
        onCloseHandler = nil
        current?.delegate = nil
        current?.orderOut(nil)
        current?.contentView = nil
        current?.close()
    }

    func focus() {
        panel?.orderFrontRegardless()
        panel?.makeKey()
    }

    func windowWillClose(_ notification: Notification) {
        let current = panel
        panel = nil
        let handler = onCloseHandler
        onCloseHandler = nil
        current?.delegate = nil
        current?.contentView = nil
        handler?()
    }

    private func clampedFrame(_ frame: NSRect) -> NSRect {
        let screenFrame = (NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main)?.visibleFrame
        guard let visible = screenFrame else { return frame }
        var result = frame
        if result.maxX > visible.maxX { result.origin.x = visible.maxX - result.width }
        if result.minX < visible.minX { result.origin.x = visible.minX }
        if result.maxY > visible.maxY { result.origin.y = visible.maxY - result.height }
        if result.minY < visible.minY { result.origin.y = visible.minY }
        return result
    }
}

private final class WindowObserverView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}

struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowObserverView()
        view.onWindowChange = onResolve
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let observer = nsView as? WindowObserverView else { return }
        observer.onWindowChange = onResolve
        onResolve(observer.window)
    }
}

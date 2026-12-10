import AppKit
import Foundation
import SwiftUI

struct BoardConfig: Codable {
    var pageOrder: [String] = [PanelState.gpuPageID]
}

enum BoardConfigStore {
    private static let directory = URL.applicationSupportDirectory
        .appendingPathComponent("GPULight", isDirectory: true)
    static let fileURL = directory.appendingPathComponent("config.json")

    static func load() -> BoardConfig {
        guard let data = try? Data(contentsOf: fileURL),
              let config = try? JSONDecoder().decode(BoardConfig.self, from: data) else {
            return BoardConfig()
        }
        return config
    }

    static func save(_ config: BoardConfig) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(config).write(to: fileURL, options: .atomic)
        } catch {
            // 配置写入失败不阻断面板展示。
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

    func movePage(_ sourceID: String, to targetID: String) {
        guard sourceID != targetID,
              let fromIndex = pageOrder.firstIndex(of: sourceID),
              let toIndex = pageOrder.firstIndex(of: targetID) else { return }
        let item = pageOrder.remove(at: fromIndex)
        pageOrder.insert(item, at: toIndex)
        persist()
    }

    private func persist() {
        BoardConfigStore.save(BoardConfig(pageOrder: pageOrder))
    }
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
        current?.orderOut(nil)
        current?.close()
    }

    func focus() {
        panel?.orderFrontRegardless()
        panel?.makeKey()
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
        let handler = onCloseHandler
        onCloseHandler = nil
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

struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            onResolve(view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            onResolve(nsView.window)
        }
    }
}

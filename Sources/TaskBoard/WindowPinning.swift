import AppKit
import SwiftUI
import TaskBoardCore

final class WeakWindowRef {
    weak var window: NSWindow?
}

private final class FloatingBoardPanel: NSPanel {
    var allowsKeyForTextInput = false
    override var canBecomeKey: Bool { allowsKeyForTextInput }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PinnedWindowController: NSObject, NSWindowDelegate {
    private var panel: FloatingBoardPanel?
    private var onCloseHandler: (() -> Void)?

    private var frameHandler: ((NSRect) -> Void)?
    var frame: NSRect? { panel?.frame }

    func setAllowsKeyForTextInput(_ allowed: Bool) {
        panel?.allowsKeyForTextInput = allowed
        if !allowed && panel?.isKeyWindow == true { panel?.resignKey() }
    }

    func windowDidMove(_ notification: Notification) {
        if let panel { frameHandler?(panel.frame) }
    }

    func windowDidResize(_ notification: Notification) {
        if let panel { frameHandler?(panel.frame) }
    }

    func show<Content: View>(rootView: Content, anchorFrame: NSRect?, savedConfig: PinnedWindowConfig?,
                             onFrameChange: @escaping (NSRect) -> Void, onClose: @escaping () -> Void) {
        frameHandler = onFrameChange
        self.onCloseHandler = onClose
        if let existing = panel {
            existing.contentView = NSHostingView(rootView: rootView)
            existing.orderFrontRegardless()
            return
        }

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        let size = NSSize(width: 316, height: 540)

        let panel = FloatingBoardPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.minSize = NSSize(width: 300, height: 420)
        panel.maxSize = NSSize(width: 480, height: 820)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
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

        if let savedConfig, let x = savedConfig.originX, let y = savedConfig.originY,
           let w = savedConfig.width, let h = savedConfig.height,
           [x, y, w, h].allSatisfy(\.isFinite), w > 0, h > 0 {
            let saved = NSRect(x: x, y: y, width: min(480, max(300, w)), height: min(820, max(420, h)))
            panel.setFrame(clampedFrame(saved), display: false)
        } else if let anchorFrame {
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
    }

    func close() {
        let current = panel
        panel = nil
        frameHandler = nil
        onCloseHandler = nil
        current?.delegate = nil
        current?.orderOut(nil)
        current?.contentView = nil
        current?.close()
    }

    func focus() {
        panel?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        let current = panel
        panel = nil
        let handler = onCloseHandler
        frameHandler = nil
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
    var onWindowPresent: ((NSWindow) -> Void)?
    private weak var observedWindow: NSWindow?

    deinit {
        stopObserving()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateObservedWindow(window)
        onWindowChange?(window)
        if let window, window.isVisible, window.isKeyWindow {
            schedulePresent(for: window)
        }
    }

    private func updateObservedWindow(_ nextWindow: NSWindow?) {
        guard observedWindow !== nextWindow else { return }
        stopObserving()
        observedWindow = nextWindow
        guard let nextWindow else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: nextWindow
        )
    }

    private func stopObserving() {
        guard let observedWindow else { return }
        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didBecomeKeyNotification,
            object: observedWindow
        )
        self.observedWindow = nil
    }

    @objc private func handleWindowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window.isVisible else { return }
        schedulePresent(for: window)
    }

    private func schedulePresent(for window: NSWindow) {
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window.isVisible else { return }
            self.onWindowPresent?(window)
        }
    }
}

struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void
    var onWindowPresent: ((NSWindow) -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = WindowObserverView()
        view.onWindowChange = onResolve
        view.onWindowPresent = onWindowPresent
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let observer = nsView as? WindowObserverView else { return }
        observer.onWindowChange = onResolve
        observer.onWindowPresent = onWindowPresent
        onResolve(observer.window)
    }
}

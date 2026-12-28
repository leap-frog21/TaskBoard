import AppKit
import SwiftUI
import TaskBoardCore

final class WeakWindowRef {
    weak var window: NSWindow?
}

enum BoardWindowSizing {
    static let defaultSize = NSSize(width: 316, height: 480)
    static let minSize = NSSize(width: 276, height: 320)
    static let maxSize = NSSize(width: 460, height: 760)

    static func clampedSize(_ size: NSSize) -> NSSize {
        NSSize(
            width: min(maxSize.width, max(minSize.width, size.width)),
            height: min(maxSize.height, max(minSize.height, size.height))
        )
    }

    static func clampedFrame(_ frame: NSRect, on preferredScreen: NSScreen? = nil) -> NSRect {
        let screenFrame = (preferredScreen
            ?? NSScreen.screens.first { $0.frame.intersects(frame) }
            ?? NSScreen.main)?.visibleFrame
        guard let visible = screenFrame else { return frame }
        var result = frame
        let clamped = clampedSize(result.size)
        let maxAvailW = max(160, visible.width - 8)
        let maxAvailH = max(200, visible.height - 8)
        result.size = NSSize(
            width: min(clamped.width, maxAvailW),
            height: min(clamped.height, maxAvailH)
        )
        if result.maxX > visible.maxX - 4 { result.origin.x = visible.maxX - result.width - 4 }
        if result.minX < visible.minX + 4 { result.origin.x = visible.minX + 4 }
        if result.minY < visible.minY + 4 { result.origin.y = visible.minY + 4 }
        if result.maxY > visible.maxY - 4 { result.origin.y = visible.maxY - result.height - 4 }
        return result
    }
}

// MARK: - Borderless Edge & Corner Resize Overlay (Works on Non-Activating Glass Panels)

private struct ResizeEdges: OptionSet {
    let rawValue: Int
    static let left = ResizeEdges(rawValue: 1 << 0)
    static let right = ResizeEdges(rawValue: 1 << 1)
    static let top = ResizeEdges(rawValue: 1 << 2)
    static let bottom = ResizeEdges(rawValue: 1 << 3)
}

private final class BorderlessResizeOverlayView: NSView {
    var onFrameChanged: ((NSRect) -> Void)?

    private let edgeThickness: CGFloat = 7
    private let cornerSize: CGFloat = 18
    private var activeEdges: ResizeEdges = []
    private var dragStartMouse: NSPoint = .zero
    private var dragStartFrame: NSRect = .zero
    private var trackingAreaRef: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func edges(at point: NSPoint) -> ResizeEdges {
        guard bounds.contains(point) else { return [] }
        let nearLeft = point.x <= edgeThickness
        let nearRight = point.x >= bounds.width - edgeThickness
        let nearBottom = point.y <= edgeThickness
        let nearTop = point.y >= bounds.height - edgeThickness

        let inCornerLeft = point.x <= cornerSize
        let inCornerRight = point.x >= bounds.width - cornerSize
        let inCornerBottom = point.y <= cornerSize
        let inCornerTop = point.y >= bounds.height - cornerSize

        var result: ResizeEdges = []
        if inCornerLeft && inCornerBottom { return [.left, .bottom] }
        if inCornerRight && inCornerBottom { return [.right, .bottom] }
        if inCornerLeft && inCornerTop { return [.left, .top] }
        if inCornerRight && inCornerTop { return [.right, .top] }

        if nearLeft { result.insert(.left) }
        if nearRight { result.insert(.right) }
        if nearBottom { result.insert(.bottom) }
        if nearTop { result.insert(.top) }
        return result
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return edges(at: local).isEmpty ? nil : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        updateCursor(for: edges(at: local))
    }

    override func mouseExited(with event: NSEvent) {
        if activeEdges.isEmpty {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let hit = edges(at: local)
        guard !hit.isEmpty, let window else { return }
        activeEdges = hit
        dragStartMouse = NSEvent.mouseLocation
        dragStartFrame = window.frame
        updateCursor(for: hit)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !activeEdges.isEmpty, let window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - dragStartMouse.x
        let dy = current.y - dragStartMouse.y

        var frame = dragStartFrame
        let minW = BoardWindowSizing.minSize.width
        let maxW = BoardWindowSizing.maxSize.width
        let minH = BoardWindowSizing.minSize.height
        let maxH = BoardWindowSizing.maxSize.height

        if activeEdges.contains(.right) {
            frame.size.width = min(maxW, max(minW, dragStartFrame.width + dx))
        } else if activeEdges.contains(.left) {
            let newW = min(maxW, max(minW, dragStartFrame.width - dx))
            frame.origin.x = dragStartFrame.maxX - newW
            frame.size.width = newW
        }

        if activeEdges.contains(.top) {
            frame.size.height = min(maxH, max(minH, dragStartFrame.height + dy))
        } else if activeEdges.contains(.bottom) {
            let newH = min(maxH, max(minH, dragStartFrame.height - dy))
            frame.origin.y = dragStartFrame.maxY - newH
            frame.size.height = newH
        }

        window.setFrame(frame, display: true)
        onFrameChanged?(frame)
    }

    override func mouseUp(with event: NSEvent) {
        guard !activeEdges.isEmpty else { return }
        activeEdges = []
        if let window {
            onFrameChanged?(window.frame)
        }
        NSCursor.arrow.set()
    }

    private func updateCursor(for edges: ResizeEdges) {
        if edges.isEmpty {
            NSCursor.arrow.set()
            return
        }
        let hasH = edges.contains(.left) || edges.contains(.right)
        let hasV = edges.contains(.top) || edges.contains(.bottom)
        if hasH && !hasV {
            NSCursor.resizeLeftRight.set()
        } else if hasV && !hasH {
            NSCursor.resizeUpDown.set()
        } else {
            // Diagonal corner: use crosshair-like or standard left-right fallback cleanly
            NSCursor.crosshair.set()
        }
    }
}

/// Hosts an `NSHostingView` strictly inside `panel.frame` (never allowing SwiftUI
/// intrinsic size or `NSGlassEffectView` to auto-expand the window to `maxSize`),
/// with a transparent edge/corner resize overlay on top.
private final class BoardPanelContainerView: NSView {
    private var hostingView: NSView?
    private let resizeOverlay = BorderlessResizeOverlayView()

    var onFrameChanged: ((NSRect) -> Void)? {
        didSet { resizeOverlay.onFrameChanged = onFrameChanged }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        resizeOverlay.frame = bounds
        resizeOverlay.autoresizingMask = [.width, .height]
        addSubview(resizeOverlay)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setRootView<Content: View>(_ rootView: Content) {
        hostingView?.removeFromSuperview()
        let host = NSHostingView(rootView: rootView)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = true
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(host, positioned: .below, relativeTo: resizeOverlay)
        hostingView = host
    }
}

// MARK: - Panel Subclasses

private final class FloatingBoardPanel: NSPanel {
    var allowsKeyForTextInput = false
    override var canBecomeKey: Bool { allowsKeyForTextInput }
    override var canBecomeMain: Bool { false }
}

private final class DropdownBoardPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Unpinned Liquid Glass Dropdown Panel Controller

@MainActor
final class DropdownPanelController: NSObject {
    private var panel: DropdownBoardPanel?
    private var container: BoardPanelContainerView?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private weak var anchorWindow: NSWindow?
    private var sizeChangeHandler: ((NSSize) -> Void)?

    var isVisible: Bool { panel?.isVisible == true }
    var frame: NSRect? { panel?.frame }

    func applyAppearance(_ appearance: BoardAppearance) {
        panel?.appearance = appearance.nsAppearance
    }

    func show<Content: View>(
        rootView: Content,
        appearance: BoardAppearance,
        preferredSize: NSSize?,
        anchorRect: NSRect?,
        anchorWindow: NSWindow?,
        onSizeChange: @escaping (NSSize) -> Void
    ) {
        self.anchorWindow = anchorWindow
        self.sizeChangeHandler = onSizeChange
        let size = BoardWindowSizing.clampedSize(preferredSize ?? BoardWindowSizing.defaultSize)
        let targetFrame = computeDropdownFrame(size: size, anchorRect: anchorRect)

        let targetPanel: DropdownBoardPanel
        if let existing = panel, let existingContainer = container {
            targetPanel = existing
            targetPanel.appearance = appearance.nsAppearance
            existingContainer.onFrameChanged = { [weak self] frame in
                self?.sizeChangeHandler?(frame.size)
            }
            existingContainer.setRootView(rootView)
            targetPanel.setFrame(targetFrame, display: true)
        } else {
            let p = DropdownBoardPanel(
                contentRect: targetFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.minSize = BoardWindowSizing.minSize
            p.maxSize = BoardWindowSizing.maxSize
            p.isFloatingPanel = true
            p.level = .popUpMenu
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isReleasedWhenClosed = false
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.appearance = appearance.nsAppearance
            p.onEscape = { [weak self] in self?.hide() }

            let c = BoardPanelContainerView(frame: NSRect(origin: .zero, size: targetFrame.size))
            c.onFrameChanged = { [weak self] frame in
                self?.sizeChangeHandler?(frame.size)
            }
            c.setRootView(rootView)
            p.contentView = c
            self.panel = p
            self.container = c
            targetPanel = p
        }

        NSApp.activate(ignoringOtherApps: true)
        targetPanel.makeKeyAndOrderFront(nil)
        installDismissMonitors()
    }

    func hide() {
        removeDismissMonitors()
        panel?.orderOut(nil)
    }

    func close() {
        removeDismissMonitors()
        let current = panel
        panel = nil
        container = nil
        sizeChangeHandler = nil
        current?.orderOut(nil)
        current?.contentView = nil
        current?.close()
    }

    private func computeDropdownFrame(size: NSSize, anchorRect: NSRect?) -> NSRect {
        let screen = anchorRect.flatMap { rect in
            NSScreen.screens.first { $0.frame.intersects(rect) }
        } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let origin: NSPoint
        if let anchorRect {
            let x = anchorRect.midX - size.width / 2
            let y = min(anchorRect.minY, visible.maxY) - size.height - 6
            origin = NSPoint(x: x, y: y)
        } else {
            origin = NSPoint(x: visible.maxX - size.width - 12, y: visible.maxY - size.height - 6)
        }

        return BoardWindowSizing.clampedFrame(NSRect(origin: origin, size: size), on: screen)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, NSApp.modalWindow == nil else { return }
                let loc = NSEvent.mouseLocation
                if let panelFrame = self.panel?.frame, panelFrame.contains(loc) { return }
                if let barFrame = self.anchorWindow?.frame, barFrame.contains(loc) { return }
                self.hide()
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible, NSApp.modalWindow == nil else { return event }
            let targetWindow = event.window
            if targetWindow === self.panel || targetWindow === self.anchorWindow {
                return event
            }
            if let targetWindow, targetWindow.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
                return event
            }
            self.hide()
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, NSApp.modalWindow == nil else { return }
                self.hide()
            }
        }
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }
}

// MARK: - Pinned Floating Panel Controller

@MainActor
final class PinnedWindowController: NSObject, NSWindowDelegate {
    private var panel: FloatingBoardPanel?
    private var container: BoardPanelContainerView?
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

    func applyAppearance(_ appearance: BoardAppearance) {
        panel?.appearance = appearance.nsAppearance
    }

    func show<Content: View>(rootView: Content, appearance: BoardAppearance, anchorFrame: NSRect?, savedConfig: PinnedWindowConfig?,
                             onFrameChange: @escaping (NSRect) -> Void, onClose: @escaping () -> Void) {
        frameHandler = onFrameChange
        self.onCloseHandler = onClose
        if let existing = panel, let existingContainer = container {
            existing.appearance = appearance.nsAppearance
            existingContainer.onFrameChanged = onFrameChange
            existingContainer.setRootView(rootView)
            existing.orderFrontRegardless()
            return
        }

        let targetFrame = computeInitialFrame(anchorFrame: anchorFrame, savedConfig: savedConfig)

        let panel = FloatingBoardPanel(
            contentRect: targetFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.minSize = BoardWindowSizing.minSize
        panel.maxSize = BoardWindowSizing.maxSize
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = appearance.nsAppearance
        panel.delegate = self

        let c = BoardPanelContainerView(frame: NSRect(origin: .zero, size: targetFrame.size))
        c.onFrameChanged = { [weak self] frame in
            self?.frameHandler?(frame)
        }
        c.setRootView(rootView)
        panel.contentView = c
        panel.setFrame(targetFrame, display: false)

        self.panel = panel
        self.container = c
        panel.orderFrontRegardless()
    }

    private func computeInitialFrame(anchorFrame: NSRect?, savedConfig: PinnedWindowConfig?) -> NSRect {
        let defaultSize = BoardWindowSizing.defaultSize
        if let savedConfig,
           let x = savedConfig.originX, let y = savedConfig.originY,
           let w = savedConfig.width, let h = savedConfig.height,
           [x, y, w, h].allSatisfy(\.isFinite), w > 0, h > 0 {
            let size = BoardWindowSizing.clampedSize(NSSize(width: w, height: h))
            return BoardWindowSizing.clampedFrame(NSRect(origin: NSPoint(x: x, y: y), size: size))
        }
        if let anchorFrame {
            let size = BoardWindowSizing.clampedSize(anchorFrame.size)
            return BoardWindowSizing.clampedFrame(NSRect(origin: anchorFrame.origin, size: size))
        }
        if let screen = NSScreen.main?.visibleFrame {
            let origin = NSPoint(x: screen.maxX - defaultSize.width - 16, y: screen.maxY - defaultSize.height - 16)
            return BoardWindowSizing.clampedFrame(NSRect(origin: origin, size: defaultSize))
        }
        return NSRect(origin: .zero, size: defaultSize)
    }

    func close() {
        let current = panel
        panel = nil
        container = nil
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
        container = nil
        let handler = onCloseHandler
        frameHandler = nil
        onCloseHandler = nil
        current?.delegate = nil
        current?.contentView = nil
        handler?()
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

import AppKit
import SwiftUI
import TaskBoardCore

final class WeakWindowRef {
    weak var window: NSWindow?
}

enum BoardWindowSizing {
    static let cornerRadius: CGFloat = 34
    static let defaultSize = NSSize(width: 316, height: 480)
    static let minSize = NSSize(width: 276, height: 320)
    static let maxSize = NSSize(width: 560, height: 900)

    static func clampedSize(_ size: NSSize) -> NSSize {
        NSSize(
            width: min(maxSize.width, max(minSize.width, size.width)),
            height: min(maxSize.height, max(minSize.height, size.height))
        )
    }

    static func bestScreen(for frame: NSRect) -> NSScreen? {
        let center = NSPoint(x: frame.midX, y: frame.midY)
        if let containing = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
            return containing
        }
        var best: NSScreen?
        var bestArea: CGFloat = 0
        for screen in NSScreen.screens {
            let intersection = screen.frame.intersection(frame)
            if !intersection.isNull && !intersection.isEmpty {
                let area = intersection.width * intersection.height
                if area > bestArea {
                    bestArea = area
                    best = screen
                }
            }
        }
        return best ?? NSScreen.main ?? NSScreen.screens.first
    }

    static func clampedFrame(_ frame: NSRect, on preferredScreen: NSScreen? = nil) -> NSRect {
        let screenFrame = (preferredScreen ?? bestScreen(for: frame))?.visibleFrame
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

// MARK: - Window Drag Helper (Works on Non-Activating Borderless Panels)

private enum WindowDragSession {
    @MainActor
    static func run(for window: NSWindow, onComplete: ((NSRect) -> Void)? = nil) {
        let startMouse = NSEvent.mouseLocation
        let startOrigin = window.frame.origin
        var moved = false

        let floatingPanel = window as? FloatingBoardPanel
        floatingPanel?.isInteractingWithFrame = true
        defer { floatingPanel?.isInteractingWithFrame = false }

        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { trackEvent, stop in
            guard let trackEvent else {
                stop.pointee = true
                return
            }
            switch trackEvent.type {
            case .leftMouseDragged:
                let current = NSEvent.mouseLocation
                let dx = current.x - startMouse.x
                let dy = current.y - startMouse.y
                if !moved && (abs(dx) > 1.0 || abs(dy) > 1.0) {
                    moved = true
                }
                if moved {
                    var targetOrigin = NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
                    let probe = NSRect(origin: targetOrigin, size: window.frame.size)
                    if let pointerScreen = NSScreen.screens.first(where: { $0.frame.contains(current) })
                        ?? BoardWindowSizing.bestScreen(for: probe) {
                        let hasScreenAbove = NSScreen.screens.contains { other in
                            other !== pointerScreen
                                && other.frame.minY >= pointerScreen.frame.maxY - 2
                                && other.frame.maxX > probe.minX
                                && other.frame.minX < probe.maxX
                        }
                        if !hasScreenAbove {
                            let visible = pointerScreen.visibleFrame
                            if targetOrigin.y + window.frame.height > visible.maxY - 2 {
                                targetOrigin.y = visible.maxY - window.frame.height - 2
                            }
                        }
                    }
                    window.setFrameOrigin(targetOrigin)
                }
            case .leftMouseUp:
                stop.pointee = true
            default:
                break
            }
        }

        if moved {
            let releaseScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? BoardWindowSizing.bestScreen(for: window.frame)
            let clamped = BoardWindowSizing.clampedFrame(window.frame, on: releaseScreen)
            if clamped != window.frame {
                window.setFrame(clamped, display: true)
            }
            if let onComplete {
                onComplete(window.frame)
            } else {
                floatingPanel?.notifyFrameChanged()
            }
        }
    }
}

private final class WindowDragNSView: NSView {
    var isDragEnabled = true

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isDragEnabled }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isDragEnabled else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard isDragEnabled, let window else {
            super.mouseDown(with: event)
            return
        }
        WindowDragSession.run(for: window)
    }
}

struct WindowDragHandle: NSViewRepresentable {
    var enabled: Bool = true
    var tooltip: String? = nil

    func makeNSView(context: Context) -> NSView {
        let view = WindowDragNSView()
        view.isDragEnabled = enabled
        view.toolTip = enabled ? tooltip : nil
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let dragView = nsView as? WindowDragNSView else { return }
        dragView.isDragEnabled = enabled
        dragView.toolTip = enabled ? tooltip : nil
    }
}

// MARK: - Borderless Edge & Corner Resize + Gutter Drag Overlay (Works on Non-Activating Glass Panels)

private struct ResizeEdges: OptionSet, Equatable {
    let rawValue: Int
    static let left = ResizeEdges(rawValue: 1 << 0)
    static let right = ResizeEdges(rawValue: 1 << 1)
    static let top = ResizeEdges(rawValue: 1 << 2)
    static let bottom = ResizeEdges(rawValue: 1 << 3)
}

private final class BorderlessResizeOverlayView: NSView {
    var onFrameChanged: ((NSRect) -> Void)?
    var allowsWindowDrag = false

    private let edgeThickness: CGFloat = 10
    private let outerPaddingWidth: CGFloat = 16
    private let cornerRadius: CGFloat = BoardWindowSizing.cornerRadius
    // Concentric with the 34pt glass corner: keeps a 12.5pt curved grab band
    // while staying strictly outside the 16pt-inset corner icon buttons (d <= 20.1).
    private let cornerBandInnerRadius: CGFloat = 21.5
    private let cornerAngleThreshold: CGFloat = 8.0

    private var hoveredEdges: ResizeEdges = []
    private var activeEdges: ResizeEdges = []
    private var trackingAreaRef: NSTrackingArea?

    private var displayedEdges: ResizeEdges {
        activeEdges.isEmpty ? hoveredEdges : activeEdges
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func edges(at point: NSPoint) -> ResizeEdges {
        guard bounds.contains(point) else { return [] }
        let w = bounds.width
        let h = bounds.height
        let r = min(cornerRadius, min(w, h) / 2)

        // Check 4 rounded corner quadrants using concentric distance from each 34pt arc center
        if point.x < r && point.y < r {
            let ax = r - point.x
            let ay = r - point.y
            if hypot(ax, ay) >= cornerBandInnerRadius {
                if ax >= cornerAngleThreshold && ay >= cornerAngleThreshold { return [.left, .bottom] }
                if point.y <= edgeThickness { return [.bottom] }
                if point.x <= edgeThickness { return [.left] }
            }
            return []
        }
        if point.x > w - r && point.y < r {
            let ax = point.x - (w - r)
            let ay = r - point.y
            if hypot(ax, ay) >= cornerBandInnerRadius {
                if ax >= cornerAngleThreshold && ay >= cornerAngleThreshold { return [.right, .bottom] }
                if point.y <= edgeThickness { return [.bottom] }
                if point.x >= w - edgeThickness { return [.right] }
            }
            return []
        }
        if point.x < r && point.y > h - r {
            let ax = r - point.x
            let ay = point.y - (h - r)
            if hypot(ax, ay) >= cornerBandInnerRadius {
                if ax >= cornerAngleThreshold && ay >= cornerAngleThreshold { return [.left, .top] }
                if point.y >= h - edgeThickness { return [.top] }
                if point.x <= edgeThickness { return [.left] }
            }
            return []
        }
        if point.x > w - r && point.y > h - r {
            let ax = point.x - (w - r)
            let ay = point.y - (h - r)
            if hypot(ax, ay) >= cornerBandInnerRadius {
                if ax >= cornerAngleThreshold && ay >= cornerAngleThreshold { return [.right, .top] }
                if point.y >= h - edgeThickness { return [.top] }
                if point.x >= w - edgeThickness { return [.right] }
            }
            return []
        }

        // Straight edges outside the corner quadrants
        var result: ResizeEdges = []
        if point.x <= edgeThickness { result.insert(.left) }
        if point.x >= w - edgeThickness { result.insert(.right) }
        if point.y <= edgeThickness { result.insert(.bottom) }
        if point.y >= h - edgeThickness { result.insert(.top) }
        return result
    }

    private func isInDragGutter(at point: NSPoint) -> Bool {
        guard allowsWindowDrag, bounds.contains(point) else { return false }
        let w = bounds.width
        let h = bounds.height
        let r = min(cornerRadius, min(w, h) / 2)
        // Only claim the 10..16pt straight-side padding gutter where zero controls exist
        let inHorizontalMid = point.x >= r && point.x <= w - r
        let inVerticalMid = point.y >= r && point.y <= h - r
        if inHorizontalMid && (point.y <= outerPaddingWidth || point.y >= h - outerPaddingWidth) {
            return true
        }
        if inVerticalMid && (point.x <= outerPaddingWidth || point.x >= w - outerPaddingWidth) {
            return true
        }
        return false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !edges(at: local).isEmpty { return self }
        if isInDragGutter(at: local) { return self }
        return nil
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
        let next = edges(at: local)
        let previous = hoveredEdges
        if next != previous {
            hoveredEdges = next
            needsDisplay = true
        }
        if !next.isEmpty {
            cursor(for: next).set()
        } else if !previous.isEmpty {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard activeEdges.isEmpty else { return }
        if !hoveredEdges.isEmpty {
            hoveredEdges = []
            needsDisplay = true
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let local = convert(event.locationInWindow, from: nil)
        let hit = edges(at: local)

        if hit.isEmpty {
            if isInDragGutter(at: local) {
                WindowDragSession.run(for: window) { [weak self] finalFrame in
                    self?.onFrameChanged?(finalFrame)
                }
            }
            return
        }

        activeEdges = hit
        hoveredEdges = hit
        needsDisplay = true

        let dragStartMouse = NSEvent.mouseLocation
        let dragStartFrame = window.frame
        let screenVisible = BoardWindowSizing.bestScreen(for: dragStartFrame)?.visibleFrame
        let minW = BoardWindowSizing.minSize.width
        let minH = BoardWindowSizing.minSize.height
        let maxW: CGFloat = {
            let cap = BoardWindowSizing.maxSize.width
            guard let screenVisible else { return cap }
            return min(cap, max(minW, screenVisible.width - 8))
        }()
        let maxH: CGFloat = {
            let cap = BoardWindowSizing.maxSize.height
            guard let screenVisible else { return cap }
            return min(cap, max(minH, screenVisible.height - 8))
        }()

        let floatingPanel = window as? FloatingBoardPanel
        floatingPanel?.isInteractingWithFrame = true
        cursor(for: hit).push()
        defer {
            NSCursor.pop()
            floatingPanel?.isInteractingWithFrame = false
            activeEdges = []
            let postLocal = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            hoveredEdges = edges(at: postLocal)
            needsDisplay = true
            if !hoveredEdges.isEmpty {
                cursor(for: hoveredEdges).set()
            } else {
                NSCursor.arrow.set()
            }
        }

        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { trackEvent, stop in
            guard let trackEvent else {
                stop.pointee = true
                return
            }
            switch trackEvent.type {
            case .leftMouseDragged:
                let current = NSEvent.mouseLocation
                let dx = current.x - dragStartMouse.x
                let dy = current.y - dragStartMouse.y

                var frame = dragStartFrame

                if hit.contains(.right) {
                    var newW = min(maxW, max(minW, dragStartFrame.width + dx))
                    if let visible = screenVisible {
                        newW = min(newW, max(minW, visible.maxX - 2 - dragStartFrame.minX))
                    }
                    frame.size.width = newW
                } else if hit.contains(.left) {
                    var newW = min(maxW, max(minW, dragStartFrame.width - dx))
                    if let visible = screenVisible {
                        newW = min(newW, max(minW, dragStartFrame.maxX - (visible.minX + 2)))
                    }
                    frame.origin.x = dragStartFrame.maxX - newW
                    frame.size.width = newW
                }

                if hit.contains(.top) {
                    var newH = min(maxH, max(minH, dragStartFrame.height + dy))
                    if let visible = screenVisible {
                        newH = min(newH, max(minH, visible.maxY - 2 - dragStartFrame.minY))
                    }
                    frame.size.height = newH
                } else if hit.contains(.bottom) {
                    var newH = min(maxH, max(minH, dragStartFrame.height - dy))
                    if let visible = screenVisible {
                        newH = min(newH, max(minH, dragStartFrame.maxY - (visible.minY + 2)))
                    }
                    frame.origin.y = dragStartFrame.maxY - newH
                    frame.size.height = newH
                }

                window.setFrame(frame, display: true)
            case .leftMouseUp:
                stop.pointee = true
            default:
                break
            }
        }

        if let onFrameChanged {
            onFrameChanged(window.frame)
        } else {
            floatingPanel?.notifyFrameChanged()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let edges = displayedEdges
        guard !edges.isEmpty else { return }

        let isActive = !activeEdges.isEmpty
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let strokeColor: NSColor = isDark
            ? NSColor.white.withAlphaComponent(isActive ? 0.56 : 0.34)
            : NSColor.black.withAlphaComponent(isActive ? 0.34 : 0.20)
        strokeColor.setStroke()
        strokeColor.setFill()

        let w = bounds.width
        let h = bounds.height
        let r = min(cornerRadius, min(w, h) / 2)
        let arcRadius = max(8, r - 5.5)
        let lineWidth: CGFloat = isActive ? 3.0 : 2.5

        let isCorner = (edges.contains(.left) || edges.contains(.right))
            && (edges.contains(.top) || edges.contains(.bottom))

        if isCorner {
            let path = NSBezierPath()
            path.lineWidth = lineWidth
            path.lineCapStyle = .round

            if edges.contains(.left) && edges.contains(.bottom) {
                path.appendArc(withCenter: NSPoint(x: r, y: r), radius: arcRadius, startAngle: 202, endAngle: 248)
            } else if edges.contains(.right) && edges.contains(.bottom) {
                path.appendArc(withCenter: NSPoint(x: w - r, y: r), radius: arcRadius, startAngle: 292, endAngle: 338)
            } else if edges.contains(.left) && edges.contains(.top) {
                path.appendArc(withCenter: NSPoint(x: r, y: h - r), radius: arcRadius, startAngle: 112, endAngle: 158)
            } else if edges.contains(.right) && edges.contains(.top) {
                path.appendArc(withCenter: NSPoint(x: w - r, y: h - r), radius: arcRadius, startAngle: 22, endAngle: 68)
            }
            path.stroke()
            return
        }

        let inset: CGFloat = 4.5
        if edges.contains(.left) || edges.contains(.right) {
            let pillH = min(56, max(28, (h - r * 2) * 0.24))
            let x = edges.contains(.left) ? inset : (w - inset - lineWidth)
            let rect = NSRect(x: x, y: (h - pillH) / 2, width: lineWidth, height: pillH)
            NSBezierPath(roundedRect: rect, xRadius: lineWidth / 2, yRadius: lineWidth / 2).fill()
        } else if edges.contains(.top) || edges.contains(.bottom) {
            let pillW = min(56, max(28, (w - r * 2) * 0.24))
            let y = edges.contains(.bottom) ? inset : (h - inset - lineWidth)
            let rect = NSRect(x: (w - pillW) / 2, y: y, width: pillW, height: lineWidth)
            NSBezierPath(roundedRect: rect, xRadius: lineWidth / 2, yRadius: lineWidth / 2).fill()
        }
    }

    private func cursor(for edges: ResizeEdges) -> NSCursor {
        #if compiler(>=6.0)
        if #available(macOS 15.0, *) {
            if edges == [.left] { return .frameResize(position: .left, directions: .all) }
            if edges == [.right] { return .frameResize(position: .right, directions: .all) }
            if edges == [.top] { return .frameResize(position: .top, directions: .all) }
            if edges == [.bottom] { return .frameResize(position: .bottom, directions: .all) }
            if edges == [.left, .top] { return .frameResize(position: .topLeft, directions: .all) }
            if edges == [.right, .top] { return .frameResize(position: .topRight, directions: .all) }
            if edges == [.left, .bottom] { return .frameResize(position: .bottomLeft, directions: .all) }
            if edges == [.right, .bottom] { return .frameResize(position: .bottomRight, directions: .all) }
        }
        #endif
        let hasH = edges.contains(.left) || edges.contains(.right)
        let hasV = edges.contains(.top) || edges.contains(.bottom)
        if hasH && !hasV { return .resizeLeftRight }
        if hasV && !hasH { return .resizeUpDown }
        return .crosshair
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

    var allowsWindowDrag: Bool {
        get { resizeOverlay.allowsWindowDrag }
        set { resizeOverlay.allowsWindowDrag = newValue }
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
    var isInteractingWithFrame = false
    var onManualFrameChange: ((NSRect) -> Void)?

    override var canBecomeKey: Bool { allowsKeyForTextInput }
    override var canBecomeMain: Bool { false }

    func notifyFrameChanged() {
        onManualFrameChange?(frame)
    }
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
        if let panel, !panel.isInteractingWithFrame { frameHandler?(panel.frame) }
    }

    func windowDidResize(_ notification: Notification) {
        if let panel, !panel.isInteractingWithFrame { frameHandler?(panel.frame) }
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
            existing.onManualFrameChange = onFrameChange
            existingContainer.allowsWindowDrag = true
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
        panel.onManualFrameChange = { [weak self] frame in
            self?.frameHandler?(frame)
        }

        let c = BoardPanelContainerView(frame: NSRect(origin: .zero, size: targetFrame.size))
        c.allowsWindowDrag = true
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
        current?.onManualFrameChange = nil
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
        current?.onManualFrameChange = nil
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

import AppKit
import SwiftUI
import TaskBoardCore

struct BoardTabItem: Identifiable, Equatable {
    let id: String
    let title: String
    let count: Int?
    let statusColor: Color?
}

// MARK: - 顶部页签交互视图（支持非激活浮窗单击与右键排序）

private final class TabClickNSView: NSView {
    var onSelect: (() -> Void)?
    var onMoveToFront: (() -> Void)?
    var onMoveLeft: (() -> Void)?
    var onMoveRight: (() -> Void)?
    var canMoveLeft = false
    var canMoveRight = false

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard canMoveLeft || canMoveRight else { return nil }
        let menu = NSMenu()
        if canMoveLeft {
            let front = NSMenuItem(title: "移到首位", action: #selector(handleMoveToFront), keyEquivalent: "")
            front.target = self
            menu.addItem(front)
            let left = NSMenuItem(title: "向左移动", action: #selector(handleMoveLeft), keyEquivalent: "")
            left.target = self
            menu.addItem(left)
        }
        if canMoveRight {
            let right = NSMenuItem(title: "向右移动", action: #selector(handleMoveRight), keyEquivalent: "")
            right.target = self
            menu.addItem(right)
        }
        return menu
    }

    @objc private func handleMoveToFront() { onMoveToFront?() }
    @objc private func handleMoveLeft() { onMoveLeft?() }
    @objc private func handleMoveRight() { onMoveRight?() }
}

private struct TabClickOverlay: NSViewRepresentable {
    let tooltip: String
    let canMoveLeft: Bool
    let canMoveRight: Bool
    let onSelect: () -> Void
    let onMoveToFront: () -> Void
    let onMoveLeft: () -> Void
    let onMoveRight: () -> Void

    func makeNSView(context: Context) -> TabClickNSView {
        let view = TabClickNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: TabClickNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: TabClickNSView) {
        view.toolTip = tooltip
        view.canMoveLeft = canMoveLeft
        view.canMoveRight = canMoveRight
        view.onSelect = onSelect
        view.onMoveToFront = onMoveToFront
        view.onMoveLeft = onMoveLeft
        view.onMoveRight = onMoveRight
    }
}

struct TaskTabs: View {
    let pages: [BoardTabItem]
    @Binding var selection: String
    let onMoveToFront: (String) -> Void
    let onMoveLeft: (String) -> Void
    let onMoveRight: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if pages.count <= 4 {
                HStack(spacing: 3) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                        tab(page, index: index, totalCount: pages.count, flexibleWidth: true)
                    }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 3) {
                            ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                                tab(page, index: index, totalCount: pages.count, flexibleWidth: false)
                                    .id(page.id)
                            }
                        }
                    }
                    .onAppear {
                        proxy.scrollTo(selection, anchor: .center)
                    }
                    .onChange(of: selection) { next in
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(next, anchor: .center)
                        }
                    }
                    .onChange(of: pages.map(\.id)) { _ in
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(selection, anchor: .center)
                        }
                    }
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(scheme == .light ? Color.black.opacity(0.045) : Color.white.opacity(0.075))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(scheme == .light ? 0.42 : 0.11), lineWidth: 0.5)
        )
    }

    private func tab(_ page: BoardTabItem, index: Int, totalCount: Int, flexibleWidth: Bool) -> some View {
        let isSelected = selection == page.id
        let isLight = scheme == .light
        return HStack(spacing: 3.5) {
            if let dotColor = page.statusColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5.5, height: 5.5)
                    .shadow(color: dotColor.opacity(0.5), radius: 2)
            }
            Text(page.title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .lineLimit(1)
            if let count = page.count {
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, flexibleWidth ? 6 : 9)
        .frame(maxWidth: flexibleWidth ? .infinity : nil)
        .fixedSize(horizontal: !flexibleWidth, vertical: false)
        .background(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .fill(isSelected
                      ? (isLight ? Color.white.opacity(0.70) : Color.white.opacity(0.18))
                      : Color.primary.opacity(0.001))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? Color.white.opacity(isLight ? 0.72 : 0.22)
                        : Color.clear,
                    lineWidth: 0.5
                )
        )
        .shadow(
            color: isSelected ? Color.black.opacity(isLight ? 0.05 : 0.16) : .clear,
            radius: 2.5,
            y: 1
        )
        .overlay(
            TabClickOverlay(
                tooltip: "\(page.title)\(page.count.map { "（\($0) 个任务）" } ?? "") · 单击切换，右键调整页签顺序",
                canMoveLeft: index > 0,
                canMoveRight: index + 1 < totalCount,
                onSelect: { selection = page.id },
                onMoveToFront: { onMoveToFront(page.id) },
                onMoveLeft: { onMoveLeft(page.id) },
                onMoveRight: { onMoveRight(page.id) }
            )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.count.map { "\(page.title) \($0) 个任务" } ?? page.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction {
            selection = page.id
        }
    }
}

// MARK: - 卡片拖拽把手与点击交互（兼容非激活浮窗）

private final class CardDragHandleNSView: NSView {
    var onDragStart: (() -> Void)?
    var onDragDeltaY: ((CGFloat) -> Void)?
    var onDragEnd: ((CGFloat) -> Void)?
    var onDragCancel: (() -> Void)?
    private var dragStartScreenY: CGFloat = 0
    private var isDragging = false

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    deinit {
        if isDragging {
            isDragging = false
            DispatchQueue.main.async {
                NSCursor.pop()
            }
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard !isDragging else { return }
        dragStartScreenY = NSEvent.mouseLocation.y
        isDragging = true
        NSCursor.closedHand.push()
        onDragStart?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let deltaY = dragStartScreenY - NSEvent.mouseLocation.y
        onDragDeltaY?(deltaY)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        let finalDeltaY = dragStartScreenY - NSEvent.mouseLocation.y
        isDragging = false
        NSCursor.pop()
        onDragEnd?(finalDeltaY)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, isDragging {
            isDragging = false
            NSCursor.pop()
            let cancel = onDragCancel
            DispatchQueue.main.async {
                cancel?()
            }
        }
    }
}

private struct CardDragHandleOverlay: NSViewRepresentable {
    let onDragStart: () -> Void
    let onDragDeltaY: (CGFloat) -> Void
    let onDragEnd: (CGFloat) -> Void
    let onDragCancel: () -> Void

    func makeNSView(context: Context) -> CardDragHandleNSView {
        let view = CardDragHandleNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: CardDragHandleNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: CardDragHandleNSView) {
        view.toolTip = "按住上下拖拽调整顺序"
        view.onDragStart = onDragStart
        view.onDragDeltaY = onDragDeltaY
        view.onDragEnd = onDragEnd
        view.onDragCancel = onDragCancel
    }
}

private final class CardHeaderClickNSView: NSView {
    var isExpanded = false
    var canMoveUp = false
    var canMoveDown = false
    var currentCategoryID = ""
    var categoryOptions: [(id: String, title: String)] = []
    var onToggleExpand: (() -> Void)?
    var onMoveToTop: (() -> Void)?
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var onChangeCategory: ((String) -> Void)?
    var onRemove: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onToggleExpand?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: isExpanded ? "收起详情" : "展开详情",
            action: #selector(handleToggleExpand),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        if canMoveUp || canMoveDown {
            menu.addItem(.separator())
            if canMoveUp {
                let topItem = NSMenuItem(title: "移到顶部", action: #selector(handleMoveToTop), keyEquivalent: "")
                topItem.target = self
                menu.addItem(topItem)
                let upItem = NSMenuItem(title: "上移", action: #selector(handleMoveUp), keyEquivalent: "")
                upItem.target = self
                menu.addItem(upItem)
            }
            if canMoveDown {
                let downItem = NSMenuItem(title: "下移", action: #selector(handleMoveDown), keyEquivalent: "")
                downItem.target = self
                menu.addItem(downItem)
            }
        }

        if !categoryOptions.isEmpty {
            menu.addItem(.separator())
            let categoryRoot = NSMenuItem(title: "移到分类", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for option in categoryOptions {
                let item = NSMenuItem(title: option.title, action: #selector(handleSelectCategory(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = option.id
                item.state = option.id == currentCategoryID ? .on : .off
                submenu.addItem(item)
            }
            categoryRoot.submenu = submenu
            menu.addItem(categoryRoot)
        }

        menu.addItem(.separator())
        let removeItem = NSMenuItem(title: "归档（移出看板）", action: #selector(handleRemove), keyEquivalent: "")
        removeItem.target = self
        menu.addItem(removeItem)
        return menu
    }

    @objc private func handleToggleExpand() { onToggleExpand?() }
    @objc private func handleMoveToTop() { onMoveToTop?() }
    @objc private func handleMoveUp() { onMoveUp?() }
    @objc private func handleMoveDown() { onMoveDown?() }
    @objc private func handleRemove() { onRemove?() }

    @objc private func handleSelectCategory(_ sender: NSMenuItem) {
        guard let categoryID = sender.representedObject as? String else { return }
        onChangeCategory?(categoryID)
    }
}

private struct CardHeaderClickOverlay: NSViewRepresentable {
    let tooltip: String
    let isExpanded: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let currentCategoryID: String
    let categoryOptions: [(id: String, title: String)]
    let onToggleExpand: () -> Void
    let onMoveToTop: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onChangeCategory: (String) -> Void
    let onRemove: () -> Void

    func makeNSView(context: Context) -> CardHeaderClickNSView {
        let view = CardHeaderClickNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: CardHeaderClickNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: CardHeaderClickNSView) {
        view.toolTip = tooltip
        view.isExpanded = isExpanded
        view.canMoveUp = canMoveUp
        view.canMoveDown = canMoveDown
        view.currentCategoryID = currentCategoryID
        view.categoryOptions = categoryOptions
        view.onToggleExpand = onToggleExpand
        view.onMoveToTop = onMoveToTop
        view.onMoveUp = onMoveUp
        view.onMoveDown = onMoveDown
        view.onChangeCategory = onChangeCategory
        view.onRemove = onRemove
    }
}

// MARK: - 分类任务列表页（支持原地展开收起与上下拖拽排序）

private struct CardHeightPreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct TaskCategoryPage: View {
    let categoryID: String
    let title: String
    let entries: [WatchedTaskState]
    let expandedGenerations: Set<UUID>
    let categoryOptions: [(id: String, title: String)]
    let onToggleExpand: (UUID) -> Void
    let onCollapseAll: () -> Void
    let onReorder: (String, Int, Bool) -> Void
    let onRestoreOrder: ([String]) -> Void
    let onCommitOrder: () -> Void
    let onMoveToTop: (String) -> Void
    let onMoveUp: (String) -> Void
    let onMoveDown: (String) -> Void
    let onChangeCategory: (WatchedTaskState, String) -> Void
    let onRemove: (WatchedTaskState) -> Void
    let onOpenConfig: () -> Void
    let inPinnedWindow: Bool
    var allowsWindowDrag: Bool = false
    let refreshingGenerations: Set<UUID>
    let recentlyArchivedCount: Int
    let recentlyArchivedTitle: String?
    let onArchiveCompleted: () -> Void
    let onUndoArchive: () -> Void
    let onRefreshTask: (WatchedTask) -> Void

    @State private var cardHeights: [String: CGFloat] = [:]
    @State private var draggingTaskID: String?
    @State private var preDragOrder: [String]?
    @State private var rawDragDeltaY: CGFloat = 0
    @State private var dragAnchorShift: CGFloat = 0

    private let cardSpacing: CGFloat = 8

    private var hasExpandedCard: Bool {
        entries.contains { expandedGenerations.contains($0.task.generation) }
    }

    private var summaryText: String {
        var running = 0
        var waiting = 0
        var failed = 0
        var probeError = 0
        var completed = 0
        for entry in entries {
            if entry.error != nil {
                probeError += 1
                continue
            }
            switch entry.sample?.status.state ?? .unknown {
            case .running: running += 1
            case .waiting: waiting += 1
            case .failed: failed += 1
            case .completed: completed += 1
            case .unknown: break
            }
        }
        var parts: [String] = []
        if running > 0 { parts.append("\(running) 运行") }
        if waiting > 0 { parts.append("\(waiting) 等待") }
        if failed > 0 { parts.append("\(failed) 失败") }
        if probeError > 0 { parts.append("\(probeError) 异常") }
        if completed > 0 { parts.append("\(completed) 完成") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .bold))
                    Text("\(entries.count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .foregroundStyle(.secondary)
                    if !summaryText.isEmpty {
                        Text(summaryText)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, minHeight: 20)
                .contentShape(Rectangle())
                .overlay {
                    if allowsWindowDrag {
                        WindowDragHandle(tooltip: "按住拖动窗口位置")
                    }
                }
                if entries.contains(where: { $0.error == nil && $0.sample?.status.state == .completed }) {
                    Button(action: onArchiveCompleted) {
                        Image(systemName: "archivebox.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("归档已完成")
                    .help("一键归档本页已完成任务")
                }
                if hasExpandedCard {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            onCollapseAll()
                        }
                    } label: {
                        Image(systemName: "rectangle.compress.vertical")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("全部收起")
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: cardSpacing) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let isDragging = draggingTaskID == entry.id
                        let effectiveOffset = isDragging ? (rawDragDeltaY - dragAnchorShift) : 0
                        TaskCardView(
                            entry: entry,
                            isRefreshing: refreshingGenerations.contains(entry.task.generation),
                            onRefresh: { onRefreshTask(entry.task) },
                            categoryID: categoryID,
                            categoryTitle: title,
                            categoryOptions: categoryOptions,
                            isExpanded: expandedGenerations.contains(entry.task.generation),
                            isDragging: isDragging,
                            canDrag: entries.count > 1,
                            canMoveUp: index > 0,
                            canMoveDown: index + 1 < entries.count,
                            onToggleExpand: {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    onToggleExpand(entry.task.generation)
                                }
                            },
                            onDragStart: {
                                draggingTaskID = entry.id
                                preDragOrder = entries.map(\.id)
                                rawDragDeltaY = 0
                                dragAnchorShift = 0
                            },
                            onDragDeltaY: { delta in
                                handleDragDelta(delta, for: entry.id)
                            },
                            onDragEnd: { finalDelta in
                                handleDragDelta(finalDelta, for: entry.id)
                                if let preDragOrder, entries.map(\.id) != preDragOrder { onCommitOrder() }
                                withAnimation(.easeInOut(duration: 0.14)) {
                                    draggingTaskID = nil
                                    preDragOrder = nil
                                    rawDragDeltaY = 0
                                    dragAnchorShift = 0
                                }
                            },
                            onDragCancel: {
                                if let saved = preDragOrder {
                                    onRestoreOrder(saved)
                                }
                                draggingTaskID = nil
                                preDragOrder = nil
                                rawDragDeltaY = 0
                                dragAnchorShift = 0
                            },
                            onMoveToTop: { onMoveToTop(entry.id) },
                            onMoveUp: { onMoveUp(entry.id) },
                            onMoveDown: { onMoveDown(entry.id) },
                            onChangeCategory: { targetCat in
                                onChangeCategory(entry, targetCat)
                            },
                            onRemove: {
                                onRemove(entry)
                            }
                        )
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: CardHeightPreferenceKey.self,
                                    value: [entry.id: proxy.size.height]
                                )
                            }
                        )
                        .offset(y: effectiveOffset)
                        .zIndex(isDragging ? 10 : 0)
                    }
                }
                .padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: inPinnedWindow ? .infinity : nil)
            .onPreferenceChange(CardHeightPreferenceKey.self) { heights in
                cardHeights = heights
            }
            if recentlyArchivedCount > 0 {
                ArchiveUndoBar(count: recentlyArchivedCount, title: recentlyArchivedTitle, undo: onUndoArchive)
            }
        }
    }

    private func handleDragDelta(_ delta: CGFloat, for taskID: String) {
        guard draggingTaskID == taskID else { return }
        rawDragDeltaY = delta
        var simulatedIDs = entries.map(\.id)
        guard var currentIndex = simulatedIDs.firstIndex(of: taskID) else { return }

        var nextShift = dragAnchorShift
        var targetIndex = currentIndex
        var guardSteps = 0

        while guardSteps < simulatedIDs.count {
            guardSteps += 1
            let effectiveOffset = rawDragDeltaY - nextShift
            if effectiveOffset > 0, currentIndex + 1 < simulatedIDs.count {
                let nextID = simulatedIDs[currentIndex + 1]
                let nextHeight = cardHeights[nextID] ?? 54
                if effectiveOffset > nextHeight * 0.55 + cardSpacing * 0.5 {
                    simulatedIDs.swapAt(currentIndex, currentIndex + 1)
                    currentIndex += 1
                    targetIndex = currentIndex
                    nextShift += nextHeight + cardSpacing
                    continue
                }
            } else if effectiveOffset < 0, currentIndex > 0 {
                let prevID = simulatedIDs[currentIndex - 1]
                let prevHeight = cardHeights[prevID] ?? 54
                if effectiveOffset < -(prevHeight * 0.55 + cardSpacing * 0.5) {
                    simulatedIDs.swapAt(currentIndex, currentIndex - 1)
                    currentIndex -= 1
                    targetIndex = currentIndex
                    nextShift -= prevHeight + cardSpacing
                    continue
                }
            }
            break
        }

        if targetIndex != entries.firstIndex(where: { $0.id == taskID }) {
            withAnimation(.easeInOut(duration: 0.14)) {
                dragAnchorShift = nextShift
                onReorder(taskID, targetIndex, false)
            }
        }
    }
}

// MARK: - 可原地展开/收起的单任务卡片

private struct TaskCardView: View {
    let entry: WatchedTaskState
    let isRefreshing: Bool
    let onRefresh: () -> Void
    let categoryID: String
    let categoryTitle: String
    let categoryOptions: [(id: String, title: String)]
    let isExpanded: Bool
    let isDragging: Bool
    let canDrag: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onToggleExpand: () -> Void
    let onDragStart: () -> Void
    let onDragDeltaY: (CGFloat) -> Void
    let onDragEnd: (CGFloat) -> Void
    let onDragCancel: () -> Void
    let onMoveToTop: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onChangeCategory: (String) -> Void
    let onRemove: () -> Void

    private var stateColor: Color {
        entry.error == nil ? (entry.sample?.status.state ?? .unknown).tintColor : .orange
    }

    private var headerHelp: String {
        var lines = [entry.task.name]
        for case let text? in [entry.error, entry.sample?.status.detail, compactDetailText]
            where !lines.contains(text) { lines.append(text) }
        return lines.joined(separator: "\n")
    }

    private var stateBadgeText: String {
        if entry.error != nil {
            return "采样异常"
        }
        guard let status = entry.sample?.status else {
            return "采样中"
        }
        return status.state.label
    }

    private var primaryStep: TaskStep? {
        guard let steps = entry.sample?.status.displaySteps, !steps.isEmpty else { return nil }
        return steps.first(where: { $0.state == .running || $0.state == .failed })
            ?? steps.first(where: { $0.progress != nil })
            ?? steps.first
    }

    private var compactDetailText: String? {
        if !isExpanded, let error = entry.error {
            return error
        }
        guard let status = entry.sample?.status else {
            return entry.error == nil ? "等待首次采样" : nil
        }
        if let step = primaryStep {
            if let detail = step.detail, !detail.isEmpty {
                return detail
            }
            if let label = step.label, !label.isEmpty {
                return (isExpanded && meaningfulSingleStepPhase != nil) ? label : "\(step.name) · \(label)"
            }
            if isExpanded && meaningfulSingleStepPhase != nil {
                return nil
            }
            return step.name
        }
        return status.detail ?? status.phase
    }

    private var hasMultipleSteps: Bool {
        (entry.sample?.status.displaySteps.count ?? 0) > 1
    }

    private var meaningfulSingleStepPhase: String? {
        guard !hasMultipleSteps, let name = primaryStep?.name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name != "Slurm 作业", name != "任务进度" else {
            return nil
        }
        return name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 5) {
                if canDrag {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                        .overlay(
                            CardDragHandleOverlay(
                                onDragStart: onDragStart,
                                onDragDeltaY: onDragDeltaY,
                                onDragEnd: onDragEnd,
                                onDragCancel: onDragCancel
                            )
                        )
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 6) {
                        Circle()
                            .fill(stateColor)
                            .frame(width: 7, height: 7)
                            .shadow(color: stateColor.opacity(0.45), radius: 2.5)
                            .padding(.top, 4)
                        Text(entry.task.name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(isExpanded ? 4 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        HStack(spacing: 4) {
                            if isRefreshing {
                                ProgressView().controlSize(.mini).scaleEffect(0.6)
                            }
                            Text(stateBadgeText)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(stateColor)
                                .lineLimit(1)
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 1)
                    }

                    if !isExpanded || !hasMultipleSteps {
                        if isExpanded, let phase = meaningfulSingleStepPhase {
                            Text(phase)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let progress = primaryStep?.progress, let fraction = progress.fraction {
                            HStack(spacing: 6) {
                                ProgressView(value: fraction)
                                    .progressViewStyle(AlwaysColoredProgressViewStyle(color: stateColor))
                                Text("\(progress.done)/\(progress.total)\(progress.unit.map { " " + $0 } ?? "")")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        if let detail = compactDetailText, !detail.isEmpty {
                            Text(detail)
                                .font(.system(size: 10.5))
                                .foregroundStyle((!isExpanded && entry.error != nil) ? Color.orange : Color.secondary)
                                .lineLimit(isExpanded ? nil : 1)
                                .fixedSize(horizontal: false, vertical: isExpanded)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .overlay(
                    CardHeaderClickOverlay(
                        tooltip: headerHelp,
                        isExpanded: isExpanded,
                        canMoveUp: canMoveUp,
                        canMoveDown: canMoveDown,
                        currentCategoryID: categoryID,
                        categoryOptions: categoryOptions,
                        onToggleExpand: onToggleExpand,
                        onMoveToTop: onMoveToTop,
                        onMoveUp: onMoveUp,
                        onMoveDown: onMoveDown,
                        onChangeCategory: onChangeCategory,
                        onRemove: onRemove
                    )
                )
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(headerHelp) · \(stateBadgeText)")
                .accessibilityAction(named: isExpanded ? "收起详情" : "展开详情") { onToggleExpand() }
            }

            if isExpanded {
                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(entry.task.source.label)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(entry.task.source.label)
                        Spacer()
                        if let sample = entry.sample {
                            Text(sample.sampledAt.formatted(date: .omitted, time: .shortened))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .help("最近成功采样 · \(sample.sampledAt.formatted())")
                        }
                    }

                    if let error = entry.error {
                        Label(entry.sample == nil ? error : "更新失败 · \(error)", systemImage: "exclamationmark.circle")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let status = entry.sample?.status {
                        if status.displaySteps.count > 1 {
                            VStack(spacing: 7) {
                                ForEach(Array(status.displaySteps.enumerated()), id: \.offset) { idx, row in
                                    if idx > 0 { Divider() }
                                    TaskProgressRow(row: row)
                                }
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
                        }

                        if let links = status.links, !links.isEmpty {
                            TaskLinksDisclosureView(links: links)
                        }
                    }

                    HStack(spacing: 6) {
                        if canMoveUp || canMoveDown {
                            Button(action: onMoveToTop) {
                                Image(systemName: "arrow.up.to.line")
                                    .font(.system(size: 10.5))
                                    .frame(width: 22, height: 20)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(canMoveUp ? .primary : .quaternary)
                            .disabled(!canMoveUp)
                            .help("移到顶部")

                            Button(action: onMoveUp) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 10.5))
                                    .frame(width: 22, height: 20)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(canMoveUp ? .primary : .quaternary)
                            .disabled(!canMoveUp)
                            .help("上移")

                            Button(action: onMoveDown) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 10.5))
                                    .frame(width: 22, height: 20)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(canMoveDown ? .primary : .quaternary)
                            .disabled(!canMoveDown)
                            .help("下移")
                        }

                        Spacer()

                        Button(action: onRefresh) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5))
                                .frame(width: 22, height: 20)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(isRefreshing ? .quaternary : .secondary)
                        .disabled(isRefreshing)
                        .help("立即刷新此任务")

                        Menu {
                            ForEach(categoryOptions, id: \.id) { option in
                                Button { onChangeCategory(option.id) } label: {
                                    if option.id == categoryID { Label(option.title, systemImage: "checkmark") }
                                    else { Text(option.title) }
                                }
                            }
                        } label: {
                            Image(systemName: "tag")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 20)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("切换分类")
                        Button {
                            onRemove()
                        } label: {
                            Label("归档", systemImage: "archivebox")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("归档并移出看板，保留到任务历史，原始日志和结果文件继续保留")
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(10.5)
        .boardGlassCard(cornerRadius: 14, isElevated: isExpanded, isDragging: isDragging)
    }

}

private struct TaskProgressRow: View {
    let row: TaskStep

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 6.5, height: 6.5)
                Text(row.name).font(.system(size: 11.5, weight: .medium))
                Spacer()
                Text(row.label ?? row.state.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(color)
                    .multilineTextAlignment(.trailing)
            }
            if let progress = row.progress, let fraction = progress.fraction {
                HStack(spacing: 8) {
                    ProgressView(value: fraction)
                        .progressViewStyle(AlwaysColoredProgressViewStyle(color: color))
                        .accessibilityLabel(row.name)
                    Text("\(progress.done) / \(progress.total)\(progress.unit.map { " " + $0 } ?? "")")
                        .lineLimit(1)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            if let detail = row.detail {
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var color: Color { row.state.tintColor }
}

struct ArchiveUndoBar: View {
    let count: Int
    let title: String?
    let undo: () -> Void

    var body: some View {
        HStack {
            Text(count == 1 && title != nil ? "已归档「\(title ?? "")」" : "已归档 \(count) 项")
                .lineLimit(1)
            Spacer()
            Button("撤销", action: undo).buttonStyle(.link)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .boardGlassCard(cornerRadius: 10, isElevated: true)
    }
}

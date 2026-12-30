import AppKit
import SwiftUI
import TaskBoardCore

struct SignatureFontOption: Identifiable, Hashable {
    let id: String
    let label: String

    static let presets: [SignatureFontOption] = [
        SignatureFontOption(id: "HanziPenSC-W5", label: "翩翩体（灵动轻盈手写）"),
        SignatureFontOption(id: "HannotateSC-W5", label: "手札体（自然笔记手写）"),
        SignatureFontOption(id: "STXingkaiSC-Bold", label: "行楷（飘逸书法签名）"),
        SignatureFontOption(id: "YuppySC-Regular", label: "雅痞体（文艺随性手写）"),
        SignatureFontOption(id: "MLingWaiMedium-SC", label: "凌慧体（清秀纤细手写）"),
        SignatureFontOption(id: "STYuanti-SC-Regular", label: "圆体（温润干净圆润）"),
        SignatureFontOption(id: "", label: "系统圆体（默认无衬线）")
    ]
}

struct BoardSettingsView: View {
    @ObservedObject var panelState: PanelState
    let onReloadAndRefresh: () -> Void

    @State private var notificationNotice: String?

    private var fontOptions: [SignatureFontOption] {
        let current = panelState.titleFontName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty, !SignatureFontOption.presets.contains(where: { $0.id == current }) {
            return [SignatureFontOption(id: current, label: "自定义 · \(current)")] + SignatureFontOption.presets
        }
        return SignatureFontOption.presets
    }

    private var previewFont: Font {
        let name = panelState.titleFontName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, NSFont(name: name, size: 22) != nil {
            return .custom(name, size: 22)
        }
        return .system(size: 17, weight: .semibold, design: .rounded)
    }

    private var refreshPresets: [Int] {
        let base = [15, 30, 60, 120, 300]
        let cur = Int(panelState.refreshInterval)
        return base.contains(cur) ? base : (base + [cur]).sorted()
    }

    private var hostsSummary: String {
        let labels = panelState.config.gpuHosts.map { $0.label.isEmpty ? $0.alias : $0.label }
        return labels.isEmpty ? "尚未配置" : labels.joined(separator: "、")
    }

    private var categoriesSummary: String {
        let titles = panelState.categories.map(\.title)
        return titles.isEmpty ? "仅默认分类" : titles.joined(separator: "、")
    }

    var body: some View {
        Form {
            if let error = panelState.configError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(BoardPalette.warning)
                }
            }

            Section("外观与个人签名") {
                Picker(
                    "玻璃色系",
                    selection: Binding(
                        get: { panelState.appearance },
                        set: { panelState.setAppearance($0) }
                    )
                ) {
                    ForEach(BoardAppearance.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)

                TextField(
                    "顶部签名",
                    text: Binding(
                        get: { panelState.boardTitle },
                        set: { panelState.setBoardTitle($0) }
                    ),
                    prompt: Text("留空则隐藏顶部签名")
                )

                Picker(
                    "签名字体",
                    selection: Binding(
                        get: { panelState.titleFontName },
                        set: { panelState.setTitleFontName($0) }
                    )
                ) {
                    ForEach(fontOptions) { option in
                        Text(option.label).tag(option.id)
                    }
                }

                if !panelState.boardTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack {
                        Text("预览")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(panelState.boardTitle.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(previewFont)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("刷新与 GPU 空闲判定") {
                Picker(
                    "自动刷新间隔",
                    selection: Binding(
                        get: { Int(panelState.refreshInterval) },
                        set: { panelState.setRefreshIntervalSeconds($0) }
                    )
                ) {
                    ForEach(refreshPresets, id: \.self) { sec in
                        Text(sec >= 60 && sec % 60 == 0 ? "\(sec / 60) 分钟" : "\(sec) 秒")
                            .tag(sec)
                    }
                }

                HStack {
                    Text("空闲利用率上限")
                    Slider(
                        value: Binding(
                            get: { Double(panelState.config.gpuIdleMaxUtil) },
                            set: { panelState.setGPUIdleMaxUtil(Int($0)) }
                        ),
                        in: 0...100,
                        step: 5
                    )
                    Text("\(panelState.config.gpuIdleMaxUtil)%")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }

                HStack {
                    Text("空闲显存占用上限")
                    Slider(
                        value: Binding(
                            get: { Double(panelState.config.gpuIdleMaxMemPercent) },
                            set: { panelState.setGPUIdleMaxMemPercent(Int($0)) }
                        ),
                        in: 0...100,
                        step: 5
                    )
                    Text("\(panelState.config.gpuIdleMaxMemPercent)%")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
            }

            Section("系统通知") {
                Toggle(
                    "开启系统通知",
                    isOn: Binding(
                        get: { panelState.notificationsEnabled },
                        set: { next in
                            if !next {
                                panelState.setNotificationOptions(enabled: false)
                                notificationNotice = nil
                            } else {
                                NotificationManager.shared.requestAuthorization { allowed in
                                    if allowed {
                                        panelState.setNotificationOptions(enabled: true)
                                        notificationNotice = nil
                                    } else {
                                        notificationNotice = "未获得通知权限，请在「系统设置 → 通知」中允许「任务看板」"
                                    }
                                }
                            }
                        }
                    )
                )

                if let notificationNotice {
                    Text(notificationNotice)
                        .font(.caption)
                        .foregroundStyle(BoardPalette.warning)
                }

                if panelState.notificationsEnabled {
                    Toggle(
                        "任务完成时通知",
                        isOn: Binding(
                            get: { panelState.notificationConfig.taskCompleted },
                            set: { panelState.setNotificationOptions(taskCompleted: $0) }
                        )
                    )
                    Toggle(
                        "任务失败时通知",
                        isOn: Binding(
                            get: { panelState.notificationConfig.taskFailed },
                            set: { panelState.setNotificationOptions(taskFailed: $0) }
                        )
                    )
                    Toggle(
                        "GPU 出现空闲卡时通知",
                        isOn: Binding(
                            get: { panelState.notificationConfig.gpuAvailable },
                            set: { panelState.setNotificationOptions(gpuAvailable: $0) }
                        )
                    )
                }
            }

            Section("高级配置（GPU 主机与分类规则）") {
                LabeledContent("GPU 主机", value: hostsSummary)
                LabeledContent("任务分类页", value: categoriesSummary)

                HStack(spacing: 10) {
                    Button("编辑 config.json") {
                        panelState.openConfigInTextEditor()
                    }
                    Button("打开配置目录") {
                        panelState.revealConfigDirectory()
                    }
                    Spacer()
                    Button("重载并刷新", action: onReloadAndRefresh)
                }
                .padding(.top, 2)
            }
        }
        .formStyle(.grouped)
        .frame(width: 450, height: 530)
    }
}

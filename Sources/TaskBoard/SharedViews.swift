import AppKit
import SwiftUI
import TaskBoardCore

extension TaskState {
    var tintColor: Color {
        switch self {
        case .waiting: .orange
        case .running: .blue
        case .completed: .green
        case .failed: .red
        case .unknown: .gray
        }
    }
}

extension GPUInfo {
    var statusColor: Color { isUnknown ? .gray : (isFree ? .green : .red) }
}

enum BoardDateFormatters {
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }
    static let shortTime = formatter("MM-dd HH:mm")
    static let clockTime = formatter("HH:mm")
    static let exportDay = formatter("yyyy-MM-dd")
}

struct AlwaysColoredProgressViewStyle: ProgressViewStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        let fraction = min(max(configuration.fractionCompleted ?? 0, 0), 1)
        GeometryReader { proxy in
            let height = proxy.size.height
            let width = proxy.size.width
            let fillWidth = fraction <= 0 ? 0 : min(width, max(height * 1.4, width * fraction))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(color)
                    .frame(width: fillWidth)
            }
        }
        .frame(height: 3.5)
        .layoutPriority(-1)
    }
}

struct TaskLinksDisclosureView: View {
    let links: [TaskLink]
    @State private var copiedLink: String?
    @State private var token = UUID()

    var body: some View {
        DisclosureGroup("日志与结果路径") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                    Button {
                        if link.path.hasPrefix("/"), FileManager.default.fileExists(atPath: link.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: link.path)])
                        } else if link.path.hasPrefix("http://") || link.path.hasPrefix("https://"),
                                  let url = URL(string: link.path) {
                            NSWorkspace.shared.open(url)
                        } else {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link.path, forType: .string)
                            copiedLink = link.path
                            let current = UUID()
                            token = current
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                if token == current { copiedLink = nil }
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(copiedLink == link.path ? "已复制 · \(link.title)" : link.title)
                                .font(.system(size: 10.5, weight: .medium))
                            Text(link.path)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(link.path)
                }
            }
            .padding(.top, 4)
        }
        .font(.system(size: 10.5))
    }
}

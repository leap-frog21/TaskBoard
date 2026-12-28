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

struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        if nsView.layer?.cornerRadius != cornerRadius {
            nsView.layer?.cornerRadius = cornerRadius
        }
    }
}

struct BoardGlassSurface: View {
    let cornerRadius: CGFloat
    var isPopover: Bool = false

    @Environment(\.colorScheme) private var scheme

    private var isLight: Bool { scheme == .light }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if !isPopover {
                VisualEffectBlur(
                    material: isLight ? .popover : .hudWindow,
                    blendingMode: .behindWindow,
                    cornerRadius: cornerRadius
                )
            }

            shape.fill(
                LinearGradient(
                    colors: gradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        .overlay(
            Group {
                if !isPopover {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: isLight
                                ? [Color.white.opacity(0.84), Color.white.opacity(0.28)]
                                : [Color.white.opacity(0.34), Color.white.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                }
            }
        )
    }

    private var gradientColors: [Color] {
        if isPopover {
            return isLight
                ? [Color.white.opacity(0.26), Color.white.opacity(0.08), Color.white.opacity(0.16)]
                : [Color.white.opacity(0.08), Color.white.opacity(0.02), Color.white.opacity(0.05)]
        }
        return isLight
            ? [Color.white.opacity(0.46), Color.white.opacity(0.18), Color.white.opacity(0.28)]
            : [Color.white.opacity(0.12), Color.white.opacity(0.03), Color.white.opacity(0.06)]
    }
}

struct BoardGlassCardStyle: ViewModifier {
    var cornerRadius: CGFloat = 14
    var isElevated: Bool = false
    var isDragging: Bool = false

    @Environment(\.colorScheme) private var scheme

    private var isLight: Bool { scheme == .light }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fillColor: Color = {
            if isDragging {
                return isLight ? Color.white.opacity(0.74) : Color.white.opacity(0.16)
            }
            if isElevated {
                return isLight ? Color.white.opacity(0.56) : Color.white.opacity(0.105)
            }
            return isLight ? Color.white.opacity(0.42) : Color.white.opacity(0.075)
        }()

        let strokeColor: Color = {
            if isDragging { return Color.accentColor.opacity(0.65) }
            return isLight ? Color.white.opacity(0.72) : Color.white.opacity(0.16)
        }()

        content
            .background(shape.fill(fillColor))
            .overlay(shape.strokeBorder(strokeColor, lineWidth: isDragging ? 1.2 : 0.7))
            .shadow(
                color: Color.black.opacity(isDragging ? 0.22 : (isLight ? 0.055 : 0.16)),
                radius: isDragging ? 8 : 4,
                x: 0,
                y: isDragging ? 4 : 1.5
            )
    }
}

extension View {
    func boardGlassCard(cornerRadius: CGFloat = 14, isElevated: Bool = false, isDragging: Bool = false) -> some View {
        modifier(BoardGlassCardStyle(cornerRadius: cornerRadius, isElevated: isElevated, isDragging: isDragging))
    }
}

struct GlassToolbarIconButton: View {
    let symbol: String
    let isActive: Bool
    var helpText: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.primary.opacity(isHovered ? 0.92 : 0.72))
                .frame(width: 26, height: 26)
                .background(backgroundFill, in: Circle())
                .overlay(
                    Circle().strokeBorder(
                        isActive
                            ? Color.accentColor.opacity(0.28)
                            : (isHovered ? Color.primary.opacity(0.10) : Color.clear),
                        lineWidth: 0.7
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(helpText)
    }

    private var backgroundFill: Color {
        if isActive { return Color.accentColor.opacity(scheme == .light ? 0.15 : 0.24) }
        if isHovered { return Color.primary.opacity(scheme == .light ? 0.08 : 0.12) }
        return Color.clear
    }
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
                    .fill(Color.primary.opacity(0.10))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                if fillWidth > 0 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.86), color],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: fillWidth)
                }
            }
        }
        .frame(height: 4.5)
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

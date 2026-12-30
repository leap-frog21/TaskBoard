import AppKit
import SwiftUI
import TaskBoardCore

enum BoardPalette {
    private static func adaptive(_ light: Int, _ lightHC: Int, _ dark: Int, _ darkHC: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb: Int
            switch appearance.bestMatch(from: [
                .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua
            ]) {
            case .accessibilityHighContrastAqua: rgb = lightHC
            case .accessibilityHighContrastDarkAqua: rgb = darkHC
            case .darkAqua: rgb = dark
            default: rgb = light
            }
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    static let availableNS = adaptive(0x32664F, 0x204E3A, 0x93C9AD, 0xACE0C5)
    static let busyNS = adaptive(0xB5534C, 0x96342D, 0xE3928B, 0xF5ADA6)
    static let failedNS = adaptive(0xB3261E, 0x8C1D18, 0xF2B8B5, 0xFFDAD6)
    static let runningNS = adaptive(0x3B679E, 0x264C7D, 0x9AC0EE, 0xBDD8FA)
    static let warningNS = adaptive(0x8A5A19, 0x6C430B, 0xE4BB77, 0xF5D293)
    static let neutralNS = adaptive(0x5E6670, 0x434A52, 0xB5BCC6, 0xD1D7DF)
    static let available = Color(nsColor: availableNS)
    static let busy = Color(nsColor: busyNS)
    static let failed = Color(nsColor: failedNS)
    static let running = Color(nsColor: runningNS)
    static let warning = Color(nsColor: warningNS)
    static let neutral = Color(nsColor: neutralNS)
}

extension TaskState {
    var tintColor: Color {
        switch self {
        case .waiting: BoardPalette.warning
        case .running: BoardPalette.running
        case .completed: BoardPalette.available
        case .failed: BoardPalette.failed
        case .unknown: BoardPalette.neutral
        }
    }
}

extension GPUInfo {
    var statusColor: Color { isUnknown ? BoardPalette.neutral : (isFree ? BoardPalette.available : BoardPalette.busy) }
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

extension BoardAppearance {
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .lightFrosted: return .light
        case .darkFrosted: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .lightFrosted: return NSAppearance(named: .aqua)
        case .darkFrosted: return NSAppearance(named: .darkAqua)
        }
    }

    func isLight(in scheme: ColorScheme) -> Bool {
        switch self {
        case .lightFrosted: return true
        case .darkFrosted: return false
        case .system: return scheme == .light
        }
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, *)
struct NativeGlassSurfaceView: NSViewRepresentable {
    let appearance: BoardAppearance
    let cornerRadius: CGFloat
    let tintColor: NSColor?

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.style = .regular
        view.cornerRadius = cornerRadius
        view.tintColor = tintColor
        view.appearance = appearance.nsAppearance
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        if nsView.cornerRadius != cornerRadius { nsView.cornerRadius = cornerRadius }
        nsView.tintColor = tintColor
        let target = appearance.nsAppearance
        if nsView.appearance?.name != target?.name {
            nsView.appearance = target
        }
    }
}
#endif

struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let appearance: BoardAppearance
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
        view.appearance = appearance.nsAppearance
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        if nsView.layer?.cornerRadius != cornerRadius {
            nsView.layer?.cornerRadius = cornerRadius
        }
        let target = appearance.nsAppearance
        if nsView.appearance?.name != target?.name {
            nsView.appearance = target
        }
    }
}

struct BoardGlassSurface: View {
    let appearance: BoardAppearance
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var scheme

    private var isLight: Bool { appearance.isLight(in: scheme) }

    private var nativeTintColor: NSColor {
        isLight
            ? NSColor(srgbRed: 0.99, green: 0.98, blue: 0.96, alpha: 0.14)
            : NSColor(srgbRed: 0.12, green: 0.13, blue: 0.15, alpha: 0.34)
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            NativeGlassSurfaceView(
                appearance: appearance,
                cornerRadius: cornerRadius,
                tintColor: nativeTintColor
            )
        } else {
            fallbackGlassSurface
        }
        #else
        fallbackGlassSurface
        #endif
    }

    private var fallbackGlassSurface: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack {
            VisualEffectBlur(
                material: isLight ? .underWindowBackground : .hudWindow,
                blendingMode: .behindWindow,
                appearance: appearance,
                cornerRadius: cornerRadius
            )
            shape.fill(
                isLight
                    ? Color(red: 0.98, green: 0.97, blue: 0.95).opacity(0.20)
                    : Color(red: 0.14, green: 0.15, blue: 0.17).opacity(0.28)
            )
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: isLight
                        ? [Color.white.opacity(0.68), Color.white.opacity(0.20)]
                        : [Color.white.opacity(0.22), Color.white.opacity(0.06)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.8
            )
        )
    }
}

struct BoardSignatureHeader: View {
    let title: String
    let fontName: String
    let appearance: BoardAppearance
    var allowsWindowDrag: Bool = false
    let onOpenConfig: () -> Void
    let onToggleTheme: () -> Void
    let onSelectAppearance: (BoardAppearance) -> Void

    @Environment(\.colorScheme) private var scheme

    private var isLight: Bool { appearance.isLight(in: scheme) }
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var titleFont: Font {
        let name = fontName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, NSFont(name: name, size: 21) != nil {
            return .custom(name, size: 21)
        }
        return .system(size: 16, weight: .semibold, design: .rounded)
    }

    private var signatureColor: Color {
        isLight
            ? Color(red: 0.24, green: 0.22, blue: 0.20).opacity(0.92)
            : Color(red: 0.96, green: 0.95, blue: 0.93).opacity(0.94)
    }

    private var themeToggleHelp: String {
        switch appearance {
        case .lightFrosted:
            return "当前：浅色暖雾玻璃 · 点击切至深色烟熏（右键可选跟随系统）"
        case .darkFrosted:
            return "当前：深色烟熏玻璃 · 点击切至浅色暖雾（右键可选跟随系统）"
        case .system:
            return "当前：跟随系统 · 点击切换浅色暖雾 / 深色烟熏（右键可指定）"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            GlassToolbarIconButton(
                symbol: "gearshape",
                isActive: false,
                helpText: "偏好设置…",
                action: onOpenConfig
            )

            HStack(spacing: 0) {
                Spacer(minLength: 4)

                if !trimmedTitle.isEmpty {
                    Text(trimmedTitle)
                        .font(titleFont)
                        .foregroundStyle(signatureColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.vertical, 1)
                }

                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 26)
            .contentShape(Rectangle())
            .overlay {
                if allowsWindowDrag {
                    WindowDragHandle(tooltip: "按住拖动窗口位置")
                }
            }

            GlassToolbarIconButton(
                symbol: isLight ? "moon.stars" : "sun.max",
                isActive: false,
                helpText: themeToggleHelp,
                action: onToggleTheme
            )
            .contextMenu {
                ForEach(BoardAppearance.allCases, id: \.self) { option in
                    Button {
                        onSelectAppearance(option)
                    } label: {
                        if option == appearance {
                            Label(option.displayName, systemImage: "checkmark")
                        } else {
                            Text(option.displayName)
                        }
                    }
                }
            }
        }
        .padding(.bottom, 1)
    }
}

struct BoardGlassCardStyle: ViewModifier {
    var cornerRadius: CGFloat = 16
    var isElevated: Bool = false
    var isDragging: Bool = false

    @Environment(\.colorScheme) private var scheme

    private var isLight: Bool { scheme == .light }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fillColor: Color = {
            if isDragging {
                return isLight ? Color.white.opacity(0.78) : Color.white.opacity(0.16)
            }
            if isElevated {
                return isLight ? Color.white.opacity(0.60) : Color.white.opacity(0.095)
            }
            return isLight ? Color.white.opacity(0.46) : Color.white.opacity(0.055)
        }()

        let strokeColor: Color = {
            if isDragging { return Color.accentColor.opacity(0.60) }
            return isLight ? Color.black.opacity(0.08) : Color.white.opacity(0.11)
        }()

        content
            .background(shape.fill(fillColor))
            .overlay(shape.strokeBorder(strokeColor, lineWidth: isDragging ? 1.0 : 0.5))
            .shadow(
                color: isDragging
                    ? Color.black.opacity(0.16)
                    : Color.black.opacity(isLight ? 0.04 : 0.10),
                radius: isDragging ? 8 : 3,
                x: 0,
                y: isDragging ? 4 : 1
            )
    }
}

extension View {
    func boardGlassCard(cornerRadius: CGFloat = 16, isElevated: Bool = false, isDragging: Bool = false) -> some View {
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

    private var isLight: Bool { scheme == .light }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: 26, height: 26)
                .background(backgroundFill, in: Circle())
                .overlay(
                    Circle().strokeBorder(borderColor, lineWidth: isActive ? 0.65 : 0.6)
                )
                .shadow(
                    color: isActive ? Color.black.opacity(isLight ? 0.06 : 0.18) : .clear,
                    radius: 2.5,
                    y: 1
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(helpText)
    }

    private var foregroundColor: Color {
        if isActive {
            return isLight ? Color.primary.opacity(0.92) : Color.white.opacity(0.96)
        }
        return Color.primary.opacity(isHovered ? 0.92 : 0.72)
    }

    private var backgroundFill: Color {
        if isActive {
            return isLight
                ? Color.white.opacity(isHovered ? 0.84 : 0.72)
                : Color.white.opacity(isHovered ? 0.28 : 0.22)
        }
        if isHovered {
            return Color.primary.opacity(isLight ? 0.08 : 0.12)
        }
        return Color.clear
    }

    private var borderColor: Color {
        if isActive {
            return isLight ? Color.white.opacity(0.82) : Color.white.opacity(0.32)
        }
        return isHovered ? Color.primary.opacity(0.10) : Color.clear
    }
}

struct AlwaysColoredProgressViewStyle: ProgressViewStyle {
    let color: Color
    var isUnavailable: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let fraction = min(max(configuration.fractionCompleted ?? 0, 0), 1)
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(isUnavailable ? 0.06 : 0.10))
                if !isUnavailable && fraction > 0 {
                    Capsule().fill(color)
                        .frame(width: min(width, max(2.5, width * fraction)))
                }
            }
        }
        .frame(height: 4)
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

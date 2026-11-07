import SwiftUI

// MARK: - 数据模型

struct GPUInfo: Identifiable {
    let index: Int
    let name: String
    let util: Int
    let memUsed: Int
    let memTotal: Int
    var id: Int { index }
    // 空闲判定:利用率 <10% 且显存占用 <15%(有数据驻留的卡不视为可用)
    var isFree: Bool { util < 10 && memUsed * 100 < memTotal * 15 }
    var shortName: String {
        name.replacingOccurrences(of: "NVIDIA GeForce RTX ", with: "")
            .replacingOccurrences(of: "NVIDIA GeForce GTX ", with: "")
            .replacingOccurrences(of: "NVIDIA GeForce ", with: "")
            .replacingOccurrences(of: "NVIDIA ", with: "")
    }
    static func mem(_ mb: Int) -> String {
        mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : "\(mb) MB"
    }
}

struct ServerStatus: Identifiable {
    let alias: String
    let label: String
    var gpus: [GPUInfo] = []
    var error: String?
    var id: String { alias }
    var freeCount: Int { gpus.filter(\.isFree).count }
}

// MARK: - 监控核心

final class Monitor: ObservableObject {
    @Published var servers: [ServerStatus]
    @Published var lastUpdate: Date?

    private let hosts = [("gpu-server-1", "Server 1"), ("gpu-server-2", "Server 2")]
    private let query = "nvidia-smi --query-gpu=index,name,utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits"
    private var timer: Timer?

    init() {
        servers = hosts.map { ServerStatus(alias: $0.0, label: $0.1) }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            DispatchQueue.main.async { self.refresh() }
        }
    }

    var totalFree: Int { servers.reduce(0) { $0 + $1.freeCount } }
    var totalCount: Int { servers.reduce(0) { $0 + $1.gpus.count } }
    var anyError: Bool { servers.contains { $0.error != nil } }

    func refresh() {
        for idx in servers.indices {
            let alias = servers[idx].alias
            let label = servers[idx].label
            DispatchQueue.global(qos: .utility).async {
                let (out, err, code) = Self.runSSH(alias, self.query)
                let status = Self.parse(alias: alias, label: label, output: out, stderr: err, code: code)
                DispatchQueue.main.async {
                    if let i = self.servers.firstIndex(where: { $0.alias == alias }) {
                        self.servers[i] = status
                        self.lastUpdate = Date()
                    }
                }
            }
        }
    }

    // MARK: SSH 与解析

    private static func runSSH(_ alias: String, _ command: String) -> (String, String, Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-n", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                       "-o", "ControlMaster=no", "-o", "ControlPath=none", alias, command]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        let out = Pipe(), err = Pipe(), stdin = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = stdin
        do {
            try p.run()
        } catch {
            log(alias, "spawn失败: \(error.localizedDescription)")
            return ("", "spawn失败", -1)
        }
        p.waitUntilExit()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let outStr = String(data: data, encoding: .utf8) ?? ""
        log(alias, "exit=\(p.terminationStatus) stdout=\(data.count)B stderr=\(e.prefix(200))")
        return (outStr, e, p.terminationStatus)
    }

    private static func log(_ host: String, _ msg: String) {
        let line = "\(Date()) [\(host)] \(msg)\n"
        let url = URL(fileURLWithPath: "~/Library/Application Support/GPULight/ssh_debug.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private static func parse(alias: String, label: String, output: String, stderr: String, code: Int32) -> ServerStatus {
        var status = ServerStatus(alias: alias, label: label)
        var gpus: [GPUInfo] = []
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            func num(_ s: String) -> Int? { Int(s.filter(\.isNumber)) }
            guard parts.count >= 5,
                  let idx = num(parts[0]),
                  let util = num(parts[2]),
                  let used = num(parts[3]),
                  let total = num(parts[4]) else { continue }
            gpus.append(GPUInfo(index: idx, name: parts[1], util: util, memUsed: used, memTotal: total))
        }
        if gpus.isEmpty {
            status.error = stderr.split(separator: "\n").first.map(String.init) ?? (code == 0 ? "无输出" : "exit \(code)")
        } else {
            status.gpus = gpus.sorted { $0.index < $1.index }
        }
        return status
    }
}

// MARK: - 面板视图

private struct GPURow: View {
    let g: GPUInfo

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(g.isFree ? Color.green : Color.red)
                    .frame(width: 7, height: 7)
                Text("\(g.index) · \(g.shortName)")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(g.isFree ? "空闲" : "忙")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(g.isFree ? Color(red: 0.05, green: 0.55, blue: 0.25) : Color(red: 0.80, green: 0.05, blue: 0.10))
            }
            HStack(spacing: 8) {
                ProgressView(value: Double(g.util) / 100)
                    .tint(g.isFree ? Color.green : Color.red)
                    .scaleEffect(x: 1, y: 0.55, anchor: .center)
                    .frame(height: 4)
                Text("\(g.util)%")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
                Text("\(GPUInfo.mem(g.memUsed)) / \(GPUInfo.mem(g.memTotal))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 110, alignment: .trailing)
            }
        }
    }
}

private struct ServerCard: View {
    let s: ServerStatus

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(s.label).font(.system(size: 12, weight: .bold))
                Spacer()
                if s.error == nil {
                    Text("\(s.freeCount)/\(s.gpus.count) 空闲")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill((s.freeCount > 0 ? Color(red: 0.05, green: 0.55, blue: 0.25) : Color(red: 0.80, green: 0.05, blue: 0.10)).opacity(0.15)))
                        .foregroundStyle(s.freeCount > 0 ? Color(red: 0.05, green: 0.55, blue: 0.25) : Color(red: 0.80, green: 0.05, blue: 0.10))
                } else {
                    Text("⚠️ \(s.error ?? "")").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            if s.error == nil {
                ForEach(s.gpus) { GPURow(g: $0) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
    }
}

private struct PanelView: View {
    @ObservedObject var monitor: Monitor

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("GPU 状态").font(.system(size: 13, weight: .bold))
                Spacer()
                if let t = monitor.lastUpdate {
                    Text(t.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(monitor.servers) { ServerCard(s: $0) }
                }
            }
            .frame(height: 470)
            HStack(spacing: 10) {
                Button {
                    monitor.refresh()
                } label: {
                    Label("立即刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("r", modifiers: .command)
                Spacer()
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("退出 GPULight")
            }
        }
        .padding(12)
        .frame(width: 300)
    }
}

// MARK: - 菜单栏应用

@main
struct GPULightApp: App {
    @StateObject private var monitor = Monitor()

    private var barTitle: String {
        if monitor.anyError && monitor.totalFree == 0 { return "⚠️" }
        let free = monitor.totalFree
        return "\(free)/\(monitor.totalCount)"
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView(monitor: monitor)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: monitor.anyError ? "exclamationmark.circle.fill" : "circle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(monitor.totalFree > 0 ? Color.green : (monitor.anyError ? Color.orange : Color.red))
                Text(barTitle)
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .menuBarExtraStyle(.window)
    }
}

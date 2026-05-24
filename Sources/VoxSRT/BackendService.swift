import Foundation
import AppKit
import SwiftUI

@MainActor
class BackendService: ObservableObject {

    // MARK: - Status
    enum Status: Equatable {
        case stopped, starting, running, error(String)

        var label: String {
            switch self {
            case .stopped:        return "未连接"
            case .starting:       return "连接中…"
            case .running:        return "已连接"
            case .error(let m):   return "错误: \(m)"
            }
        }
        var dotColor: Color {
            switch self {
            case .stopped:  return .secondary
            case .starting: return .orange
            case .running:  return .green
            case .error:    return .red
            }
        }
        var isActive: Bool { self == .starting || self == .running }

        static func == (l: Status, r: Status) -> Bool {
            switch (l, r) {
            case (.stopped, .stopped), (.starting, .starting), (.running, .running): return true
            case (.error(let a), .error(let b)): return a == b
            default: return false
            }
        }
    }

    @Published var status: Status = .stopped
    @Published var recentLines: [String] = []   // last 300 lines, in-memory only
    @Published var modelName: String = ""        // 从 /info 解析，如 "VoxCPM2" / "VoxCPM1.5"
    @Published var isV2: Bool = false            // true = VoxCPM2，支持控制指令

    // MARK: - Persisted settings
    @Published var command: String {
        didSet { UserDefaults.standard.set(command, forKey: "backend.command") }
    }
    @Published var workingDir: String {
        didSet { UserDefaults.standard.set(workingDir, forKey: "backend.workdir") }
    }
    @Published var autoStart: Bool {
        didSet { UserDefaults.standard.set(autoStart, forKey: "backend.autostart") }
    }

    // MARK: - Log file
    let logFileURL: URL

    // MARK: - Private
    private var process: Process?
    private var pipe: Pipe?
    private var readyTask: Task<Void, Never>?
    private let logQueue = DispatchQueue(label: "voxsrt.backend.log", qos: .utility)
    /// 用户主动断开后设为 true，心跳不再自动将状态改为「已连接」
    private var suppressAutoConnect = false

    // MARK: - Init
    init() {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/VoxSRT")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        logFileURL = dir.appendingPathComponent("backend.log")

        command    = UserDefaults.standard.string(forKey: "backend.command")  ?? ""
        workingDir = UserDefaults.standard.string(forKey: "backend.workdir")  ?? ""
        autoStart  = UserDefaults.standard.bool(forKey:   "backend.autostart")

        // 持续心跳：每 8 秒检查 /info，自动修正状态
        Task { [weak self] in await self?.heartbeatLoop() }
    }

    private func heartbeatLoop() async {
        var isFirst = true
        while true {
            if isFirst {
                isFirst = false          // 启动时立即检测，不等 8 秒
            } else {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
            // 用户主动断开时停止发送心跳请求
            guard !suppressAutoConnect else { continue }
            let apiBase = UserDefaults.standard.string(forKey: "apiBase") ?? "http://localhost:8000"
            let base    = apiBase.trimmingCharacters(in: .init(charactersIn: "/"))
            guard let url = URL(string: "\(base)/info") else { continue }
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 3
            let sess = URLSession(configuration: cfg)
            if let (data, resp) = try? await sess.data(from: url),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode) {
                // 解析模型信息
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let m = json["model"] as? String { modelName = m }
                    if let v = json["is_v2"] as? Bool   { isV2 = v }
                }
                if status != .running {
                    status = .running
                    sysLog("✓  心跳检测：服务已就绪（\(modelName)）")
                }
            } else if status == .running, process == nil {
                status = .stopped
                modelName = ""
                isV2 = false
            }
        }
    }

    // MARK: - Public API

    func startIfNeeded() {
        guard autoStart else { return }
        let apiBase = UserDefaults.standard.string(forKey: "apiBase") ?? "http://localhost:8000"
        if command.isEmpty {
            // 无启动命令时，仅重新开启心跳自动连接（服务已由用户手动启动）
            connect(apiBase: apiBase)
        } else {
            start(apiBase: apiBase)
        }
    }

    /// 仅重新启用心跳自动连接，不启动新进程（适用于服务已在外部运行的情况）
    func connect(apiBase: String) {
        guard process == nil else { return }   // 已有托管进程，不需要纯连接
        suppressAutoConnect = false
        if status == .stopped || status == .starting {
            status = .starting
            readyTask?.cancel()
            readyTask = Task { [weak self] in await self?.waitForReady(apiBase: apiBase) }
            sysLog("🔍  正在检测服务连接…")
        }
    }

    func start(apiBase: String) {
        guard !command.isEmpty else {
            sysLog("⚠️  未配置启动命令，请在设置 → 后端服务中填写")
            return
        }
        guard process == nil else { return }

        suppressAutoConnect = false
        status = .starting
        let wrapped = Self.wrapWithCondaInit(command)
        sysLog("▶  启动后端服务")
        sysLog("   命令: \(command)")
        if wrapped != command { sysLog("   (已自动注入 conda 环境)") }
        if !workingDir.isEmpty { sysLog("   工作目录: \(workingDir)") }

        let proc = Process()
        let p    = Pipe()
        pipe = p

        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-l", "-c", wrapped]

        if !workingDir.isEmpty {
            proc.currentDirectoryURL = URL(fileURLWithPath:
                (workingDir as NSString).expandingTildeInPath)
        }

        // Extend PATH so homebrew / pyenv / conda binaries are found
        var env = ProcessInfo.processInfo.environment
        let home = env["HOME"] ?? ""
        let extra = [
            "/opt/homebrew/bin", "/opt/homebrew/sbin",
            "/usr/local/bin",    "/usr/local/sbin",
            "\(home)/anaconda3/bin",    "\(home)/miniconda3/bin",   "\(home)/miniforge3/bin",
            "/opt/homebrew/anaconda3/bin", "/opt/homebrew/miniconda3/bin",
            "/opt/homebrew/miniforge3/bin", "/opt/anaconda3/bin", "/opt/miniconda3/bin",
        ]
        env["PATH"] = (env["PATH"] ?? "") + ":" + extra.joined(separator: ":")
        proc.environment = env

        proc.standardOutput = p
        proc.standardError  = p

        // Stream output to log file + in-memory buffer
        p.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(data: data, encoding: .utf8) ?? ""
            self?.logQueue.async { self?.writeDataToFile(data) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let lines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
                self.recentLines.append(contentsOf: lines)
                if self.recentLines.count > 300 {
                    self.recentLines = Array(self.recentLines.suffix(300))
                }
            }
        }

        proc.terminationHandler = { [weak self] p in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pipe?.fileHandleForReading.readabilityHandler = nil
                self.pipe    = nil
                self.process = nil
                let code = p.terminationStatus
                if self.status == .running || self.status == .starting {
                    self.status = code == 0 ? .stopped : .error("进程退出 (code \(code))")
                    self.sysLog("■  进程结束，退出码: \(code)")
                }
            }
        }

        do {
            try proc.run()
            process = proc
            sysLog("   PID: \(proc.processIdentifier)")
            readyTask = Task { [weak self] in await self?.waitForReady(apiBase: apiBase) }
        } catch {
            status = .error(error.localizedDescription)
            sysLog("✗  启动失败: \(error)")
            pipe = nil
        }
    }

    func disconnect() {
        suppressAutoConnect = true   // 阻止心跳自动重连
        readyTask?.cancel()
        readyTask = nil
        pipe?.fileHandleForReading.readabilityHandler = nil
        if let proc = process, proc.isRunning {
            proc.terminate()
            sysLog("■  已发送终止信号 (SIGTERM)")
        }
        pipe    = nil
        process = nil
        status  = .stopped
        sysLog("○  已断开连接")
    }

    /// 兼容旧调用（App 退出时终止托管进程）
    func stop() { disconnect() }

    func selectWorkingDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "选择"
        panel.message = "选择后端服务的工作目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        workingDir = url.path
    }

    func revealLogInFinder() {
        ensureLogFileExists()
        NSWorkspace.shared.activateFileViewerSelecting([logFileURL])
    }

    func openLogInConsole() {
        ensureLogFileExists()
        NSWorkspace.shared.open(logFileURL)
    }

    func clearLog() {
        try? "".write(to: logFileURL, atomically: true, encoding: .utf8)
        recentLines = []
    }

    // MARK: - Private helpers

    private func waitForReady(apiBase: String) async {
        let base = apiBase.trimmingCharacters(in: .init(charactersIn: "/"))
        guard let url = URL(string: "\(base)/info") else { return }

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 3
        let sess = URLSession(configuration: cfg)

        // 最多等 15 分钟（VoxCPM 模型加载需要几分钟）
        for attempt in 1...450 {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)   // 2 s
            if let (data, resp) = try? await sess.data(from: url),
               (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let m = json["model"] as? String { modelName = m }
                    if let v = json["is_v2"] as? Bool   { isV2 = v }
                }
                status = .running
                sysLog("✓  服务就绪（第 \(attempt * 2) 秒，\(modelName)）")
                return
            }
            if attempt == 30 { sysLog("⏳  模型加载中，VoxCPM 初始化需要几分钟，请耐心等待…") }
        }
        if !Task.isCancelled {
            status = .error("等待就绪超时（15分钟）")
            sysLog("⚠️  服务未在 15 分钟内响应 /info，请检查命令")
        }
    }

    // Write a system log line (timestamped) to both the file and in-memory buffer
    private func sysLog(_ text: String) {
        let line = "[\(ts())] \(text)"
        recentLines.append(line)
        if recentLines.count > 300 { recentLines = Array(recentLines.suffix(300)) }
        let data = (line + "\n").data(using: .utf8) ?? Data()
        logQueue.async { [weak self] in self?.writeDataToFile(data) }
    }

    nonisolated private func writeDataToFile(_ data: Data) {
        // logFileURL is a let constant — safe to access from nonisolated context
        let url = logFileURL
        if FileManager.default.fileExists(atPath: url.path),
           let fh = try? FileHandle(forWritingTo: url) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            try? data.write(to: url)
        }
    }

    private func ensureLogFileExists() {
        if !FileManager.default.fileExists(atPath: logFileURL.path) {
            FileManager.default.createFile(atPath: logFileURL.path, contents: nil)
        }
    }

    private func ts() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }

    // Swift 层直接查找 conda 安装目录，找到后显式注入 PATH 并 source conda.sh
    private static func wrapWithCondaInit(_ command: String) -> String {
        let home = ProcessInfo.processInfo.environment["HOME"] ?? ""
        let fm   = FileManager.default

        let candidates = [
            "\(home)/miniforge3",
            "\(home)/anaconda3",
            "\(home)/miniconda3",
            "\(home)/opt/anaconda3",
            "\(home)/opt/miniconda3",
            "/opt/homebrew/miniforge3",
            "/opt/homebrew/anaconda3",
            "/opt/homebrew/miniconda3",
            "/opt/miniconda3",
            "/opt/anaconda3",
        ]

        for root in candidates {
            guard fm.fileExists(atPath: "\(root)/bin/conda") else { continue }
            // 找到安装根目录：注入 PATH + source conda.sh（让 conda activate 等可用）
            var parts = ["export PATH='\(root)/bin:\(root)/condabin:$PATH'"]
            let condaSh = "\(root)/etc/profile.d/conda.sh"
            if fm.fileExists(atPath: condaSh) {
                parts.append(". '\(condaSh)'")
            }
            parts.append(command)
            return parts.joined(separator: "; ")
        }

        // 找不到已知路径，直接运行（用户可能用自定义路径）
        return command
    }
}

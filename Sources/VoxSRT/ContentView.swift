import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

// MARK: - Root

struct ContentView: View {
    @StateObject private var vm        = AppViewModel()
    @StateObject private var recorder  = AudioRecorder()
    @StateObject private var player    = AudioPlayback()
    @StateObject private var refPlayer = AudioPlayback()
    @EnvironmentObject var backend: BackendService
    @State private var showSettings    = false
    @State private var refDragOver     = false
    @State private var showAdvanced    = false
    @State private var recordToDelete: GenerationRecord? = nil
    @State private var showTrim        = false
    @State private var trimStart: Double = 0.0
    @State private var trimEnd:   Double = 1.0

    var body: some View {
        HStack(spacing: 0) {
            leftPanel
                .frame(width: 400)
                .background(Color(NSColor.controlBackgroundColor))
            Divider()
            rightPanel
                .frame(minWidth: 400)
        }
        .frame(minWidth: 840, minHeight: 620)
        .toolbar {
            // 状态 chip 紧跟窗口标题（左侧）
            ToolbarItem(placement: .navigation) {
                backendStatusChip
            }
            // 齿轮放右侧
            ToolbarItem(placement: .primaryAction) {
                Button { showSettings.toggle() } label: {
                    Image(systemName: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(vm: vm)
                .environmentObject(backend)
        }
        .alert("删除音频", isPresented: .init(
            get: { recordToDelete != nil },
            set: { if !$0 { recordToDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let rec = recordToDelete { vm.deleteRecord(rec) }
                recordToDelete = nil
            }
            Button("取消", role: .cancel) { recordToDelete = nil }
        } message: {
            if let rec = recordToDelete {
                Text("确定删除 \(rec.indexLabel) 吗？文件将被永久删除，无法撤销。")
            }
        }
        .onAppear {
            // Delegate handles auto-start; this is a no-op safety net
            // (AppDelegate.applicationDidFinishLaunching fires earlier)
        }
    }

    // Toolbar status pill
    var backendStatusChip: some View {
        HStack(spacing: 5) {
            if backend.status == .starting {
                ProgressView().controlSize(.mini)
            } else {
                Circle()
                    .fill(backend.status.dotColor)
                    .frame(width: 7, height: 7)
            }
            Text(backend.status.label)
                .font(.caption)
                .foregroundStyle(.secondary)
            if backend.status == .running, !backend.modelName.isEmpty {
                Text("·").font(.caption).foregroundStyle(.tertiary)
                Text(backend.modelName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Color(NSColor.controlBackgroundColor)))
    }

    // MARK: Left Panel

    var leftPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                refAudioSection
                ultimateCloningRow
                controlInstructionSection
                advancedSettingsSection
                targetTextSection
                generateButton
            }
            .padding(16)
        }
    }

    // ── Reference Audio ───────────────────────────────────────────
    var refAudioSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header row
            HStack {
                Label("参考音频（可选 — 上传后用于克隆）", systemImage: "music.note.list")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if vm.refAudioURL != nil {
                    Button {
                        refPlayer.stop()
                        vm.clearRefAudio()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let url = vm.refAudioURL {
                // ── Waveform player ──────────────────────────────
                VStack(spacing: 6) {
                    // 波形 + 剪切遮罩叠加
                    ZStack {
                        WaveformView(
                            samples:  vm.refAudioSamples,
                            progress: refPlayer.currentURL == url ? refPlayer.playbackProgress : 0
                        )
                        .frame(height: 56)
                        .background(RoundedRectangle(cornerRadius: 8)
                            .fill(Color(NSColor.controlBackgroundColor)))

                        if showTrim {
                            TrimOverlay(start: $trimStart, end: $trimEnd)
                                .frame(height: 56)
                        }
                    }
                    .frame(height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    // Time + controls
                    HStack(spacing: 0) {
                        // Elapsed / total
                        Text(refPlayer.currentURL == url
                             ? formatTime(refPlayer.currentTime)
                             : "0:00")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .leading)

                        Spacer()

                        // << rewind
                        Button {
                            refPlayer.seek(to: max(0, refPlayer.currentTime - 5))
                        } label: {
                            Image(systemName: "gobackward.5").font(.callout)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)

                        // Play / Pause
                        Button {
                            if refPlayer.isPlaying && refPlayer.currentURL == url {
                                refPlayer.pause()
                            } else {
                                refPlayer.play(url: url)
                            }
                        } label: {
                            Image(systemName: refPlayer.isPlaying && refPlayer.currentURL == url
                                  ? "pause.circle.fill" : "play.circle.fill")
                                .font(.title2)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 12)

                        // >> forward
                        Button {
                            refPlayer.seek(to: min(refPlayer.duration, refPlayer.currentTime + 5))
                        } label: {
                            Image(systemName: "goforward.5").font(.callout)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)

                        Spacer()

                        // 文件名 / 时长
                        Text(refPlayer.currentURL == url
                             ? formatTime(refPlayer.duration)
                             : vm.refAudioName)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .frame(width: 36, alignment: .trailing)

                        // 剪刀按钮
                        Button {
                            showTrim.toggle()
                            if showTrim {
                                trimStart = 0; trimEnd = 1
                            }
                        } label: {
                            Image(systemName: showTrim ? "scissors.circle.fill" : "scissors")
                                .font(.callout)
                                .foregroundStyle(showTrim ? Color.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 8)
                    }

                    // 剪切确认行
                    if showTrim {
                        HStack(spacing: 10) {
                            Text(String(format: "%.2fs — %.2fs",
                                        trimStart * vm.refAudioDuration,
                                        trimEnd   * vm.refAudioDuration))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("取消") {
                                showTrim = false
                            }
                            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)

                            Button("确认剪切") {
                                showTrim = false
                                Task { await vm.trimRefAudio(startFraction: trimStart, endFraction: trimEnd) }
                            }
                            .buttonStyle(.borderedProminent).controlSize(.mini)
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.accentColor.opacity(0.06))
                        .strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 1)
                )

            } else {
                // ── Drop zone ────────────────────────────────────
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(
                            refDragOver ? Color.accentColor : Color.secondary.opacity(0.3),
                            style: StrokeStyle(lineWidth: 1.5, dash: [6])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(refDragOver ? Color.accentColor.opacity(0.07) : Color.clear)
                        )
                    VStack(spacing: 5) {
                        Image(systemName: "waveform.badge.plus")
                            .font(.system(size: 26))
                            .foregroundStyle(Color.accentColor)
                        Text("拖入或点击上传参考音频")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 72)
                .contentShape(Rectangle())
                .onTapGesture { vm.openRefAudioPicker() }
                .onDrop(of: [.fileURL], isTargeted: $refDragOver) { providers in
                    if let p = providers.first {
                        _ = p.loadObject(ofClass: URL.self) { url, _ in
                            guard let url else { return }
                            DispatchQueue.main.async { vm.loadRefAudio(from: url) }
                        }
                    }
                    return true
                }
            }

            // Record button
            Button {
                if recorder.isRecording {
                    if let url = recorder.stop() { vm.loadRefAudio(from: url) }
                } else { recorder.requestAndStart() }
            } label: {
                Label(
                    recorder.isRecording ? "停止录音  \(recorder.elapsedSeconds)s" : "直接录音",
                    systemImage: recorder.isRecording ? "stop.circle.fill" : "mic.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(recorder.isRecording ? .red : nil)
        }
    }

    // ── 极致克隆模式 toggle ────────────────────────────────────────
    var ultimateCloningRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("极致克隆模式").font(.subheadline.weight(.semibold))
                    Text("自动识别参考音频文本，完整还原音色、节奏、情感等全部声音细节。识别结果会自动填入控制指令框（可继续编辑）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                // 始终占位，避免出现/消失时引起布局跳动
                Button("重新识别") { vm.runASR() }
                    .font(.caption2).buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    .opacity(vm.ultimateCloningMode && !vm.isRunningASR && !vm.asrTranscript.isEmpty ? 1 : 0)
                    .allowsHitTesting(vm.ultimateCloningMode && !vm.isRunningASR && !vm.asrTranscript.isEmpty)
                Toggle("", isOn: $vm.ultimateCloningMode)
                .labelsHidden()
                .toggleStyle(CompactSwitchStyle())
                .disabled(vm.refAudioURL == nil)
                .onChange(of: vm.ultimateCloningMode) {
                    if vm.ultimateCloningMode, vm.refAudioURL != nil, vm.asrTranscript.isEmpty {
                        vm.runASR()
                    }
                }
            }

            // ASR 进行中提示
            if vm.ultimateCloningMode && vm.isRunningASR {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在识别参考音频文本…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(vm.ultimateCloningMode
                      ? Color.accentColor.opacity(0.06)
                      : Color(NSColor.controlBackgroundColor))
                .strokeBorder(
                    vm.ultimateCloningMode ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.15),
                    lineWidth: 1
                )
        )
    }

    // ── Control Instruction ───────────────────────────────────────
    var controlInstructionSection: some View {
        // 仅 VoxCPM2 支持控制指令；未连接时保留可编辑（允许提前填写）
        let supported = backend.isV2 || backend.status != .running
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("控制指令", systemImage: "text.bubble")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(supported ? .primary : .tertiary)
                if !supported {
                    Text("当前模型不支持")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
            }
            TextField(
                "例：纪录片旁白风格，语速适中，沉稳清晰…",
                text: $vm.controlInstruction,
                axis: .vertical
            )
            .lineLimit(2...3)
            .textFieldStyle(.roundedBorder)
            .disabled(!supported)
            .opacity(supported ? 1 : 0.4)
        }
    }

    // ── Advanced Settings (popover — floats over content) ─────────
    var advancedSettingsSection: some View {
        Button { showAdvanced.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "gearshape")
                    .foregroundStyle(.secondary)
                Text("高级设置")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showAdvanced ? 180 : 0))
                    .animation(.easeInOut(duration: 0.15), value: showAdvanced)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())           // ← entire row is clickable
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(NSColor.controlBackgroundColor))
                .strokeBorder(Color.secondary.opacity(0.15), lineWidth: 1)
        )
        .popover(isPresented: $showAdvanced, arrowEdge: .trailing) {
            AdvancedSettingsPopover(vm: vm)
        }
    }

    // ── Target Text ───────────────────────────────────────────────
    var targetTextSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("目标文本", systemImage: "doc.text")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if case .srtFile = vm.inputMode {
                    Button("清除") { vm.clearInput() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            }

            inputTextBody

            // Upload SRT button
            if case .freeText = vm.inputMode {
                Button {
                    vm.openSRTPicker()
                } label: {
                    Label("上传 SRT 文件", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .font(.caption)
            }
        }
    }

    @ViewBuilder
    var inputTextBody: some View {
        switch vm.inputMode {
        case .freeText(let text):
            TextEditor(text: Binding(get: { text }, set: { vm.freeText = $0 }))
                .font(.body)
                .frame(minHeight: 110, maxHeight: 160)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                )
        case .srtFile(let entries, let fn):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.fill").foregroundStyle(Color.accentColor)
                    Text(fn).font(.callout.bold()).lineLimit(1)
                    Text("· \(entries.count) 条").foregroundStyle(.secondary)
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(entries.prefix(50)) { e in
                            Text("\(e.index). \(e.text)").font(.caption).lineLimit(2)
                        }
                        if entries.count > 50 {
                            Text("… 共 \(entries.count) 条").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(height: 110)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(NSColor.textBackgroundColor))
                    .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
            )
        }
    }

    // ── Generate Button ───────────────────────────────────────────
    var generateButton: some View {
        VStack(spacing: 8) {
            Button {
                if vm.isGenerating { vm.cancelGeneration() }
                else { player.stop(); vm.generate() }
            } label: {
                Label(
                    vm.isGenerating ? "取消" : "开始生成",
                    systemImage: vm.isGenerating ? "stop.fill" : "play.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(vm.isGenerating ? .red : .accentColor)
            .disabled(!vm.isGenerating && vm.inputMode.isEmpty)
        }
    }

    // MARK: Right Panel

    var rightPanel: some View {
        VStack(spacing: 0) {
            resultSection
                .padding(18)
            Divider()
            historySection
        }
    }

    var resultSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("生成结果").font(.headline)
                if let rec = vm.currentRecord {
                    Text(rec.indexLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor))
                }
                Spacer()
            }

            // ── 波形区 ────────────────────────────────────────────
            ZStack(alignment: .leading) {
                WaveformView(
                    samples: vm.currentRecord?.waveformSamples ?? [],
                    progress: {
                        if vm.isGenerating { return vm.generationProgress }
                        if let rec = vm.currentRecord,
                           player.isPlaying, player.currentURL == rec.audioURL {
                            return player.playbackProgress
                        }
                        return 0
                    }()
                )
                .frame(height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(Color(NSColor.controlBackgroundColor)))

                if vm.isGenerating {
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.accentColor.opacity(0.15))
                            .frame(width: vm.generationProgress > 0
                                   ? geo.size.width * vm.generationProgress
                                   : geo.size.width * 0.05)   // 无进度时显示细线表示"已开始"
                            .animation(.linear(duration: 0.3), value: vm.generationProgress)
                    }
                    .frame(height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .allowsHitTesting(false)
                }
            }
            .frame(height: 80)

            // ── Seek 进度条（仅播放时显示）──────────────────────────
            if let rec = vm.currentRecord, !vm.isGenerating {
                Slider(
                    value: Binding(
                        get: { player.currentURL == rec.audioURL ? player.playbackProgress : 0 },
                        set: { player.seek(to: $0 * player.duration) }
                    )
                )
                .tint(Color.accentColor)
                .frame(height: 14)
                .padding(.vertical, -2)
            }

            // ── 控制行（固定高度，内容原地切换）─────────────────────
            HStack(spacing: 0) {
                if vm.isGenerating {
                    ProgressView().controlSize(.small)
                    if vm.generationProgress > 0 {
                        // 有真实进度（服务端钩子或 SRT 多条）
                        ProgressView(value: vm.generationProgress)
                            .tint(Color.accentColor)
                            .padding(.horizontal, 8)
                        Text(String(format: "%.0f%%", vm.generationProgress * 100))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 36)
                    } else {
                        // 钩子未触发或尚未开始，显示等待文字
                        Text("正在生成…")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.leading, 6)
                    }
                    Spacer()
                    Text(vm.statusMessage)
                        .font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(1)
                } else if let rec = vm.currentRecord {
                    // 时间
                    Text(player.currentURL == rec.audioURL
                         ? formatTime(player.currentTime) : "0:00")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .leading)

                    Spacer()

                    // ← 5s
                    Button {
                        player.seek(to: max(0, player.currentTime - 5))
                    } label: {
                        Image(systemName: "gobackward.5").font(.callout)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)

                    // Play / Pause
                    Button {
                        if player.isPlaying && player.currentURL == rec.audioURL {
                            player.pause()
                        } else {
                            player.play(url: rec.audioURL)
                        }
                    } label: {
                        Image(systemName: player.isPlaying && player.currentURL == rec.audioURL
                              ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title2)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 12)

                    // +5s
                    Button {
                        player.seek(to: min(player.duration, player.currentTime + 5))
                    } label: {
                        Image(systemName: "goforward.5").font(.callout)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)

                    Spacer()

                    // 总时长
                    Text(rec.durationFormatted)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .frame(width: 36, alignment: .trailing)

                    // 查看
                    Button { vm.revealInFinder(rec) } label: {
                        Image(systemName: "folder").font(.callout)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .padding(.leading, 12)
                } else {
                    Text("等待生成…")
                        .font(.caption).foregroundStyle(.tertiary)
                    Spacer()
                }
            }
            .frame(height: 28)
            .animation(.easeInOut(duration: 0.2), value: vm.isGenerating)
        }
        .frame(height: 172)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    var historySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("历史生成记录").font(.headline)
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 8)

            Divider()
            if vm.history.isEmpty {
                Text("暂无记录")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(vm.history) { rec in
                        HistoryRow(
                            record: rec,
                            isLoaded: vm.currentRecord?.id == rec.id,
                            onLoad: {
                                vm.currentRecord = rec
                                player.stop()
                                player.play(url: rec.audioURL)
                            },
                            onReveal: { vm.revealInFinder(rec) },
                            onDelete: { recordToDelete = rec }
                        )
                        .id(rec.id)
                    }
                    .listStyle(.inset)
                    .onChange(of: vm.history.first?.id) { _, newID in
                        if let id = newID {
                            withAnimation { proxy.scrollTo(id, anchor: .top) }
                        }
                    }
                }
            }
        }
    }

    private func formatTime(_ t: TimeInterval) -> String {
        String(format: "%d:%02d", Int(t)/60, Int(t)%60)
    }
}

// MARK: - Advanced Settings Popover (floats over content, no layout impact)

struct AdvancedSettingsPopover: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("高级设置").font(.headline)

            // 降噪增强
            Toggle(isOn: $vm.denoiseRef) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("参考音频降噪增强").font(.subheadline)
                    Text("克隆前使用 ZipEnhancer 对参考音频进行降噪处理")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            // 文本规范化
            Toggle(isOn: $vm.normalizeText) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("文本规范化").font(.subheadline)
                    Text("自动规范化数字、日期及缩写（基于 wetext）")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Divider()

            // CFG slider
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("CFG（引导强度）")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    Spacer()
                    Text(String(format: "%.1f", vm.cfgValue))
                        .font(.system(.body, design: .monospaced))
                        .monospacedDigit()
                    Button { vm.cfgValue = 2.0 } label: {
                        Image(systemName: "arrow.counterclockwise").font(.caption)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Text("数值越高 → 越贴合提示/参考音色；数值越低 → 生成风格更自由")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text("1").font(.caption2).foregroundStyle(.tertiary)
                    Slider(value: $vm.cfgValue, in: 1.0...3.0, step: 0.1)
                    Text("3").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(18)
        .frame(width: 320)
    }
}

// MARK: - History Row
struct HistoryRow: View {
    let record: GenerationRecord
    let isLoaded: Bool
    let onLoad: () -> Void
    let onReveal: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(record.indexLabel)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(isLoaded ? Color.accentColor : .secondary)
                .frame(width: 40, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(record.textPreview.isEmpty ? "(无文本)" : record.textPreview)
                    .lineLimit(1)
                    .font(.callout)
                    .foregroundStyle(isLoaded ? Color.accentColor : .primary)
                HStack(spacing: 6) {
                    Text(record.dateFormatted)
                    Text("·")
                    Text(record.durationFormatted)
                    if !record.sourceFileName.isEmpty {
                        Text("· \(record.sourceFileName)").lineLimit(1)
                    }
                }
                .font(.caption2).foregroundStyle(.tertiary)
            }

            Spacer()

            // 在 Finder 中定位到具体文件
            Button(action: onReveal) {
                Image(systemName: "folder").font(.callout).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            // 删除
            Button(action: onDelete) {
                Image(systemName: "trash").font(.callout).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .padding(.leading, 4)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(isLoaded ? Color.accentColor.opacity(0.08) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onLoad() }
    }
}

// MARK: - Trim Overlay
struct TrimOverlay: View {
    @Binding var start: Double  // 0…1
    @Binding var end:   Double  // 0…1

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                // 左侧遮罩（剪掉部分）
                Rectangle()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: w * start)

                // 右侧遮罩
                Rectangle()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: w * (1 - end))
                    .offset(x: w * end)

                // 保留区域边框
                Rectangle()
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                    .frame(width: max(0, w * (end - start)))
                    .offset(x: w * start)

                // 左侧拖动把手
                trimHandle(color: .accentColor)
                    .offset(x: w * start - 10)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            start = max(0, min(end - 0.02, v.location.x / w))
                        })

                // 右侧拖动把手
                trimHandle(color: .accentColor)
                    .offset(x: w * end - 10)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            end = min(1, max(start + 0.02, v.location.x / w))
                        })
            }
        }
    }

    private func trimHandle(color: Color) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(color)
            .frame(width: 4, height: 28)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.white.opacity(0.4))
                    .frame(width: 2, height: 14)
            )
            .frame(width: 20, height: 56)  // 扩大点击热区
            .contentShape(Rectangle())
    }
}

// MARK: - Settings Sheet
struct SettingsSheet: View {
    @ObservedObject var vm: AppViewModel
    @EnvironmentObject var backend: BackendService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // ── 标题行（含 X 按钮）────────────────────────────────
            HStack(alignment: .center) {
                Text("设置").font(.title2.bold())
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color(NSColor.tertiaryLabelColor))
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
            }

            // ── VoxCPM 服务 ───────────────────────────────────────
            settingSection(title: "VoxCPM 服务", icon: "server.rack") {
                // 地址 + 连接/断开
                HStack(spacing: 8) {
                    TextField("http://localhost:8000", text: $vm.apiBase)
                        .textFieldStyle(.roundedBorder)
                    if backend.status.isActive {
                        Button("断开") { backend.disconnect() }
                            .buttonStyle(.bordered).tint(.red)
                    } else {
                        Button("连接") { backend.connect(apiBase: vm.apiBase) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                // 状态行
                HStack(spacing: 6) {
                    if backend.status == .starting {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle().fill(backend.status.dotColor).frame(width: 7, height: 7)
                    }
                    Text(backend.status.label).font(.caption).foregroundStyle(.secondary)
                    if backend.status == .running, !backend.modelName.isEmpty {
                        Text("·").font(.caption).foregroundStyle(.tertiary)
                        Text(backend.modelName).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            // ── 音频存储路径 ──────────────────────────────────────
            settingSection(title: "音频存储路径", icon: "folder") {
                HStack {
                    TextField("留空使用默认路径（Documents/VoxSRT）",
                              text: $vm.audioSavePath)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                    Button("选择…") { vm.selectAudioSaveDir() }
                        .buttonStyle(.bordered)
                    Button {
                        vm.openAudioFolder()
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .help("打开存储文件夹")
                }
            }

            Spacer()
        }
        .padding(24)
        .frame(width: 460, height: 240)
    }

    @ViewBuilder
    private func settingSection<Content: View>(
        title: String, icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.headline)
            content()
        }
    }
}

// MARK: - Compact Switch Style
struct CompactSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn
                          ? Color.accentColor
                          : Color(NSColor.separatorColor).opacity(0.6))
                    .frame(width: 34, height: 18)
                Circle()
                    .fill(.white)
                    .frame(width: 14, height: 14)
                    .padding(2)
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
            }
            .animation(.spring(response: 0.2, dampingFraction: 0.8),
                       value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .opacity(1)
    }
}

// MARK: - Audio Playback
@MainActor
class AudioPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isPlaying    = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration:    TimeInterval = 0
    @Published var currentURL:  URL? = nil

    private var player: AVAudioPlayer?
    private var timer: Timer?

    var playbackProgress: Double {
        duration > 0 ? currentTime / duration : 0
    }

    func play(url: URL) {
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        player = p; p.delegate = self; p.prepareToPlay()
        duration   = p.duration
        currentURL = url
        p.play()
        isPlaying = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.currentTime = self?.player?.currentTime ?? 0 }
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        timer?.invalidate()
    }

    func stop() {
        player?.stop()
        isPlaying = false; currentTime = 0; currentURL = nil
        timer?.invalidate()
    }

    func seek(to time: TimeInterval) {
        player?.currentTime = time
        currentTime = time
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully _: Bool) {
        Task { @MainActor in self.stop() }
    }
}

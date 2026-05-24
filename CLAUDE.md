# VoxSRT — Claude 开发指南

## 项目概览

macOS 原生 SwiftUI 应用，前后端分离：
- **客户端**：Swift / SwiftUI，macOS 14+，arm64 M 系列
- **后端**：Python FastAPI + VoxCPM + Whisper，用户手动启动，客户端不托管进程

## 架构

```
AppViewModel          主状态（@MainActor ObservableObject）
  └─ VoxCPMEngine     HTTP 客户端，纯 async/await，无 actor 隔离
BackendService        心跳检测 + 模型信息（@MainActor ObservableObject）
ContentView           主界面，拆分为 leftPanel / rightPanel
  ├─ refAudioSection      参考音频（波形 + 裁剪）
  ├─ resultSection        生成结果（波形 + 播放）
  ├─ historySection       历史记录列表
  └─ SettingsSheet        设置面板（sheet）
GenerationRecord      历史记录数据模型（Codable，JSON 持久化）
AudioAssembler        PCM 拼接 + WAV 文件写入
WaveformView          波形渲染（SwiftUI Canvas）
```

## 关键约定

### 并发模型
- `AppViewModel` 和 `BackendService` 均为 `@MainActor`
- 进度轮询 **必须用 `Task.detached`**，否则与 `generateBuffer`（也在 MainActor）竞争，轮询被阻塞：
  ```swift
  let pollTask = Task.detached { [weak self] in
      ...
      await MainActor.run { self?.generationProgress = p }
  }
  ```
- `VoxCPMEngine.generateBuffer` 无 actor 隔离，内部 `session.data(for:)` 挂起时会释放 MainActor

### 进度追踪
- 后端用 tqdm monkey-patch 实时报告 LM 步数，前端每 0.3s 轮询 `/progress`
- LM 遇停止符提前退出，进度不会到 100%；前端在 `generateBuffer` 返回后自行设 `generationProgress = 1.0` + `Task.sleep(300ms)` 保证 100% 帧可见
- **不要**再给后端加 CFM/estimator hook 做进度归一，会让进度计算混乱

### 后端进度 API（server.py）
```python
class _ProgressTracker:
    def start(self)           # generate 开始时调用
    def set_total(self, n)    # tqdm init 时更新 total（只增不减）
    def tick(self, n=1)       # tqdm update 时计步
    def finish(self)          # generate 结束时 step=total
```
tqdm hook 挂在 `tqdm.tqdm.__init__` 和 `tqdm.tqdm.update`，model loading 期间 `running=False` 不会误触发。

### BackendService 心跳
- `heartbeatLoop` 第一次循环**不等待**（启动即检测），之后每 8 秒一次
- `suppressAutoConnect = true` 时心跳停止发 HTTP 请求（用户主动断开后使用）
- 心跳解析 `/info` 响应，更新 `modelName` 和 `isV2`

### 历史记录持久化
- 路径：`~/Library/Application Support/VoxSRT/history.json`
- 启动时 `loadHistory()` 过滤已删除文件，保留最近 30 条
- `GenerationRecord` 必须 `Codable`；`id: UUID` 需显式 `init` 才能正确序列化

### 参考音频时长
- `refAudioDuration` 在 `loadRefAudio(from:)` 时通过 `AVAudioFile` 读取，**不依赖播放器**
- 裁剪时间显示用 `vm.refAudioDuration`，不用 `refPlayer.duration`（未播放时为 0）

### 音频裁剪（trimRefAudio）
- 用 `AVAudioFile.framePosition` + `read(into:frameCount:)` 按帧范围读取
- 写入 `FileManager.default.temporaryDirectory` 临时 WAV，再 `loadRefAudio` 重新加载

### 模型版本检测
- 后端：`isinstance(vox.tts_model, VoxCPM2Model)` 判断，`/info` 返回 `is_v2`
- 前端：`backend.isV2 == false && backend.status == .running` 时禁用控制指令输入框

## 文件职责速查

| 文件 | 职责 |
|------|------|
| `AppViewModel.swift` | 生成流程、历史、参考音频、裁剪、存储路径 |
| `BackendService.swift` | 心跳检测、进程启动（可选）、日志 |
| `ContentView.swift` | 全部 UI，`SettingsSheet`、`TrimOverlay`、`HistoryRow`、`AudioPlayback` |
| `VoxCPMEngine.swift` | `/generate`、`/asr` HTTP 请求，WAV → PCM 解码 |
| `GenerationRecord.swift` | 历史数据模型，`indexLabel`、`durationFormatted`、`suggestedFileName` |
| `AudioAssembler.swift` | SRT 批量合成结果拼接，`writeWAV` |
| `WaveformView.swift` | 波形采样提取（`extractSamples`）+ Canvas 渲染 |
| `SRTParser.swift` | SRT 文本解析 → `[SRTEntry]` |
| `server/server.py` | FastAPI 推理服务，tqdm hook，`/info /progress /generate /asr` |

## 后端 API 一览

```
GET  /info        → {status, model, is_v2}
GET  /progress    → {progress, step, total, running}
POST /generate    → WAV bytes（Content-Type: audio/wav）
POST /asr         → {text}
```

## 常见陷阱

- **`Task.detached` vs `Task { @MainActor }`**：进度轮询必须 detached，否则被 MainActor 序列化阻塞
- **进度归一化**：不要在后端把 LM 早停的进度映射到 100%，会让进度数据不准确；前端自己在完成时设 1.0
- **tqdm hook 误触发**：model loading 时也有 tqdm，靠 `running=False` 门控，不要去掉这个判断
- **`Data(contentsOf:)` 阻塞**：`VoxCPMEngine` 读取参考音频用同步 IO，大文件时会短暂阻塞 MainActor，暂不影响使用但注意不要在 MainActor 上加更多同步 IO
- **SwiftUI 帧合并**：`generationProgress = 1.0` 和 `isGenerating = false` 连续赋值会被合并为一帧，用 `Task.sleep(300ms)` 分隔，确保 100% 进度帧可见
- **历史列表自动滚动**：用 `ScrollViewReader` + `.onChange(of: vm.history.first?.id)` 实现，新记录插入后自动滚到顶部

## 模型结构（VoxCPM2，已确认）

```
tts_model
├── base_lm          [MiniCPMModel]   — LM 自回归，tqdm 追踪
├── feat_decoder     [UnifiedCFM]
│   └── estimator    [VoxCPMLocDiT]  — CFM 阶段（10 步，快速）
├── feat_encoder     [VoxCPMLocEnc]
├── audio_vae        [AudioVAE]
└── residual_lm      [MiniCPMModel]
```

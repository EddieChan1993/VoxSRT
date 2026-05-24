# VoxSRT

macOS 原生字幕转语音工具。输入自由文本或 SRT 字幕文件，通过 VoxCPM 模型合成高质量语音，支持参考音频克隆和风格控制。

## 功能

- **自由文本 / SRT 双模式**：单段文本直接合成，或上传 SRT 文件批量按时间轴合成
- **参考音频克隆**：上传参考音频，克隆音色；支持波形预览、拖拽裁剪
- **极致克隆模式**：ASR 识别参考音频文本，完整还原音色、节奏、情感
- **控制指令**：通过自然语言描述风格（仅 VoxCPM2 支持）
- **实时进度**：前端轮询后端进度，与 LM 自回归步数同步
- **历史记录**：持久化最近 30 条，支持双击加载、一键定位到文件
- **自定义存储路径**：音频默认保存至 `Documents/VoxSRT`，可自定义

## 目录结构

```
VoxSRT/
├── Sources/VoxSRT/         # macOS SwiftUI 客户端
│   ├── AppViewModel.swift      主状态管理（生成、历史、参考音频）
│   ├── BackendService.swift    后端连接管理（心跳、进程启动）
│   ├── ContentView.swift       主界面 + 设置面板
│   ├── VoxCPMEngine.swift      HTTP 客户端（/generate /asr）
│   ├── GenerationRecord.swift  历史记录数据模型（Codable）
│   ├── AudioAssembler.swift    PCM 拼接 + WAV 写入
│   ├── AudioRecorder.swift     麦克风录音
│   ├── WaveformView.swift      波形绘制
│   └── SRTParser.swift         SRT 解析
└── server/
    └── server.py               FastAPI 推理服务
```

## 环境要求

| 组件 | 要求 |
|------|------|
| macOS | 14.0+ |
| Xcode / Swift | Swift 5.9+ |
| Python | 3.10+ |
| 硬件 | Apple Silicon 推荐（M 系列） |

## 快速开始

### 1. 下载模型

模型文件体积较大，不含在本仓库中，需单独下载后放到 `server/models/` 目录。

| 模型 | 说明 | 下载地址 |
|------|------|----------|
| **VoxCPM2**（推荐） | 支持控制指令 + 参考音频克隆 | [HuggingFace](https://huggingface.co/openbmb/VoxCPM2) |
| VoxCPM1.5 | 仅支持参考音频克隆 | [HuggingFace](https://huggingface.co/openbmb/VoxCPM) |

```bash
# 使用 huggingface-cli 下载（推荐）
pip install huggingface_hub
huggingface-cli download openbmb/VoxCPM2 --local-dir server/models/VoxCPM2

# 或 git lfs clone
git lfs install
git clone https://huggingface.co/openbmb/VoxCPM2 server/models/VoxCPM2
```

下载完成后目录结构：
```
server/models/
└── VoxCPM2/
    ├── model.safetensors
    ├── audiovae.pth
    ├── config.json
    └── tokenizer.json
```

### 2. 启动后端服务

```bash
cd server
pip install voxcpm fastapi uvicorn soundfile openai-whisper

# 使用默认模型路径（server/models/VoxCPM1.5）
python server.py

# 指定模型路径
python server.py --model server/models/VoxCPM2 --port 8000
```

服务启动后监听 `http://localhost:8000`，加载完成输出：
```
✓ VoxCPM2 加载完成
✓ Whisper 加载完成，服务就绪
✓ tqdm 进度钩子已注入
```

### 2. 编译并运行客户端

```bash
swift build
.build/debug/VoxSRT
```

或用 Xcode 直接打开 `Package.swift` 运行。

## 后端 API

| 端点 | 方法 | 说明 |
|------|------|------|
| `/info` | GET | 服务状态、模型名称、是否 VoxCPM2 |
| `/progress` | GET | 当前推理进度 `{progress, step, total, running}` |
| `/generate` | POST | 文本转语音，返回 WAV 音频流 |
| `/asr` | POST | 音频转文字（Whisper） |

### `/generate` 请求参数

```json
{
  "target_text": "要合成的文本",
  "cfg_value": 2.0,
  "control_instruction": "纪录片旁白风格，沉稳清晰",
  "ref_audio_wav_base64": "<base64>",
  "ref_audio_wav_format": "wav",
  "prompt_wav_base64": "<base64>",
  "prompt_text": "参考音频的文字内容",
  "use_prompt_text": false,
  "do_normalize": false,
  "denoise": false,
  "inference_timesteps": 10
}
```

## 进度追踪原理

后端通过 monkey-patch `tqdm.tqdm.update` 实时追踪 LM 自回归生成步数：

```
POST /generate
  └─ vox.generate()
       ├─ LM 阶段：tqdm hook → _prog.tick() × N 步
       └─ CFM 阶段：快速，前端收到响应后自动设为 100%
```

客户端每 0.3 秒轮询 `/progress`，独立 `Task.detached` 线程更新进度，不阻塞主 actor。

## 数据存储

| 路径 | 内容 |
|------|------|
| `~/Documents/VoxSRT/` | 生成的 WAV 音频（默认，可自定义） |
| `~/Library/Application Support/VoxSRT/history.json` | 历史记录（最近 30 条） |
| `~/Library/Logs/VoxSRT/backend.log` | 后端日志 |

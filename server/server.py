#!/usr/bin/env python3
"""
VoxSRT Backend Server — VoxCPM2 + Whisper
安装依赖: pip3 install voxcpm fastapi uvicorn soundfile openai-whisper
启动命令: python3 server.py
"""

import argparse, base64, io, os, tempfile, traceback, threading

from fastapi import FastAPI, HTTPException
from fastapi.responses import Response
from pydantic import BaseModel
import soundfile as sf

# ── 命令行参数 ─────────────────────────────────────────────────────────────
_MODELS_DIR = os.path.join(os.path.dirname(__file__), "models")
_DEFAULT_MODEL = os.path.join(_MODELS_DIR, "VoxCPM1.5")

parser = argparse.ArgumentParser(description="VoxSRT Backend Server")
parser.add_argument("--model", default=_DEFAULT_MODEL,
                    help=f"模型路径或 HuggingFace ID（默认: {_DEFAULT_MODEL}）")
parser.add_argument("--port", type=int, default=8000, help="端口（默认: 8000）")
args, _ = parser.parse_known_args()

app = FastAPI(title="VoxSRT Backend")

# ── 启动时加载模型 ─────────────────────────────────────────────────────────
model_name = os.path.basename(args.model)
print(f"正在加载模型 [{model_name}]…")
from voxcpm import VoxCPM
vox = VoxCPM.from_pretrained(args.model, load_denoiser=True)
print(f"✓ {model_name} 加载完成")

print("正在加载 Whisper 语音识别模型…")
import whisper
asr_model = whisper.load_model("small")
print("✓ Whisper 加载完成，服务就绪，监听 http://localhost:8000")

# ── 模型类型检测 ───────────────────────────────────────────────────────────
from voxcpm.model.voxcpm2 import VoxCPM2Model
_is_v2 = isinstance(vox.tts_model, VoxCPM2Model)
_model_display = "VoxCPM2" if _is_v2 else model_name
print(f"  模型类型: {_model_display}（{'支持可控克隆' if _is_v2 else '仅支持极致克隆'}）")

# ── 推理进度追踪（tqdm hook 追踪 LM 实际步数）────────────────────────────
class _ProgressTracker:
    def __init__(self):
        self._lock   = threading.Lock()
        self.step    = 0
        self.total   = 1
        self.running = False

    def start(self):
        with self._lock:
            self.step    = 0
            self.total   = 1
            self.running = True

    def set_total(self, total: int):
        with self._lock:
            if self.running and total > self.total:
                self.total = total
                self.step  = 0

    def tick(self, n: int = 1):
        with self._lock:
            if self.running:
                self.step = min(self.step + n, self.total)

    def finish(self):
        with self._lock:
            self.step    = self.total
            self.running = False

    def as_dict(self):
        with self._lock:
            p = self.step / self.total if self.total > 0 else 0.0
            return {"progress": round(p, 4), "step": self.step,
                    "total": self.total, "running": self.running}

_prog = _ProgressTracker()

# ── tqdm hook：实时跟踪 LM 自回归步数 ────────────────────────────────────
import tqdm as _tqdm_mod

_orig_tqdm_init   = _tqdm_mod.tqdm.__init__
_orig_tqdm_update = _tqdm_mod.tqdm.update

def _hooked_tqdm_init(self, iterable=None, *args, **kwargs):
    _orig_tqdm_init(self, iterable, *args, **kwargs)
    total = getattr(self, "total", None)
    if total and isinstance(total, int) and total > 1:
        _prog.set_total(total)

def _hooked_tqdm_update(self, n=1):
    _orig_tqdm_update(self, n)
    _prog.tick(n if isinstance(n, int) else 1)

_tqdm_mod.tqdm.__init__ = _hooked_tqdm_init
_tqdm_mod.tqdm.update   = _hooked_tqdm_update
print("✓  tqdm 进度钩子已注入")

# ── /info ─────────────────────────────────────────────────────────────────
@app.get("/info")
def info():
    return {"status": "ok", "model": _model_display, "is_v2": _is_v2}

# ── /progress ─────────────────────────────────────────────────────────────
@app.get("/progress")
def progress():
    return _prog.as_dict()

# ── /generate ─────────────────────────────────────────────────────────────
class GenerateReq(BaseModel):
    target_text: str
    cfg_value: float = 2.0
    control_instruction: str = ""
    ref_audio_wav_base64: str = ""
    ref_audio_wav_format: str = "wav"
    prompt_wav_base64: str = ""
    prompt_wav_format: str = "wav"
    prompt_text: str = ""
    use_prompt_text: bool = False
    do_normalize: bool = False
    denoise: bool = False
    inference_timesteps: int = 10

@app.post("/generate")
def generate(req: GenerateReq):
    if req.control_instruction and not req.use_prompt_text and _is_v2:
        full_text = f"({req.control_instruction}){req.target_text}"
    else:
        full_text = req.target_text

    _prog.start()
    try:
        with tempfile.TemporaryDirectory() as tmp:
            kwargs = dict(
                text=full_text,
                cfg_value=req.cfg_value,
                inference_timesteps=req.inference_timesteps,
            )

            if req.use_prompt_text and req.prompt_wav_base64:
                p = os.path.join(tmp, f"prompt.{req.prompt_wav_format}")
                with open(p, "wb") as f:
                    f.write(base64.b64decode(req.prompt_wav_base64))
                kwargs["prompt_wav_path"] = p
                kwargs["prompt_text"]     = req.prompt_text
                if _is_v2:
                    kwargs["reference_wav_path"] = p

            elif req.ref_audio_wav_base64 and _is_v2:
                p = os.path.join(tmp, f"ref.{req.ref_audio_wav_format}")
                with open(p, "wb") as f:
                    f.write(base64.b64decode(req.ref_audio_wav_base64))
                kwargs["reference_wav_path"] = p

            wav = vox.generate(**kwargs)

        _prog.finish()
        buf = io.BytesIO()
        sf.write(buf, wav, vox.tts_model.sample_rate, format="WAV")
        return Response(content=buf.getvalue(), media_type="audio/wav")

    except Exception as e:
        _prog.finish()
        traceback.print_exc()
        raise HTTPException(status_code=500, detail=str(e))

# ── /asr ──────────────────────────────────────────────────────────────────
class ASRReq(BaseModel):
    wav_base64: str
    wav_format: str = "wav"

@app.post("/asr")
def asr(req: ASRReq):
    with tempfile.TemporaryDirectory() as tmp:
        p = os.path.join(tmp, f"audio.{req.wav_format}")
        with open(p, "wb") as f:
            f.write(base64.b64decode(req.wav_base64))
        result = asr_model.transcribe(p)
    return {"text": result["text"]}

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=args.port)

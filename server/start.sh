#!/bin/bash
# VoxSRT 后端服务启动脚本
#
# 用法：
#   bash start.sh                        # 默认用 VoxCPM1.5
#   bash start.sh voxcpm2                # 用 VoxCPM2（2B，高质量，吃内存）
#   bash start.sh voxcpm1.5              # 用 VoxCPM1.5（0.5B，推荐）
#   bash start.sh voxcpm-0.5b            # 用 VoxCPM-0.5B
#   bash start.sh /完整/模型/路径        # 指定自定义路径

PYTHON=/opt/homebrew/bin/python3.11
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MODELS_DIR="$SCRIPT_DIR/models"

# ── 解析模型参数 ─────────────────────────────────────────────────────────────
MODEL_ARG="${1:-voxcpm1.5}"

case "$(echo "$MODEL_ARG" | tr '[:upper:]' '[:lower:]')" in
    voxcpm2)        MODEL_PATH="$MODELS_DIR/VoxCPM2" ;;
    voxcpm1.5)      MODEL_PATH="$MODELS_DIR/VoxCPM1.5" ;;
    voxcpm-0.5b)    MODEL_PATH="$MODELS_DIR/VoxCPM-0.5B" ;;
    /*)             MODEL_PATH="$MODEL_ARG" ;;   # 完整路径直接用
    *)              MODEL_PATH="$MODELS_DIR/$MODEL_ARG" ;;
esac

# ── 检查模型目录 ─────────────────────────────────────────────────────────────
if [ ! -d "$MODEL_PATH" ]; then
    echo "❌ 模型目录不存在: $MODEL_PATH"
    echo ""
    echo "已下载的模型："
    ls "$MODELS_DIR" 2>/dev/null | sed 's/^/  - /' || echo "  （models 目录为空）"
    echo ""
    echo "请先下载模型文件放入 $MODELS_DIR/<模型名>/ 目录"
    exit 1
fi

# ── 清理旧进程，释放内存 ─────────────────────────────────────────────────────
PIDS=$(pgrep -f "server.py" 2>/dev/null)
if [ -n "$PIDS" ]; then
    echo "⏹  发现旧服务进程 (PID: $PIDS)，正在停止…"
    kill $PIDS 2>/dev/null
    # 等待进程退出（最多 10 秒）
    for i in $(seq 1 10); do
        sleep 1
        if ! pgrep -f "server.py" > /dev/null 2>&1; then
            break
        fi
        if [ $i -eq 10 ]; then
            echo "  强制终止…"
            kill -9 $PIDS 2>/dev/null
            sleep 1
        fi
    done
    echo "✓  旧进程已清理"
    # 稍等片刻让 macOS 回收内存
    sleep 2
fi

echo "========================================"
echo "  VoxSRT 后端服务"
echo "  模型: $(basename "$MODEL_PATH")"
echo "  地址: http://localhost:8000"
echo "  停止: Ctrl+C"
echo "========================================"

exec "$PYTHON" "$SCRIPT_DIR/server.py" --model "$MODEL_PATH"

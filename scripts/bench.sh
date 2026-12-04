#!/usr/bin/env bash
# 出图基准测试：分辨率矩阵 + steps 对比，输出 markdown 表格行
# 前置: ./onekey_start.sh start（服务已就绪）
# 用法: bench.sh [分辨率列表，默认 "512x512 768x768 1024x1024"] [steps 列表，默认 "8 16"]
set -uo pipefail

API="${XO_PORT:-22434}"
SIZES=(${@:-512x512 768x768 1024x1024})
STEPS_DEFAULT=8
PROMPT="a red fox in the snow at dawn, telephoto shot, ultra detailed"

msg()  { echo "ℹ️  [bench] $*" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }
have curl || { echo "缺 curl" >&2; exit 1; }

BASE_VRAM=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits | head -n1)
msg "空闲显存基线: ${BASE_VRAM} MiB（模型已加载）"

# 显存峰值采样器
POLL_PID=""
start_sampler() {
    ( while :; do
        nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits | head -n1 >> /tmp/bench-vram.log
        sleep 0.5
    done ) &
    POLL_PID=$!
}
stop_sampler() {
    [ -n "$POLL_PID" ] && kill "$POLL_PID" 2>/dev/null
    wait "$POLL_PID" 2>/dev/null
    PEAK=$(sort -n /tmp/bench-vram.log | tail -n1)
    rm -f /tmp/bench-vram.log
}

echo
echo "| 分辨率 | steps | 热身耗时(s) | 稳态耗时(s) | 输出大小 | 显存峰值(MiB) |"
echo "|---|---|---|---|---|---|"

for size in "${SIZES[@]}"; do
    for steps in 8; do
        : > /tmp/bench-vram.log
        start_sampler
        t0=$(date +%s.%N)
        curl -s --max-time 600 "http://localhost:${API}/v1/images/generations" \
            -H "Content-Type: application/json" \
            -d "{\"model\": \"mannix/z-image:turbo\", \"prompt\": \"$PROMPT\", \"size\": \"$size\", \"steps\": $steps}" \
            -o /tmp/bench-img.json
        t1=$(date +%s.%N)
        stop_sampler
        warm1=$(echo "$t1 $t0" | awk '{printf "%.1f", $1-$2}')
        bytes=$(python3 -c "
import json, base64
d = json.load(open('/tmp/bench-img.json'))
img = base64.b64decode(d['data'][0]['b64_json'])
open('/tmp/bench-img.png', 'wb').write(img)
print(len(img))" 2>/dev/null || echo 0)

        # 第二次（稳态）
        : > /tmp/bench-vram.log
        start_sampler
        t0=$(date +%s.%N)
        curl -s --max-time 600 "http://localhost:${API}/v1/images/generations" \
            -H "Content-Type: application/json" \
            -d "{\"model\": \"mannix/z-image:turbo\", \"prompt\": \"$PROMPT\", \"size\": \"$size\", \"steps\": $steps}" \
            -o /tmp/bench-img.json
        t1=$(date +%s.%N)
        stop_sampler
        warm2=$(echo "$t1 $t0" | awk '{printf "%.1f", $1-$2}')
        bytes=$(python3 -c "
import json, base64
d = json.load(open('/tmp/bench-img.json'))
img = base64.b64decode(d['data'][0]['b64_json'])
open('/tmp/bench-img.png', 'wb').write(img)
print(len(img))" 2>/dev/null || echo "$bytes")
        kb=$((bytes / 1024))
        echo "| $size | $steps | $warm1 | $warm2 | ${kb} KB | ${PEAK:-?} |"
    done
done

# steps 对比（固定 1024）
for steps in 16 32; do
    : > /tmp/bench-vram.log
    start_sampler
    t0=$(date +%s.%N)
    curl -s --max-time 900 "http://localhost:${API}/v1/images/generations" \
        -H "Content-Type: application/json" \
        -d "{\"model\": \"mannix/z-image:turbo\", \"prompt\": \"$PROMPT\", \"size\": \"1024x1024\", \"steps\": $steps}" \
        -o /tmp/bench-img.json
    t1=$(date +%s.%N)
    stop_sampler
    tt=$(echo "$t1 $t0" | awk '{printf "%.1f", $1-$2}')
    echo "| 1024x1024 | $steps | - | $tt | - | ${PEAK:-?} |"
done

# 容器内存占用快照
if have docker; then
    MEM=$(docker stats --no-stream --format '{{.MemUsage}}' xollama 2>/dev/null | head -n1)
    msg "容器内存占用: ${MEM:-未知}"
fi
msg "完成"

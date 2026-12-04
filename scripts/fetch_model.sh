#!/usr/bin/env bash
# 下载 Z-Image Turbo 模型（ModelScope 双源 + ollama.com 分片 + 小 blob），全部 sha256 校验
# 幂等: 文件已存在且 sha256 匹配 → 跳过
# 用法: fetch_model.sh <model-files目录> <manifest快照> <blobs输出目录> [代理]
set -uo pipefail

MFILES="${1:?用法: fetch_model.sh <model-files目录> <manifest快照> <blobs输出目录> [代理]}"
MANIFEST="${2:?缺 manifest 快照路径}"
BLOBS_OUT="${3:?缺 blobs 输出目录}"
PROXY="${4:-http://127.0.0.1:7897}"

MS_BASE="https://modelscope.cn/models"
OLLAMA_BLOB="https://ollama.com/v2/mannix/z-image/blobs"
VAE_PARTS=8          # ollama.com 按 IP 限速，分片并行提速
MAX_TRY=30

msg()  { echo "ℹ️  [model] $*"; }
ok()   { echo "✅ [model] $*"; }
fail() { echo "❌ [model] $*" >&2; }

have() { command -v "$1" >/dev/null 2>&1; }
have curl || { fail "缺 curl"; exit 1; }
have python3 || { fail "缺 python3"; exit 1; }

[ -f "$MANIFEST" ] || { fail "manifest 快照不存在: $MANIFEST"; exit 1; }
mkdir -p "$MFILES" "$BLOBS_OUT"

# 代理探测
CURL_NET=()
if [ -n "$PROXY" ] && curl -s --max-time 5 -x "$PROXY" -o /dev/null -w '%{http_code}' https://www.gstatic.com/generate_204 2>/dev/null | grep -q 204; then
    CURL_NET=(-x "$PROXY")
    msg "使用代理 $PROXY"
else
    msg "代理不可用或未配置，直连（ModelScope 不受影响；ollama.com 会很慢）"
fi

# ── sha256 工具 ──
sha_of() { python3 -c "
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], 'rb') as f:
    for chunk in iter(lambda: f.read(1 << 24), b''):
        h.update(chunk)
print(h.hexdigest())" "$1"; }

# 从 manifest 提取各 layer digest（按名字约定映射）
mapfile -t EXPECTED < <(python3 -c "
import json, sys
d = json.load(open('$MANIFEST'))
ls = sorted(d['layers'], key=lambda x: -x.get('size', 0))
print(ls[0]['digest'])   # 最大: 主模型 gguf
print(ls[1]['digest'])   # 次之: 文本编码器
print(ls[2]['digest'])   # 第三: VAE
")

EXP_MAIN="${EXPECTED[0]#sha256:}"
EXP_ENC="${EXPECTED[1]#sha256:}"
EXP_VAE="${EXPECTED[2]#sha256:}"

verified_or_download() {  # <文件路径> <期望hex> <描述>
    local path="$1" want="$2" desc="$3" got
    if [ -f "$path" ]; then
        got="$(sha_of "$path")"
        if [ "$got" = "$want" ]; then ok "$desc 已存在且校验通过，跳过"; return 0; fi
        msg "$desc 已存在但 sha256 不匹配，重新下载"
        rm -f "$path"
    fi
    return 9
}

# ── 1) ModelScope 直下（断点续传 + 校验重试） ──
ms_fetch() {  # <repo> <文件名> <期望hex> <描述>
    local repo="$1" fname="$2" want="$3" desc="$4"
    local path="${MFILES}/${fname}" url="${MS_BASE}/${repo}/resolve/master/${fname}" try=0
    verified_or_download "$path" "$want" "$desc"
    [ $? -eq 0 ] && return 0
    msg "下载 $desc (ModelScope: $repo)"
    while [ "$try" -lt "$MAX_TRY" ]; do
        try=$((try + 1))
        curl -sL ${CURL_NET[@]+"${CURL_NET[@]}"} -C - --retry 2 --speed-limit 102400 --speed-time 30 \
            -o "$path" "$url" 2>/dev/null
        got="$(sha_of "$path" 2>/dev/null || echo)"
        if [ "$got" = "$want" ]; then ok "$desc 完成 ($(du -h "$path" | cut -f1))"; return 0; fi
        msg "第 $try 次尝试 sha256 不符，重试..."
    done
    fail "$desc 下载失败"; return 1
}

ms_fetch "leejet/Z-Image-Turbo-GGUF" "z_image_turbo-Q4_0.gguf" "$EXP_MAIN" "主模型 gguf" || exit 1
ms_fetch "unsloth/Qwen3-4B-GGUF" "Qwen3-4B-Q4_0.gguf" "$EXP_ENC" "文本编码器" || exit 1

# ── 2) VAE: ollama.com 8 连接分片（该源单连接限速 ~165KB/s） ──
VAE_PATH="${MFILES}/z_image_turbo_vae.bin"
verified_or_download "$VAE_PATH" "$EXP_VAE" "VAE"
if [ $? -ne 0 ]; then
    msg "下载 VAE (ollama.com, ${VAE_PARTS} 连接分片)"
    VSIZE=$(python3 -c "
import json
d = json.load(open('$MANIFEST'))
for l in d['layers']:
    if l['digest'].endswith('$EXP_VAE'): print(l['size'])")
    VDIR="${MFILES}/vae_parts"
    mkdir -p "$VDIR"
    CHUNK=$(( (VSIZE + VAE_PARTS - 1) / VAE_PARTS ))
    for try in $(seq 1 "$MAX_TRY"); do
        for i in $(seq 0 $((VAE_PARTS - 1))); do
            S=$((i * CHUNK)); E=$(( (i + 1) * CHUNK - 1 )); [ "$E" -ge "$VSIZE" ] && E=$((VSIZE - 1))
            PART="$VDIR/part_$i"
            HAVE_BYTES=0; [ -f "$PART" ] && HAVE_BYTES=$(stat -c%s "$PART")
            WANT_BYTES=$((E - S + 1))
            [ "$HAVE_BYTES" -eq "$WANT_BYTES" ] && continue
            # 分片按需要实际字节数截断范围（-C - 对 range 请求语义不稳，改用精确 range + 完整性判断）
            curl -sL ${CURL_NET[@]+"${CURL_NET[@]}"} --retry 2 --speed-limit 51200 --speed-time 20 \
                -r "$S-$E" -o "$PART" "${OLLAMA_BLOB}/sha256:${EXP_VAE}" 2>/dev/null
        done
        # 全部分片就位则合并
        ALL_OK=1
        for i in $(seq 0 $((VAE_PARTS - 1))); do
            PART="$VDIR/part_$i"; S=$((i * CHUNK)); E=$(( (i + 1) * CHUNK - 1 )); [ "$E" -ge "$VSIZE" ] && E=$((VSIZE - 1))
            WANT_BYTES=$((E - S + 1))
            [ -f "$PART" ] && [ "$(stat -c%s "$PART")" -eq "$WANT_BYTES" ] || { ALL_OK=0; break; }
        done
        if [ "$ALL_OK" -eq 1 ]; then
            cat "$VDIR"/part_* > "$VAE_PATH"
            got="$(sha_of "$VAE_PATH")"
            if [ "$got" = "$EXP_VAE" ]; then
                ok "VAE 完成"; rm -rf "$VDIR"; break
            fi
            msg "合并后 sha256 不符，重新分片"; rm -f "$VDIR"/part_* "$VAE_PATH"
        fi
        msg "第 $try 轮分片未完成，重试..."
    done
    [ -f "$VAE_PATH" ] && [ "$(sha_of "$VAE_PATH")" = "$EXP_VAE" ] || { fail "VAE 下载失败"; exit 1; }
fi

# ── 3) 小 blob（config + 模型定义 JSON），经代理直下 ──
rc=0
python3 -c "
import json
d = json.load(open('$MANIFEST'))
print(d['config']['digest'])
for l in d['layers']:
    if l.get('mediaType') == 'application/vnd.ollama.image.json':
        print(l['digest'])
" | while read -r dg; do
    hex="${dg#sha256:}"
    out="${BLOBS_OUT}/sha256-${hex}"
    want_size=0
    if [ -f "$out" ]; then
        got="$(sha_of "$out")"
        [ "$got" = "$hex" ] && { ok "blob ${hex:0:16} 已存在，跳过"; continue; }
    fi
    msg "下载 blob ${hex:0:16}..."
    curl -sL ${CURL_NET[@]+"${CURL_NET[@]}"} --max-time 60 --retry 3 \
        -o "$out" "${OLLAMA_BLOB}/sha256:${hex}" 2>/dev/null \
    && [ "$(sha_of "$out")" = "$hex" ] \
    && ok "blob ${hex:0:16} 完成" \
    || { fail "blob ${hex:0:16} 下载失败"; exit 1; }
done || rc=1

exit $rc

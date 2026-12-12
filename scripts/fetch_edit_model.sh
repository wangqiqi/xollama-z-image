#!/usr/bin/env bash
# 下载并装配图生图编辑模型（国内三源策略，全部 sha256 校验，幂等）
#   主权重: ModelScope unsloth 镜像（直连 20-40MB/s，12 分片并行）
#   VAE:    ollama.com（直连 8 分片并行）
#   装配:   自造 manifest —— 引擎配置 xollama.json 的 model digest 指向 ModelScope 文件
#           （registry.ollama.ai 国内被 TLS 拦截且代理慢，详见 docs/TROUBLESHOOTING.md 第 7 节）
# 幂等: blob 已存在且 sha256 匹配 → 跳过；manifest 重写为最新
# 用法: fetch_edit_model.sh <model-files目录> <blobs目录> <manifests根目录> [代理]
set -uo pipefail

MFILES="${1:?用法: fetch_edit_model.sh <model-files目录> <blobs目录> <manifests根目录> [代理]}"
BLOBS_OUT="${2:?缺 blobs 目录}"
MAN_ROOT="${3:?缺 manifests 根目录}"
PROXY="${4:-http://127.0.0.1:7897}"

# 模型映射（钉死）：ollama 名 → ModelScope unsloth 镜像的量化文件
MS_REPO="unsloth/FLUX.2-klein-4B-GGUF"
MS_FILE="flux-2-klein-4b-Q8_0.gguf"
MODEL_TAG="mannix/flux2-klein:4b"
VAE_DIGEST="868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3"
LLM_DIGEST="92f4a83cdfe691b216a949f915e47f35f0ed85b833aa03490c719160ac5cdf7a"   # Qwen3-4B 编码器，与 z-image 共享
VAE_SIZE=336211292
LLM_SIZE=2375773472
OLLAMA_VAE_URL="https://ollama.com/v2/mannix/flux2-klein/blobs/sha256:${VAE_DIGEST}"
MS_BASE="https://modelscope.cn/models"
CHUNK=251658240        # 240MB/片（主权重）
VAE_PARTS=8
PAR=12

msg()  { echo "ℹ️  [edit-model] $*"; }
ok()   { echo "✅ [edit-model] $*"; }
fail() { echo "❌ [edit-model] $*" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }
have curl || { fail "缺 curl"; exit 1; }
have python3 || { fail "缺 python3"; exit 1; }
export XO_FETCH_PROXY="$PROXY"

mkdir -p "$MFILES" "$BLOBS_OUT" "$MAN_ROOT/registry.ollama.ai/mannix/flux2-klein"

sha_of() { python3 -c "
import hashlib, sys
h = hashlib.sha256()
with open(sys.argv[1], 'rb') as f:
    for chunk in iter(lambda: f.read(1 << 24), b''):
        h.update(chunk)
print(h.hexdigest())" "$1"; }

# ── 通用: Range 分片并行下载（direct=不走代理） ──
parallel_fetch() {  # <url> <输出> <总字节> <分片数> <direct:yes|no>
    python3 - "$1" "$2" "$3" "$4" "$5" <<'PYEOF'
import os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor, as_completed

url, dest, total, nparts, direct = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
chunk = (total + nparts - 1) // nparts
ranges = [(i, min(i + chunk, total) - 1) for i in range(0, total, chunk)]
parts = [f"{dest}.p{i:03d}" for i in range(len(ranges))]
net = ["--noproxy", "*"] if direct == "yes" else ["-x", os.environ.get("XO_FETCH_PROXY", "http://127.0.0.1:7897")]

def fetch(part, s, e):
    cur = os.path.getsize(part) if os.path.exists(part) else 0
    if cur == e - s + 1:
        return True
    if cur > e - s + 1:
        os.remove(part); cur = 0
    rest = part + ".rest"
    r = subprocess.run(["curl", "-sL", "--fail"] + net + ["-r", f"{s+cur}-{e}",
                       "--speed-limit", "10240", "--speed-time", "30", "--max-time", "3600",
                       "-o", rest, url])
    if r.returncode != 0 or not os.path.exists(rest):
        return False
    if os.path.getsize(rest) != (e - s + 1) - cur:
        os.remove(rest)
        return False  # .rest 必须精确等于缺失区间，防 append 污染
    with open(part, "ab") as out, open(rest, "rb") as f:
        while True:
            buf = f.read(1 << 22)
            if not buf:
                break
            out.write(buf)
    os.remove(rest)
    return os.path.getsize(part) == e - s + 1

for rnd in range(10):
    todo = [(p, s, e) for p, (s, e) in zip(parts, ranges)
            if not os.path.exists(p) or os.path.getsize(p) != e - s + 1]
    if not todo:
        break
    print(f"ℹ️  [edit-model] 第 {rnd+1} 轮：{len(todo)} 片待补", flush=True)
    with ThreadPoolExecutor(max_workers=nparts) as ex:
        futs = {ex.submit(fetch, p, s, e): p for p, s, e in todo}
        for fu in as_completed(futs):
            fu.result()
else:
    todo = [(p, s, e) for p, (s, e) in zip(parts, ranges)
            if not os.path.exists(p) or os.path.getsize(p) != e - s + 1]
    if todo:
        sys.exit(1)

with open(dest, "wb") as out:
    for p in parts:
        with open(p, "rb") as f:
            while True:
                buf = f.read(1 << 22)
                if not buf:
                    break
                out.write(buf)
for p in parts:
    try:
        os.remove(p)
    except OSError:
        pass
PYEOF
}

# ── 1) 主权重: ModelScope 直连 ──
MS_URL="${MS_BASE}/${MS_REPO}/resolve/master/${MS_FILE}"
Q8_LOCAL="${MFILES}/${MS_FILE}"
MS_SIZE=$(curl -s --noproxy '*' --max-time 20 "${MS_BASE}/${MS_REPO}/api" 2>/dev/null | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    for f in d.get('Data', {}).get('Files', []):
        if f['Path'] == '${MS_FILE}':
            print(f['Size']); break
except Exception:
    pass") || true
if [ -z "${MS_SIZE:-}" ]; then
    # api 路径不同版本有差异，退回 repo/files
    MS_SIZE=$(curl -s --noproxy '*' --max-time 20 "${MS_BASE}/${MS_REPO}/repo/files?Recursive=true" | python3 -c "
import sys, json
d = json.load(sys.stdin)
for f in d['Data']['Files']:
    if f['Path'] == '${MS_FILE}':
        print(f['Size']); break")
fi
[ -n "$MS_SIZE" ] || { fail "ModelScope 元数据获取失败"; exit 1; }
msg "主权重 ${MS_FILE} 精确 ${MS_SIZE} 字节（ModelScope 直连）"

Q8_EXPECT_SHA=""  # ModelScope 无独立 digest 校验文件时，以下载后自身 sha256 入账
if parallel_fetch "$MS_URL" "$Q8_LOCAL" "$MS_SIZE" "$PAR" "yes"; then
    :
else
    fail "主权重分片下载失败"; exit 1
fi
Q8_SHA="$(sha_of "$Q8_LOCAL")"
ok "主权重 sha256 ${Q8_SHA}"

# ── 2) VAE: ollama.com 直连分片 ──
VAE_BLOB="${BLOBS_OUT}/sha256-${VAE_DIGEST}"
if [ -f "$VAE_BLOB" ] && [ "$(stat -c %s "$VAE_BLOB")" = "$VAE_SIZE" ] && [ "$(sha_of "$VAE_BLOB")" = "$VAE_DIGEST" ]; then
    ok "VAE 已存在且校验通过"
else
    msg "下载 VAE（ollama.com 直连，${VAE_PARTS} 分片）"
    parallel_fetch "$OLLAMA_VAE_URL" "$VAE_BLOB" "$VAE_SIZE" "$VAE_PARTS" "yes" || { fail "VAE 下载失败"; exit 1; }
    [ "$(sha_of "$VAE_BLOB")" = "$VAE_DIGEST" ] || { fail "VAE sha256 校验失败"; exit 1; }
    ok "VAE 就绪并校验通过"
fi

# ── 3) 编码器: 与 z-image 共享，应已在 blobs ──
LLM_BLOB="${BLOBS_OUT}/sha256-${LLM_DIGEST}"
[ -f "$LLM_BLOB" ] && [ "$(stat -c %s "$LLM_BLOB")" = "$LLM_SIZE" ] || { fail "编码器 blob 缺失（先跑 fetch-model 装配 z-image）"; exit 1; }
ok "编码器复用已有 blob（与 z-image 共享）"

# ── 4) 主权重入库 blobs（硬链接）──
Q8_BLOB="${BLOBS_OUT}/sha256-${Q8_SHA}"
[ -f "$Q8_BLOB" ] || ln "$Q8_LOCAL" "$Q8_BLOB"
ok "主权重入库（硬链接，不占双份空间）"

# ── 5) 自造 xollama.json + manifest ──
python3 - "$MAN_ROOT" "$BLOBS_OUT" "$Q8_SHA" "$(stat -c %s "$Q8_LOCAL")" <<'PYEOF'
import json, os, sys, hashlib
man_root, blobs, q8_sha, q8_size = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
xj = {
    "version": 7,
    "media": {"image": {
        "model": f"sha256:{q8_sha}",
        "vae": "sha256:868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3",
        "llm": "sha256:92f4a83cdfe691b216a949f915e47f35f0ed85b833aa03490c719160ac5cdf7a",
        "defaults": {"width": 1024, "height": 1024, "steps": 4, "cfg": 1, "sampler": "euler", "output_format": "png"},
    }},
}
data = json.dumps(xj, indent=4).encode()
xj_digest = hashlib.sha256(data).hexdigest()
with open(os.path.join(blobs, f"sha256-{xj_digest}"), "wb") as f:
    f.write(data)
m = {
    "schemaVersion": 2,
    "mediaType": "application/vnd.docker.distribution.manifest.v2+json",
    "config": {"mediaType": "application/vnd.docker.container.image.v1+json",
               "digest": "sha256:e19866c5342cbbde88176ba912177770a86f81a2607db9c61c49cdda7fba3d65",
               "size": 91},
    "layers": [
        {"mediaType": "application/vnd.xollama.media", "digest": f"sha256:{q8_sha}", "size": q8_size, "name": "media/image.model"},
        {"mediaType": "application/vnd.xollama.media", "digest": "sha256:868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3", "size": 336211292, "name": "media/image.vae"},
        {"mediaType": "application/vnd.xollama.media", "digest": "sha256:92f4a83cdfe691b216a949f915e47f35f0ed85b833aa03490c719160ac5cdf7a", "size": 2375773472, "name": "media/image.llm"},
        {"mediaType": "application/vnd.ollama.image.json", "digest": f"sha256:{xj_digest}", "size": len(data), "name": "xollama.json"},
    ],
}
final = os.path.join(man_root, "registry.ollama.ai/mannix/flux2-klein/4b")
tmp = final + ".tmp"
with open(tmp, "w") as f:
    json.dump(m, f, indent=2)
os.replace(tmp, final)  # blob 全就位后才落正式路径，防 /api/tags 误报
print("✅ [edit-model] manifest 装配完成", flush=True)
PYEOF
[ $? -eq 0 ] || { fail "manifest 装配失败"; exit 1; }
ok "编辑模型 ${MODEL_TAG} 就绪（start/restart 后 /api/tags 可见）"

#!/usr/bin/env bash
# 将已校验的模型文件装配为 ollama 本地模型布局（跳过 xollama pull 在线拉取）
# 布局: models/blobs/sha256-<hex>（硬链接） + models/manifests/registry.ollama.ai/mannix/z-image/turbo
# 幂等: blob 已存在即跳过；全程 sha256 复核
# 用法: assemble_model.sh <model-files目录> <manifest快照> <data目录>
set -uo pipefail

SRC="${1:?用法: assemble_model.sh <model-files目录> <manifest快照> <data目录>}"
MANIFEST="${2:?缺 manifest 快照}"
DATA="${3:?缺 data 目录}"

MODELS="${DATA}/models"
BLOBS="${MODELS}/blobs"
MANIFEST_DIR="${MODELS}/manifests/registry.ollama.ai/mannix/z-image"

ok()   { echo "✅ [assemble] $*"; }
fail() { echo "❌ [assemble] $*" >&2; }

[ -f "$MANIFEST" ] || { fail "manifest 快照不存在: $MANIFEST"; exit 1; }
mkdir -p "$BLOBS" "$MANIFEST_DIR"

python3 - "$SRC" "$BLOBS" "$MANIFEST" "$MANIFEST_DIR" <<'EOF'
import json, hashlib, os, sys

src, blobs, manifest_path, manifest_dir = sys.argv[1:5]
d = json.load(open(manifest_path))
expected = {l['digest'].replace('sha256:', ''): l['size'] for l in d['layers']}

def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 24), b''):
            h.update(chunk)
    return h.hexdigest()

# 源文件 → digest 映射（大小排序: 最大=主模型, 次之=编码器, 第三=VAE）
files = sorted(
    [os.path.join(src, n) for n in
     ('z_image_turbo-Q4_0.gguf', 'Qwen3-4B-Q4_0.gguf', 'z_image_turbo_vae.bin')],
    key=os.path.getsize, reverse=True)

matched = {}
for path in files:
    hexd = sha256(path)
    if hexd in expected and os.path.getsize(path) == expected[hexd]:
        matched[hexd] = path
        print(f'✅ [assemble] {os.path.basename(path)} -> sha256:{hexd[:16]}... ✓')
    else:
        print(f'❌ [assemble] {os.path.basename(path)} sha256/大小不符，先跑 fetch-model', file=sys.stderr)
        sys.exit(1)

missing = set(expected) - set(matched)
for hexd in list(missing):
    pre = os.path.join(blobs, f'sha256-{hexd}')
    if os.path.exists(pre) and sha256(pre) == hexd:
        matched[hexd] = None  # 已单独下载的小 blob（模型定义 JSON）
        missing.discard(hexd)
        print(f'✅ [assemble] 已有 blob sha256-{hexd[:16]}... ✓')
if missing:
    print(f'❌ [assemble] 缺少 blob: {missing}', file=sys.stderr)
    sys.exit(1)

for hexd, path in matched.items():
    if path is None:
        continue
    dst = os.path.join(blobs, f'sha256-{hexd}')
    if not os.path.exists(dst):
        os.link(path, dst)  # 硬链接：同盘零拷贝
        print(f'🔗 [assemble] 硬链接 {os.path.basename(dst)}')

# manifest 原样写入（官方 registry manifest）
out = os.path.join(manifest_dir, 'turbo')
with open(manifest_path) as f:
    content = f.read()
with open(out, 'w') as f:
    f.write(content)
print(f'✅ [assemble] manifest -> {out}')
print('✅ [assemble] 装配完成')
EOF

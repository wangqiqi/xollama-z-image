#!/usr/bin/env bash
# 下载 xollama 运行时两个包（GitHub Release，代理 + 断点续传抗停滞循环）
# 幂等: 已存在且 zstd 校验通过 → 跳过
# 用法: fetch_runtime.sh <dist目录> <版本号，如 v0.40.19-xollama.1> [代理，空串=直连]
set -uo pipefail

DIST="${1:?用法: fetch_runtime.sh <dist目录> <版本> [代理]}"
VERSION="${2:?缺版本号}"
PROXY="${3:-http://127.0.0.1:7897}"

BASE_URL="https://github.com/mann1x/xollama/releases/download/${VERSION}"
MAX_TRY=40

msg()  { echo "ℹ️  [runtime] $*"; }
ok()   { echo "✅ [runtime] $*"; }
fail() { echo "❌ [runtime] $*" >&2; }

have() { command -v "$1" >/dev/null 2>&1; }
have curl || { fail "缺 curl"; exit 1; }
have zstd || { fail "缺 zstd（解压与完整性校验必需，apt install zstd）"; exit 1; }

mkdir -p "$DIST"

# 代理探测: 配置了代理且可用 → 用；否则直连
CURL_NET=()
if [ -n "$PROXY" ]; then
    if curl -s --max-time 5 -x "$PROXY" -o /dev/null -w '%{http_code}' https://www.gstatic.com/generate_204 2>/dev/null | grep -q 204; then
        CURL_NET=(-x "$PROXY")
        msg "使用代理 $PROXY"
    else
        msg "代理 $PROXY 不可用，回退直连"
    fi
else
    msg "未配置代理，直连"
fi

fetch_one() {
    local fname="$1" url="${BASE_URL}/$1" fpath="${DIST}/$1" try=0
    # 完整性判定: 能通过 zstd -t 即视为已完成（版本不同大小不一，不硬编码字节数）
    if [ -f "$fpath" ] && unzstd -t "$fpath" >/dev/null 2>&1; then
        ok "$fname 已存在且校验通过，跳过"
        return 0
    fi
    msg "下载 $fname ..."
    while [ "$try" -lt "$MAX_TRY" ]; do
        try=$((try + 1))
        # 防停滞守卫: 低于 100KB/s 持续 30s 即断开，-C - 断点续传
        timeout 900 curl -sL ${CURL_NET[@]+"${CURL_NET[@]}"} -C - \
            --speed-limit 102400 --speed-time 30 --retry 0 \
            -o "$fpath" "$url" 2>/dev/null
        if unzstd -t "$fpath" >/dev/null 2>&1; then
            ok "$fname 完成（续传 $((try - 1)) 次, $(du -h "$fpath" | cut -f1)）"
            return 0
        fi
        msg "第 $try 次尝试未完成，2s 后续传..."
        sleep 2
    done
    fail "$fname 在 $MAX_TRY 次续传后仍未完成"
    return 1
}

rc=0
fetch_one "xollama-linux-amd64.tar.zst" || rc=1
fetch_one "xollama-linux-amd64-opencoti.tar.zst" || rc=1
exit $rc

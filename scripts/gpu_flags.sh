#!/usr/bin/env bash
# 探测可用的 GPU 透传参数，输出 docker run 附加参数（单行，供 eval/拼接）
# 用法: gpu_flags.sh <镜像名> [auto|cdi|gpus|manual|none]
# 顺序: none → 显式指定 → CDI → --gpus → 手动直挂 → CPU 兜底
set -uo pipefail

IMAGE="${1:?用法: gpu_flags.sh <镜像名> [模式]}"
MODE="${2:-auto}"

msg()  { echo "ℹ️  [gpu] $*" >&2; }
ok()   { echo "✅ [gpu] $*" >&2; }
warn() { echo "⚠️  [gpu] $*" >&2; }

have() { command -v "$1" >/dev/null 2>&1; }

# 各方案的 flags（manual 方案在函数内动态构建）
try_cdi() {
    docker run --rm --device nvidia.com/gpu=all "$IMAGE" nvidia-smi >/dev/null 2>&1 || return 1
    printf -- '--device nvidia.com/gpu=all'
}

try_gpus() {
    docker run --rm --gpus all "$IMAGE" nvidia-smi >/dev/null 2>&1 || return 1
    printf -- '--gpus all'
}

try_manual() {
    local dev_libcuda dev_libnvml
    [ -e /dev/nvidia0 ] && [ -e /dev/nvidiactl ] && [ -e /dev/nvidia-uvm ] || { warn "手动直挂: 缺少 /dev/nvidia* 设备节点"; return 1; }
    dev_libcuda="$(readlink -f /usr/lib/x86_64-linux-gnu/libcuda.so.1 2>/dev/null)" || return 1
    dev_libnvml="$(readlink -f /usr/lib/x86_64-linux-gnu/libnvidia-ml.so.1 2>/dev/null)" || return 1
    [ -f "$dev_libcuda" ] && [ -f "$dev_libnvml" ] || { warn "手动直挂: 找不到宿主驱动库"; return 1; }
    local flags=""
    flags+="--device /dev/nvidia0 --device /dev/nvidiactl --device /dev/nvidia-uvm "
    flags+="-v ${dev_libcuda}:/gpulibs/libcuda.so.1:ro "
    flags+="-v ${dev_libnvml}:/gpulibs/libnvidia-ml.so.1:ro "
    [ -x /usr/bin/nvidia-smi ] && flags+="-v /usr/bin/nvidia-smi:/usr/bin/nvidia-smi:ro "
    flags+="-e LD_LIBRARY_PATH=/gpulibs"
    printf '%s' "$flags"
}

# 内核驱动 vs 用户态库版本一致性（部分升级会导致容器内 NVML mismatch）
driver_consistent() {
    local kern lib
    kern="$(grep -oE 'NVIDIA UNIX x86_64 Kernel Module +[0-9.]+' /proc/driver/nvidia/version 2>/dev/null | grep -oE '[0-9]+\.[0-9.]+' | head -n1)"
    lib="$(basename "$(readlink -f /usr/lib/x86_64-linux-gnu/libcuda.so.1 2>/dev/null)" 2>/dev/null | grep -oE '[0-9]+\.[0-9.]+' | head -n1)"
    if [ -n "$kern" ] && [ -n "$lib" ] && [ "$kern" != "$lib" ]; then
        warn "驱动部分升级: 内核模块 $kern vs 用户态库 $lib —— 请重启机器后再启动 GPU 容器"
        return 1
    fi
    return 0
}

FLAGS=""
case "$MODE" in
    none)
        warn "GPU_MODE=none，按 CPU 模式启动（生图极慢，仅排障用）"
        ;;
    cdi)    FLAGS="$(try_cdi)" || true ;;
    gpus)   FLAGS="$(try_gpus)" || true ;;
    manual) FLAGS="$(try_manual)" || true ;;
    auto)
        if driver_consistent; then
            FLAGS="$(try_cdi)" || FLAGS="$(try_gpus)" || FLAGS="$(try_manual)" || FLAGS=""
        else
            FLAGS=""
        fi
        ;;
    *) warn "未知模式: $MODE"; exit 2 ;;
esac

if [ -n "$FLAGS" ]; then
    ok "GPU 透传方案: $FLAGS"
else
    warn "未启用 GPU（模式=$MODE），容器将以 CPU 运行"
fi

printf '%s' "$FLAGS"

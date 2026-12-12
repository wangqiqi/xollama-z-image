#!/usr/bin/env bash
# xollama-z-image 一键运维入口：环境体检 / 全量部署 / 服务启停 / 出图自检 / 画图前端
# 用法: ./onekey_start.sh [doctor|deploy|fetch-runtime|fetch-model|fetch-edit-model|assemble|build-image|
#                           start|stop|restart|status|logs|test-gen|url|
#                           web|web-stop|help]
#       无参数进入交互菜单
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

# ── 配置：.env（gitignored，机器本地）→ 环境变量覆盖；tracked 文件零字面路径 ──
_env_keys="XO_PROXY XO_XOLLAMA_VERSION XO_BASE_IMAGE XO_IMAGE XO_CONTAINER XO_PORT XO_WEB_PORT XO_GPU_MODE XO_MODEL XO_EDIT_MODEL XO_SIZE XO_DATA_DIR XO_DIST_DIR XO_MODEL_DIR XO_DL_MIN_GB"
_env_saved=""
for _k in ${_env_keys}; do
    if [ -n "${!_k+x}" ]; then
        _env_saved="${_env_saved:+${_env_saved}|}${_k}=${!_k}"
    fi
done
if [ -f "${ROOT}/.env" ]; then
    # 严格 KEY=VALUE 解析（不做代码执行）；# 注释；成对引号剥除
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line="${_line%$'\r'}"
        case "$_line" in ''|\#*) continue ;; esac
        case "$_line" in *\=*) ;; *) continue ;; esac
        _k="${_line%%=*}"
        _v="${_line#*=}"
        _k="${_k#"${_k%%[![:space:]]*}"}"; _k="${_k%"${_k##*[![:space:]]}"}"
        case "$_v" in
            \"*\") _v="${_v#\"}"; _v="${_v%\"}" ;;
            \'*\') _v="${_v#\'}"; _v="${_v%\'}" ;;
        esac
        [ -n "$_k" ] && printf -v "$_k" '%s' "$_v"
    done < "${ROOT}/.env"
fi
if [ -n "${_env_saved}" ]; then
    while IFS= read -r _item; do
        [ -n "$_item" ] || continue
        _k="${_item%%=*}"
        _v="${_item#*=}"
        printf -v "$_k" '%s' "$_v"
    done < <(printf '%s\n' "$_env_saved" | tr '|' '\n')
fi
unset _env_keys _env_saved _k _v _line _item

# ── 默认值（.env 可覆盖）──
XO_PROXY="${XO_PROXY:-http://127.0.0.1:7897}"
XO_XOLLAMA_VERSION="${XO_XOLLAMA_VERSION:-v0.40.19-xollama.1}"
XO_BASE_IMAGE="${XO_BASE_IMAGE:-docker.1ms.run/pgvector/pgvector:pg16}"
XO_IMAGE="${XO_IMAGE:-xollama:local}"
XO_CONTAINER="${XO_CONTAINER:-xollama}"
XO_PORT="${XO_PORT:-22434}"
XO_WEB_PORT="${XO_WEB_PORT:-22435}"
XO_GPU_MODE="${XO_GPU_MODE:-auto}"
XO_MODEL="${XO_MODEL:-mannix/z-image:turbo}"
XO_EDIT_MODEL="${XO_EDIT_MODEL:-mannix/flux2-klein:4b}"
XO_SIZE="${XO_SIZE:-1024x1024}"
XO_DATA_DIR="${XO_DATA_DIR:-${ROOT}/ollama-data}"
XO_DIST_DIR="${XO_DIST_DIR:-${ROOT}/dist}"
XO_MODEL_DIR="${XO_MODEL_DIR:-${ROOT}/model-files}"
XO_DL_MIN_GB="${XO_DL_MIN_GB:-27}"
XO_MANIFEST="${ROOT}/manifests/z-image-turbo.manifest.json"

API="http://localhost:${XO_PORT}"

# ── 通用工具 ────────────────────────────────────────────────────────
msg()  { echo "ℹ️  $*"; }
ok()   { echo "✅ $*"; }
warn() { echo "⚠️  $*" >&2; }
fail() { echo "❌ $*" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }

container_up() {
    docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$XO_CONTAINER"
}

api_alive() {
    curl -s --max-time 3 "${API}/api/version" >/dev/null 2>&1
}

web_page_up() {
    curl -s --max-time 2 "http://localhost:${XO_WEB_PORT}" 2>/dev/null | grep -q "xollama"
}

disk_free_gb() {
    df -BG --output=avail "$ROOT" 2>/dev/null | tail -n1 | tr -dc '0-9'
}

# ── doctor: 环境体检 ────────────────────────────────────────────────
cmd_doctor() {
    local problems=0
    msg "环境体检开始..."

    # 基础工具
    local tool
    for tool in curl zstd python3 git; do
        if have "$tool"; then ok "工具 $tool"; else warn "缺工具 $tool"; problems=$((problems + 1)); fi
    done

    # Docker
    if docker ps >/dev/null 2>&1; then
        ok "Docker 可用（$(docker --version | cut -c1-30)）"
    else
        warn "Docker 不可用（未安装或当前用户不在 docker 组）"; problems=$((problems + 1))
    fi

    # GPU 与驱动一致性（部分升级会导致容器内 NVML mismatch）
    if have nvidia-smi && nvidia-smi >/dev/null 2>&1; then
        ok "GPU: $(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader | head -n1)"
        local kern lib
        kern="$(grep -oE 'NVIDIA UNIX x86_64 Kernel Module +[0-9.]+' /proc/driver/nvidia/version 2>/dev/null | grep -oE '[0-9]+\.[0-9.]+' | head -n1)"
        lib="$(basename "$(readlink -f /usr/lib/x86_64-linux-gnu/libcuda.so.1 2>/dev/null)" 2>/dev/null | grep -oE '[0-9]+\.[0-9.]+' | head -n1)"
        if [ -n "$kern" ] && [ -n "$lib" ]; then
            if [ "$kern" = "$lib" ]; then
                ok "驱动一致性: 内核 $kern = 用户态 $lib"
            else
                warn "驱动部分升级: 内核 $kern ≠ 用户态 $lib —— 请重启机器！"; problems=$((problems + 1))
            fi
        fi
    else
        warn "nvidia-smi 不可用（无 NVIDIA GPU 或驱动异常）"
    fi

    # 代理
    if [ -n "$XO_PROXY" ]; then
        if curl -s --max-time 5 -x "$XO_PROXY" -o /dev/null -w '%{http_code}' https://www.gstatic.com/generate_204 2>/dev/null | grep -q 204; then
            ok "代理可用: $XO_PROXY"
        else
            warn "代理 $XO_PROXY 不可用（下载将回退直连，速度可能很慢）"
        fi
    else
        msg "未配置代理（直连模式）"
    fi

    # 磁盘
    local free
    free="$(disk_free_gb)"
    if [ "${free:-0}" -ge "$XO_DL_MIN_GB" ]; then
        ok "磁盘可用 ${free}GB（≥ ${XO_DL_MIN_GB}GB）"
    else
        warn "磁盘可用仅 ${free}GB，全量部署建议 ≥ ${XO_DL_MIN_GB}GB"; problems=$((problems + 1))
    fi

    # 端口
    if api_alive || docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$XO_CONTAINER"; then
        ok "端口 ${XO_PORT} 由本服务占用"
    elif curl -s --max-time 2 "http://localhost:${XO_PORT}" >/dev/null 2>&1; then
        warn "端口 ${XO_PORT} 被其他进程占用"; problems=$((problems + 1))
    else
        ok "端口 ${XO_PORT} 空闲"
    fi

    # 部署进度
    local n_rt=0 n_blobs=0
    for f in "$XO_DIST_DIR"/xollama-linux-amd64.tar.zst "$XO_DIST_DIR"/xollama-linux-amd64-opencoti.tar.zst; do
        [ -f "$f" ] && n_rt=$((n_rt + 1))
    done
    msg "部署进度: 运行时包 ${n_rt}/2 | 模型文件 $(find "$XO_MODEL_DIR" -maxdepth 1 -name '*.gguf' -o -maxdepth 1 -name '*.bin' 2>/dev/null | wc -l)/3 | blob $(ls "$XO_DATA_DIR/models/blobs" 2>/dev/null | wc -l)/5 | 镜像 $(docker image inspect "$XO_IMAGE" >/dev/null 2>&1 && echo 有 || echo 无) | 容器 $(container_up && echo 运行中 || (docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$XO_CONTAINER" && echo 已停止 || echo 未创建))"

    if [ "$problems" -eq 0 ]; then
        ok "体检通过，可以 ./onekey_start.sh deploy"
    else
        warn "发现 ${problems} 个问题，见上方 ⚠️  条目"
        return 1
    fi
}

# ── deploy: 全量部署（幂等五部曲）──
cmd_deploy() {
    local free
    free="$(disk_free_gb)"
    [ "${free:-0}" -ge "$XO_DL_MIN_GB" ] || { fail "磁盘仅剩 ${free}GB，需 ≥ ${XO_DL_MIN_GB}GB"; return 1; }

    msg "── 第 1/5 步: 下载运行时 ──"
    bash "$ROOT/scripts/fetch_runtime.sh" "$XO_DIST_DIR" "$XO_XOLLAMA_VERSION" "$XO_PROXY"

    msg "── 第 2/5 步: 下载模型 ──"
    mkdir -p "${XO_DATA_DIR}/models/blobs"
    bash "$ROOT/scripts/fetch_model.sh" "$XO_MODEL_DIR" "$XO_MANIFEST" "${XO_DATA_DIR}/models/blobs" "$XO_PROXY"

    msg "── 第 3/5 步: 装配模型 ──"
    bash "$ROOT/scripts/assemble_model.sh" "$XO_MODEL_DIR" "$XO_MANIFEST" "$XO_DATA_DIR"

    msg "── 第 4/5 步: 构建镜像 ──"
    cmd_build_image

    if [ -n "$XO_EDIT_MODEL" ]; then
        msg "── 第 5/5 步: 下载图生图编辑模型（~6.5GB，可 .env 设 XO_EDIT_MODEL= 跳过）──"
        bash "$ROOT/scripts/fetch_edit_model.sh" \
            "$XO_MODEL_DIR" "${XO_DATA_DIR}/models/blobs" "${XO_DATA_DIR}/models/manifests" \
            "$XO_PROXY"
    else
        msg "── 第 5/5 步: 跳过编辑模型（XO_EDIT_MODEL 为空）──"
    fi

    ok "全量部署完成，执行 ./onekey_start.sh start 启动"
}

cmd_build_image() {
    have docker || { fail "Docker 不可用"; return 1; }
    [ -f "$ROOT/build/Dockerfile" ] || { fail "缺 build/Dockerfile"; return 1; }
    msg "解压运行时包（如未解压）..."
    if [ ! -d "$ROOT/build/base/bin" ]; then
        [ -f "$XO_DIST_DIR/xollama-linux-amd64.tar.zst" ] || { fail "缺运行时包，先跑 fetch-runtime"; return 1; }
        mkdir -p "$ROOT/build/base"
        unzstd -c "$XO_DIST_DIR/xollama-linux-amd64.tar.zst" | tar -x -C "$ROOT/build/base/"
    fi
    if [ ! -d "$ROOT/build/opencoti/lib" ]; then
        [ -f "$XO_DIST_DIR/xollama-linux-amd64-opencoti.tar.zst" ] || { fail "缺引擎包，先跑 fetch-runtime"; return 1; }
        mkdir -p "$ROOT/build/opencoti"
        unzstd -c "$XO_DIST_DIR/xollama-linux-amd64-opencoti.tar.zst" | tar -x -C "$ROOT/build/opencoti/"
    fi
    msg "docker build（基底 $XO_BASE_IMAGE）..."
    ( cd "$ROOT/build" && docker build -t "$XO_IMAGE" --build-arg BASE_IMAGE="$XO_BASE_IMAGE" . )
    ok "镜像 $XO_IMAGE 就绪"
}

# ── start / stop / restart ─────────────────────────────────────────
cmd_start() {
    have docker || { fail "Docker 不可用"; return 1; }
    docker image inspect "$XO_IMAGE" >/dev/null 2>&1 || { fail "镜像 $XO_IMAGE 不存在，先跑 ./onekey_start.sh deploy"; return 1; }

    if container_up; then
        ok "容器 $XO_CONTAINER 已在运行，跳过（幂等）"
    else
        docker rm -f "$XO_CONTAINER" >/dev/null 2>&1 || true
        local gpu_flags
        gpu_flags="$(bash "$ROOT/scripts/gpu_flags.sh" "$XO_IMAGE" "$XO_GPU_MODE")"
        msg "启动容器 $XO_CONTAINER（端口 ${XO_PORT}）..."
        # shellcheck disable=SC2086
        docker run -d --name "$XO_CONTAINER" \
            $gpu_flags \
            --restart unless-stopped \
            -v "${XO_DATA_DIR}:/root/.ollama" \
            -p "${XO_PORT}:22434" \
            "$XO_IMAGE" >/dev/null
    fi

    msg "等待 API 就绪..."
    local i
    for i in $(seq 1 30); do
        if api_alive; then
            ok "服务就绪: $API （版本 $(curl -s "${API}/api/version" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("version","?"))' 2>/dev/null || echo '?')）"
            ok "出图自检: ./onekey_start.sh test-gen"
            return 0
        fi
        sleep 2
    done
    fail "API 60 秒内未就绪，看日志: ./onekey_start.sh logs"
    return 1
}

cmd_stop() {
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$XO_CONTAINER"; then
        docker rm -f "$XO_CONTAINER" >/dev/null
        ok "已停止并移除容器 $XO_CONTAINER（模型数据保留在 $XO_DATA_DIR）"
    else
        ok "容器不存在，无需停止（幂等）"
    fi
}

cmd_restart() {
    cmd_stop
    cmd_start
}

# ── status / logs / url ────────────────────────────────────────────
cmd_status() {
    echo "═══ xollama-z-image 状态 ═══"
    if container_up; then
        ok "容器 $XO_CONTAINER: 运行中（$(docker inspect -f '{{.State.Status}}' "$XO_CONTAINER" 2>/dev/null)，启动于 $(docker inspect -f '{{.State.StartedAt}}' "$XO_CONTAINER" 2>/dev/null | cut -c1-19)）"
    elif docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$XO_CONTAINER"; then
        warn "容器 $XO_CONTAINER: 已停止"
    else
        warn "容器未创建"
    fi
    if api_alive; then
        ok "API: $API （$(curl -s "${API}/api/version")）"
        curl -s --max-time 5 "${API}/api/tags" | python3 -c "
import sys, json
try:
    ms = json.load(sys.stdin).get('models', [])
    for m in ms:
        caps = ','.join(m.get('capabilities') or [])
        print(f\"  模型: {m['name']} ({m['size']/1073741824:.1f}GB) [{caps}]\")
except Exception:
    pass" 2>/dev/null
    else
        warn "API 无响应"
    fi
    if have nvidia-smi; then
        nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader 2>/dev/null | head -n1 | xargs -I{} echo "  显存: {}"
    fi
    if web_page_up; then
        ok "画图前端: http://localhost:${XO_WEB_PORT}"
    else
        msg "画图前端: 未运行（./onekey_start.sh web 启动）"
    fi
    echo "  数据目录: $XO_DATA_DIR（$(du -sh "$XO_DATA_DIR" 2>/dev/null | cut -f1)）"
}

cmd_logs() {
    docker logs -f --tail 100 "$XO_CONTAINER" 2>&1 || { fail "容器不存在"; return 1; }
}

cmd_url() {
    local ip
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    echo "本机直连:   ${API}"
    echo "其他容器:   http://172.17.0.1:${XO_PORT}（默认 bridge 网关）"
    [ -n "$ip" ] && echo "局域网:     http://${ip}:${XO_PORT}"
    echo "画图前端:   http://localhost:${XO_WEB_PORT}（./onekey_start.sh web 启动）"
    echo "OpenAI SDK: OpenAI(base_url=\"${API}/v1\", api_key=\"xollama\")"
}

# ── test-gen: 出图自检 ─────────────────────────────────────────────
cmd_test_gen() {
    local prompt="${1:-a red fox in the snow at dawn, telephoto shot, ultra detailed}"
    api_alive || { fail "服务未就绪，先 start"; return 1; }
    mkdir -p "$ROOT/output"
    local out="$ROOT/output/gen-$(date +%Y%m%d-%H%M%S).png" t0 t1
    msg "生成中: \"$prompt\"（首次调用需加载模型 ~40s）"
    t0=$(date +%s)
    curl -s --max-time 600 "$API/v1/images/generations" \
        -H "Content-Type: application/json" \
        -d "{\"model\": \"$XO_MODEL\", \"prompt\": \"$prompt\", \"size\": \"$XO_SIZE\"}" \
        -o /tmp/xollama-gen.json
    t1=$(date +%s)
    python3 - "$out" <<'EOF'
import json, base64, sys
d = json.load(open('/tmp/xollama-gen.json'))
img = base64.b64decode(d['data'][0]['b64_json'])
open(sys.argv[1], 'wb').write(img)
print(f'✅ {sys.argv[1]} ({len(img)/1024:.0f} KB)')
EOF
    ok "耗时 $((t1 - t0)) 秒"
}

# ── web / web-stop: 画图前端 ───────────────────────────────────────
cmd_web() {
    [ -f "$ROOT/web/index.html" ] || { fail "缺 web/index.html"; return 1; }
    have python3 || { fail "缺 python3"; return 1; }
    if web_page_up; then
        ok "画图前端已在运行，跳过（幂等）: http://localhost:${XO_WEB_PORT}"
        return 0
    fi
    if curl -s --max-time 2 "http://localhost:${XO_WEB_PORT}" >/dev/null 2>&1; then
        fail "端口 ${XO_WEB_PORT} 被其他进程占用，改 .env 里 XO_WEB_PORT 后重试"; return 1
    fi
    mkdir -p "$ROOT/output"
    msg "启动画图前端（端口 ${XO_WEB_PORT}）..."
    nohup python3 -m http.server "$XO_WEB_PORT" --bind 0.0.0.0 --directory "$ROOT/web" \
        >"$ROOT/output/web-server.log" 2>&1 &
    echo $! > "$ROOT/output/web-server.pid"
    local i
    for i in $(seq 1 10); do
        web_page_up && break
        sleep 1
    done
    if ! web_page_up; then
        fail "前端 10 秒内未就绪，看日志: output/web-server.log"; return 1
    fi
    local ip
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    ok "画图前端就绪:"
    echo "  本机:   http://localhost:${XO_WEB_PORT}"
    [ -n "$ip" ] && echo "  局域网: http://${ip}:${XO_WEB_PORT}"
    echo "  停止:   ./onekey_start.sh web-stop"
}

cmd_web_stop() {
    local stopped=0 pidfile="$ROOT/output/web-server.pid"
    if [ -f "$pidfile" ]; then
        local pid
        pid="$(cat "$pidfile" 2>/dev/null || true)"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid"
            stopped=1
            ok "已停止画图前端（pid ${pid}）"
        fi
        rm -f "$pidfile"
    elif web_page_up && have fuser; then
        # 兜底：手动 python3 起的前端没有 pidfile，确认页面内容后按端口清理
        fuser -k "${XO_WEB_PORT}/tcp" >/dev/null 2>&1
        stopped=1
        ok "已停止端口 ${XO_WEB_PORT} 上的画图前端"
    fi
    [ "$stopped" -eq 1 ] || ok "画图前端未在运行，无需停止（幂等）"
}

# ── 帮助与菜单 ─────────────────────────────────────────────────────
usage() {
cat <<EOF
xollama-z-image 一键运维

部署:
  doctor            环境体检（Docker/GPU/驱动一致性/代理/磁盘/端口）
  deploy            全量部署（下载运行时→模型→装配→构建镜像，幂等跳过已完成）
  fetch-runtime     仅下载运行时包（GitHub Release，代理+断点续传）
  fetch-model       仅下载模型（ModelScope/ollama.com，sha256 校验）
  fetch-edit-model  仅下载图生图编辑模型（registry.ollama.ai 分片并行，~6.5GB）
  assemble          仅装配模型（硬链接 blob + manifest）
  build-image       仅构建本地镜像

服务:
  start             启动容器（GPU 透传自动探测）
  stop              停止并移除容器（模型数据保留）
  restart           重启（幂等）
  status            状态一览（容器/API/模型/显存）
  logs              跟踪日志
  url               打印给上层业务的接入地址

验证:
  test-gen [prompt] 出图自检（保存到 output/）

前端:
  web               启动画图前端（后台，幂等；XO_WEB_PORT 默认 22435）
  web-stop          停止画图前端

其他:
  help              本帮助

环境变量（可入 .env，复制 .env.example 后按机器修改）:
  XO_PROXY=http://127.0.0.1:7897      下载代理（空串=直连）
  XO_XOLLAMA_VERSION=v0.40.19-xollama.1   钉死的运行时版本
  XO_PORT=22434                       宿主端口（生图 API）
  XO_WEB_PORT=22435                   画图前端端口
  XO_GPU_MODE=auto                    GPU 透传: auto|cdi|gpus|manual|none
  XO_EDIT_MODEL=mannix/flux2-klein:4b 图生图编辑模型（设为空跳过下载）
  XO_DL_MIN_GB=27                     磁盘预检下限（GB，含编辑模型）
EOF
}

cmd_menu() {
    if [ ! -t 0 ]; then
        usage
        return 0
    fi
    while true; do
        echo
        echo "═══ xollama-z-image ═══"
        echo " 1) 环境体检        6) 状态一览"
        echo " 2) 全量部署        7) 跟踪日志"
        echo " 3) 启动服务        8) 出图自检"
        echo " 4) 停止服务        9) 画图前端"
        echo " 5) 重启服务        0) 接入地址"
        echo " h) 帮助            q) 退出"
        read -r -p "选择: " choice
        case "$choice" in
            1) cmd_doctor || true ;;
            2) cmd_deploy ;;
            3) cmd_start ;;
            4) cmd_stop ;;
            5) cmd_restart ;;
            6) cmd_status ;;
            7) cmd_logs || true ;;
            8) cmd_test_gen || true ;;
            9) cmd_web || true ;;
            0) cmd_url ;;
            h|H) usage ;;
            q|Q) exit 0 ;;
            *) warn "无效选择" ;;
        esac
    done
}

run_cmd() {
    case "${1:-}" in
        doctor)        cmd_doctor ;;
        deploy)        cmd_deploy ;;
        fetch-runtime) bash "$ROOT/scripts/fetch_runtime.sh" "$XO_DIST_DIR" "$XO_XOLLAMA_VERSION" "$XO_PROXY" ;;
        fetch-model)   mkdir -p "${XO_DATA_DIR}/models/blobs"; bash "$ROOT/scripts/fetch_model.sh" "$XO_MODEL_DIR" "$XO_MANIFEST" "${XO_DATA_DIR}/models/blobs" "$XO_PROXY" ;;
        fetch-edit-model)
            [ -n "$XO_EDIT_MODEL" ] || { fail "XO_EDIT_MODEL 未配置（.env 里设为空即永久跳过）"; return 1; }
            bash "$ROOT/scripts/fetch_edit_model.sh" \
                "$XO_MODEL_DIR" "${XO_DATA_DIR}/models/blobs" "${XO_DATA_DIR}/models/manifests" \
                "$XO_PROXY" ;;
        assemble)      bash "$ROOT/scripts/assemble_model.sh" "$XO_MODEL_DIR" "$XO_MANIFEST" "$XO_DATA_DIR" ;;
        build-image)   cmd_build_image ;;
        start)         cmd_start ;;
        stop)          cmd_stop ;;
        restart)       cmd_restart ;;
        status)        cmd_status ;;
        logs)          cmd_logs ;;
        url)           cmd_url ;;
        test-gen)      cmd_test_gen "${2:-}" ;;
        web)           cmd_web ;;
        web-stop)      cmd_web_stop ;;
        menu)          cmd_menu ;;
        help|-h|--help) usage ;;
        '')
            cmd_menu
            ;;
        *)
            fail "未知命令: $1"
            usage >&2
            return 2
            ;;
    esac
}

# 可测性钩子：ONEKEY_NO_EXEC=1 时仅加载定义不执行（供 source 单测）
if [ "${ONEKEY_NO_EXEC:-0}" != "1" ]; then
    run_cmd "$@"
fi

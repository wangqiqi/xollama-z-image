# 部署与复现指南

本文说明 `onekey_start.sh` 各步骤实际做了什么，便于在其他机器上复现或手工排障。

## 架构

```
┌────────────────────────── 宿主机 ──────────────────────────┐
│                                                            │
│  ┌──────────────── 容器 xollama ────────────────┐          │
│  │  /usr/local/bin/xollama serve   (v0.40.19)   │          │
│  │       └─ opencoti-llamafile 引擎 (b131)      │── CUDA ──┼── RTX 4090
│  │  /root/.ollama  ← bind mount ollama-data/    │          │
│  │  监听 0.0.0.0:22434  ←→  宿主端口 22434       │          │
│  └──────────────────────────────────────────────┘          │
│                                                            │
│  业务容器 ──→ http://172.17.0.1:22434/v1/...               │
└────────────────────────────────────────────────────────────┘
```

镜像 `xollama:local` = 基础镜像（Debian 12 系）+ 官方 Release 两个包解压到 `/usr/local`：

| 包 | 内容 | 解压后 |
|---|---|---|
| `xollama-linux-amd64.tar.zst`（~1.7GB） | `bin/xollama` 主程序 + llama.cpp CUDA 12/13/Vulkan 运行时 | `/usr/local/bin` `/usr/local/lib/ollama` |
| `xollama-linux-amd64-opencoti.tar.zst`（~1.0GB） | opencoti 引擎（媒体模型推理核心）+ CUDA/Vulkan 组件 | 合并进 `/usr/local/lib/ollama` |

## 步骤详解（对应 onekey 子命令）

### 1. `fetch-runtime` — 下载运行时（~2.75GB）

- 来源：`github.com/mann1x/xollama/releases/download/<XO_XOLLAMA_VERSION>/...`（版本钉死在 `.env`，默认 `v0.40.19-xollama.1`——本项目验证过的组合）
- 网络：优先走 `XO_PROXY`（默认 `http://127.0.0.1:7897`，探测可用才用）；代理不可用自动回退直连
- 抗停滞：`curl -C - --speed-limit 102400 --speed-time 30` 循环续传（低于 100KB/s 持续 30s 即断开重连），直连 GitHub 国内常见"突发-停滞"节奏就是靠这个磨完的
- 完整性：下载完做 `zstd -t` 校验，通过才算完成；已存在且校验通过 → 自动跳过（幂等）

### 2. `fetch-model` — 下载模型（~5.96GB + 2 个小 blob）

| 文件 | 来源 | 大小 |
|---|---|---|
| `z_image_turbo-Q4_0.gguf`（主模型） | ModelScope `leejet/Z-Image-Turbo-GGUF`（国内 18-30MB/s） | 3512.7 MB |
| `Qwen3-4B-Q4_0.gguf`（文本编码器） | ModelScope `unsloth/Qwen3-4B-GGUF` | 2265.7 MB |
| `z_image_turbo_vae.bin`（VAE） | ollama.com（单连接限速 ~165KB/s，脚本用 **8 连接分片并行**绕过） | 319.8 MB |
| config + 模型定义 JSON（小 blob） | ollama.com | < 1 KB |

- **版本钉死**：所有文件的 sha256 期望值来自 [`manifests/z-image-turbo.manifest.json`](../manifests/z-image-turbo.manifest.json)（官方 registry manifest 快照）。下载后逐一校验，不匹配即报错——保证任何机器上装配出的模型比特级一致
- 幂等：文件已存在且 sha256 匹配 → 跳过

### 3. `assemble` — 装配为 ollama 模型布局

关键认知：**ollama 的 blob 就是原始文件字节**（本仓库已验证三文件 sha256 与官方 manifest 完全吻合），因此可以跳过 `xollama pull` 在线拉取，直接本地装配：

```
ollama-data/
└── models/
    ├── blobs/sha256-<digest>                    ← 源文件硬链接（不占双份空间）
    └── manifests/registry.ollama.ai/mannix/z-image/turbo   ← 官方 manifest 原样
```

装配后 `GET /api/tags` 即可看到 `mannix/z-image:turbo`，capabilities 含 `image_generation`。

### 4. `fetch-edit-model` — 下载图生图编辑模型（~6.5GB）

图生图（`POST /v1/images/edits`）由 **FLUX.2 klein** 专责：z-image:turbo 虽标注 `image_edit` 能力，但编辑路径会崩引擎（详见 [TROUBLESHOOTING 第 7 节](TROUBLESHOOTING.md#7-图生图v1imageseditsz-image-崩溃tls-拦截单连接限速)）。

- **三源国内策略**：主权重走 ModelScope（unsloth 官方镜像，直连 20-40MB/s）；VAE 走 ollama.com（直连 8 分片）；registry.ollama.ai 因 TLS 拦截 + 限速被绕开
- **自造 manifest**：ModelScope 的 Q8_0 与 mannix 官方 blob 非 bit-exact，脚本本地生成引擎配置（`xollama.json` 引用 ModelScope 文件 digest），装配后 `/api/tags` 正常、引擎实测通过
- 完整性：全文件 sha256 校验；幂等：blob 已存在且匹配 → 跳过；`.env` 里 `XO_EDIT_MODEL=` 设空可跳过此步（仅文生图）
- manifest 落盘 `ollama-data/models/manifests/registry.ollama.ai/mannix/flux2-klein/4b`，`start` 后 `/api/tags` 可见

### 4. `build-image` — 构建本地镜像

- 基底：`build/Dockerfile` 的 `FROM` 默认 `docker.1ms.run/pgvector/pgvector:pg16`（Debian 12，glibc 2.36 满足 ≥2.28）。任何 Debian 12/Ubuntu 22.04+ 系基底都行，改 `XO_BASE_IMAGE` 即可
- 为何不用官方 `mannixita/xollama` 镜像：见[踩坑实录](TROUBLESHOOTING.md#1-官方-docker-镜像拉不到)。Release 二进制与镜像内容一致（镜像也是这两个包打的）

### 5. `start` — 启动容器（GPU 透传自动探测）

`scripts/gpu_flags.sh` 按以下顺序探测，取第一个成功的：

1. **CDI**：`--device nvidia.com/gpu=all`（要求 Docker 25+ 且 `/etc/cdi/nvidia.yaml` 有效）
2. **--gpus all**（要求 nvidia runtime 已配置）
3. **手动直挂**（免 root 兜底）：`--device /dev/nvidia0 /dev/nvidiactl /dev/nvidia-uvm` + 挂载宿主 `libcuda.so.1`/`libnvidia-ml.so.1` 到 `/gpulibs` + `LD_LIBRARY_PATH=/gpulibs` + 挂载宿主 `nvidia-smi`
4. 全部失败 → CPU 模式（生图会很慢，仅排障用）

可用 `XO_GPU_MODE=auto|cdi|gpus|manual|none` 强制指定。

## 配置（.env）

```bash
cp .env.example .env   # 然后按机器修改
```

- `.env` 采用 `KEY=VALUE` 格式（# 注释、成对引号自动剥除），**不做代码执行**，比 source 脚本更安全
- 优先级：**同名环境变量 > .env > 内置默认值**
- `.env` 不入库（.gitignore）；每台机器复制 `.env.example` 后自行修改

| 变量 | 默认 | 说明 |
|---|---|---|
| `XO_PROXY` | `http://127.0.0.1:7897` | 下载代理；设为空字符串走直连 |
| `XO_XOLLAMA_VERSION` | `v0.40.19-xollama.1` | 钉死的运行时版本 |
| `XO_PORT` | `22434` | 宿主端口 |
| `XO_WEB_PORT` | `22435` | 画图前端端口（`./onekey_start.sh web`） |
| `XO_GPU_MODE` | `auto` | GPU 透传方式 |
| `XO_BASE_IMAGE` | `docker.1ms.run/pgvector/pgvector:pg16` | Dockerfile 基底 |
| `XO_MODEL` | `mannix/z-image:turbo` | 生图测试用的模型名 |
| `XO_EDIT_MODEL` | `mannix/flux2-klein:4b` | 图生图编辑模型（设空跳过下载） |

## 每日运维

```bash
./onekey_start.sh status     # 容器/模型/显存/前端/端口一览
./onekey_start.sh logs       # 跟踪日志
./onekey_start.sh restart    # 重启（幂等）
./onekey_start.sh test-gen   # 出图自检
./onekey_start.sh web        # 画图前端（http://localhost:22435）
```

升级模型/运行时：改 `.env` 里的版本号或跑 `./onekey_start.sh fetch-model --refresh` 刷新 manifest 快照，然后重跑 `deploy` + `restart`。

<div align="center">

# 🎨 xollama-z-image

**本地 Docker 化的 Z-Image Turbo 文生图服务**

*Self-hosted Z-Image Turbo text-to-image service — xOllama + opencoti engine, OpenAI-compatible API, idempotent one-key deployment.*

[![CI](https://github.com/wangqiqi/xollama-z-image/actions/workflows/ci.yml/badge.svg)](https://github.com/wangqiqi/xollama-z-image/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Linux%20%2B%20NVIDIA%20GPU-blue)](#-要求)
[![Docker](https://img.shields.io/badge/deploy-Docker-2496ED?logo=docker&logoColor=white)](#-快速开始)

</div>

---

> ⚡ **RTX 4090 实测：1024×1024 单张 ≈ 4.8 秒**（8 步蒸馏，模型热身后），显存峰值 ≈ 8.4 GiB —— [Benchmark 详见 docs/BENCHMARK.md](docs/BENCHMARK.md)

<div align="center">

| 雪地赤狐 · 写实摄影 | 赛博霓虹街 · 中文招牌 | 高山湖泊 · 风光摄影 |
|---|---|---|
| ![雪地赤狐](docs/images/sample-fox.png) | ![霓虹街](docs/images/gallery/neon-city.png) | ![高山湖泊](docs/images/gallery/mount-lake.png) |
| `telephoto shot, ultra detailed` | `neon-lit cyberpunk city street after rain` | `crystal alpine lake at sunrise` |

*以上图片均由本服务实际生成（1024×1024）——包括中文霓虹招牌的文字渲染。*

</div>

## ✨ 特性

- 🚀 **快**：Z-Image Turbo 8 步蒸馏，4090 上热身单张 ~4.8s（[bench 实测](docs/BENCHMARK.md)）
- 🔌 **OpenAI 兼容**：`POST /v1/images/generations`，返回 `b64_json`；支持 `seed / steps / cfg_scale / sampler / scheduler / negative_prompt`
- 🐳 **全容器化**：一个容器 = xOllama 运行时 + opencoti 推理引擎，`--restart unless-stopped` 常驻
- 🔁 **幂等部署**：下载/校验/装配/构建/编辑模型五部曲，每步可重入，克隆仓库即可在新机器复现
- 🇨🇳 **国内网络友好**：模型走 ModelScope 加速、GitHub 经代理断点续传、Docker 镜像源全被墙也有本地构建兜底（[踩坑实录](docs/TROUBLESHOOTING.md)）
- 🩺 **自检内建**：`doctor` 环境体检（含驱动一致性检测）、`test-gen` 出图自检、CI 三岗静态检查
- 🖼️ **画图前端**：可选的单文件 Web UI（[web/index.html](web/index.html)），`./onekey_start.sh web` 一键启动；文生图 + 图生图（上传参考图改图），seed 复现、一键下载
- 🪄 **图生图**：`POST /v1/images/edits` 图片编辑由 **FLUX.2 klein** 专责（Z-Image 的编辑路径有引擎 bug，见[踩坑](docs/TROUBLESHOOTING.md#7-图生图v1imageseditsz-image-崩溃tls-拦截单连接限速)），部署自动拉取编辑模型
- 📦 **附加能力**：同引擎还支持图片编辑 / TTS / 语音转写 / 文生视频（[API 文档](docs/API.md)）

## 🚀 快速开始

```bash
git clone https://github.com/wangqiqi/xollama-z-image.git && cd xollama-z-image
cp .env.example .env          # 按机器修改（代理/端口/GPU 模式）
./onekey_start.sh             # 进入交互菜单；或按下面四步走
```

```bash
./onekey_start.sh doctor      # ① 环境体检
./onekey_start.sh deploy      # ② 全量部署（幂等，~27GB 磁盘空间，含图生图编辑模型）
./onekey_start.sh start       # ③ 启动（GPU 透传自动探测）
./onekey_start.sh test-gen    # ④ 出图验收
```

完成。业务侧接入：

```bash
curl http://localhost:22434/v1/images/generations \
  -H "Content-Type: application/json" \
  -d '{"model": "mannix/z-image:turbo", "prompt": "a lighthouse at dusk", "size": "1024x1024"}'
```

图生图（上传参考图 + 编辑指令，模型用编辑专用的 flux2-klein）：

```bash
curl http://localhost:22434/v1/images/edits \
  -F "model=mannix/flux2-klein:4b" \
  -F "image=@input.png" \
  -F "prompt=给主体戴上一顶红色圣诞帽，其余保持不变"
```

不想写代码？一条命令起本地画图前端（可选）：

```bash
./onekey_start.sh web          # 浏览器打开 http://localhost:22435
./onekey_start.sh web-stop     # 不用时停掉
```

## 🎛️ onekey 命令一览

| 命令 | 作用 |
|---|---|
| `doctor` | 环境体检（Docker / GPU / 驱动一致性 / 代理 / 磁盘 / 端口） |
| `deploy` | 全量部署五部曲（下载运行时 → 下载模型 → 装配 → 构建镜像 → 编辑模型） |
| `start` / `stop` / `restart` / `status` / `logs` | 服务运维（全部幂等） |
| `test-gen [prompt]` | 出图自检，保存到 `output/` |
| `web` / `web-stop` | 画图前端启动/停止（默认端口 22435） |
| `url` | 打印给上层业务的接入地址 |
| `fetch-runtime` / `fetch-model` / `fetch-edit-model` / `assemble` / `build-image` | 单步执行（编辑模型 ~6.5GB，XO_EDIT_MODEL 设空跳过） |

## ⚙️ 配置（.env）

```bash
cp .env.example .env    # 每台机器一次；.env 不入库
```

| 变量 | 默认 | 说明 |
|---|---|---|
| `XO_PROXY` | `http://127.0.0.1:7897` | 下载代理（空值 = 直连；海外机器建议留空） |
| `XO_XOLLAMA_VERSION` | `v0.40.19-xollama.1` | 钉死的运行时版本 |
| `XO_PORT` | `22434` | 宿主端口（唯一需要避让冲突的端口） |
| `XO_WEB_PORT` | `22435` | 画图前端端口 |
| `XO_MODEL` | `mannix/z-image:turbo` | 文生图模型 |
| `XO_EDIT_MODEL` | `mannix/flux2-klein:4b` | 图生图编辑模型（设空跳过下载） |
| `XO_GPU_MODE` | `auto` | `auto \| cdi \| gpus \| manual \| none`，自动探测降级 |
| `XO_BASE_IMAGE` | Debian 12 系 | Dockerfile 基底 |

优先级：**环境变量 > .env > 内置默认值**。完整清单见 [.env.example](.env.example)。

## ✅ 测试验证

部署完成后按 [docs/VERIFICATION.md](docs/VERIFICATION.md) 验收清单逐项检查（环境体检 → 幂等部署 → 服务健康 → 出图 → 脱敏审计），CI 在每次 push/PR 时跑静态三岗（`bash -n` / `shellcheck` / 入口冒烟）。

## 📚 文档

| 文档 | 内容 |
|---|---|
| [部署与复现指南](docs/DEPLOY.md) | 架构图、每步从哪下载、怎么校验、配置详解 |
| [API 用法](docs/API.md) | 参数表、curl/Python 示例、容器间接入、其他媒体接口 |
| [踩坑实录](docs/TROUBLESHOOTING.md) | 国内镜像源路线实测表、驱动部分升级、CDI 失效、下载停滞应对 |
| [验收清单](docs/VERIFICATION.md) | 五步验收流程与通过标准 |

## 📋 要求

| 资源 | 最低 | 推荐（验证平台） |
|---|---|---|
| GPU 显存 | 12 GiB（1024×1024 @ 8 steps） | 24 GiB（RTX 4090） |
| 系统内存 | 4 GiB | 8 GiB |
| 磁盘（全量部署） | 27 GiB | 30 GiB+ |
| 软件 | Docker 25+、curl、zstd、python3 | - |
| 网络 | 可达 ModelScope 或 ollama.com；GitHub Release 下载建议走代理 | - |

平台要求 Linux x86_64 + NVIDIA GPU。国内网络建议配代理（仅 GitHub Release 下载需要；模型走 ModelScope 直连即可）。

## 📊 Benchmark

RTX 4090 实测（完整数据与复现方法见 [docs/BENCHMARK.md](docs/BENCHMARK.md)）：

| 分辨率 | steps | 稳态耗时 | 显存峰值 |
|---|---|---|---|
| 512×512 | 8 | **1.0 s** | 7.5 GiB |
| 768×768 | 8 | **2.2 s** | 11.1 GiB |
| 1024×1024（推荐） | 8 | **4.8 s** | 8.4 GiB |
| 1024×1024 | 32 | 16.9 s | 14.1 GiB |

官方参照：RTX 3090 同模型 1024×1024 ≈ 36 s/张（[mannix 媒体文档](https://github.com/mann1x/xollama/blob/dev/docs/xollama/media.mdx)）。其他显卡欢迎按文档方法测量后 PR。

## 🙏 Credits

| 组件 | 来源 | 许可 |
|---|---|---|
| Z-Image-Turbo 模型权重 | [Alibaba Tongyi Lab](https://huggingface.co/Comfy-Org/z_image_turbo)（GGUF: [leejet](https://huggingface.co/leejet/Z-Image-Turbo-GGUF)，编码器: [unsloth](https://huggingface.co/unsloth/Qwen3-4B-GGUF)） | Apache-2.0 |
| xOllama 运行时 + opencoti 引擎 | [mann1x/xollama](https://github.com/mann1x/xollama) | MIT |
| 模型分发加速 | ModelScope / ollama.com | - |

> 本项目是与上述上游无关的独立部署方案；与官方 Ollama 不兼容（官方图像生成目前仅支持 macOS，Linux 路线见 [踩坑实录](docs/TROUBLESHOOTING.md)）。

## License

代码以 [MIT](LICENSE) 许可发布。第三方组件遵循其自身许可：Z-Image-Turbo 模型权重（含 GGUF 与文本编码器）为 **Apache-2.0**（Alibaba Tongyi Lab / leejet / unsloth）；xOllama 运行时与 opencoti 引擎为 **MIT**（mann1x）。

<div align="center">

**如果对你有用，欢迎 ⭐ Star**

</div>

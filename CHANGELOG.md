# Changelog

所有显著变更记录在本文件。格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

## [v1.2.0] - 2026-12-12

### 新增

- 🪄 **图生图（image-to-image）**：前端「图生图」tab——上传参考图（点选/拖拽）+ 编辑指令，调 `POST /v1/images/edits` 出图，结果保持原图尺寸
- 🧩 **编辑模型接入**：`mannix/flux2-klein:4b`（FLUX.2 klein，4B）作为编辑专责模型；**国内三源下载**——主权重走 ModelScope（unsloth 官方镜像直连分片，实测 40MB/s）、VAE 走 ollama.com（直连 8 分片，bit-exact）、自造 manifest 绕开 registry.ollama.ai 的 TLS 拦截与限速；全部 sha256 校验 + 幂等
- 🔁 **deploy 五部曲**：新增第 5 步下载编辑模型（幂等；`XO_EDIT_MODEL` 设空跳过）；磁盘预检下限上调至 27GB
- 🩺 **前端模型检测**：健康检查顺带探测编辑模型，未安装时 tab 显示「图生图（未装模型）」并给出安装指引

### 修复

- 🎚️ 画图前端默认引导强度改为最小值 1（Z-Image Turbo 为蒸馏模型，低 cfg 出图更自然），标签标注建议范围 1~2

### 已知问题（已规避）

- `mannix/z-image:turbo` 被 `/api/tags` 标注 `image_edit` 能力，但编辑路径存在引擎 bug（`z_image_omni` preset 下 media engine 崩溃 502），图生图一律走 flux2-klein——详见 TROUBLESHOOTING 第 7 节

## [v1.1.0] - 2026-12-12

### 新增

- 🖼️ **onekey 画图前端子命令**：`./onekey_start.sh web` 一键后台启动（幂等，含端口冲突检测与就绪等待）、`web-stop` 停止（pidfile + 按端口兜底清理）；交互菜单新增「画图前端」项；`status` / `url` 输出集成前端地址
- ⚙️ 新增配置项 `XO_WEB_PORT`（默认 `22435`），纳入三层配置体系（环境变量 > .env > 内置默认值）

### 文档

- README / DEPLOY / VERIFICATION / API 同步画图前端用法；验收清单新增画图前端验收节；CI 冒烟增加 `web` 帮助文本断言

## [v1.0.0] - 2026-12-12

首个正式版本。

### 新增

- 🎨 **文生图服务**：Z-Image Turbo（8 步蒸馏），OpenAI 兼容 `POST /v1/images/generations`，返回 `b64_json`，支持 `seed / steps / cfg_scale / sampler / scheduler / negative_prompt`
- 🐳 **全容器化部署**：xOllama 运行时 + opencoti 引擎单容器常驻（`--restart unless-stopped`），GPU 透传五种模式自动探测降级（`auto | cdi | gpus | manual | none`）
- 🔁 **幂等一键运维**：`onekey_start.sh` 菜单 + 子命令（`doctor / deploy / start / stop / restart / status / logs / test-gen / url` 与单步执行），`.env / .env.example` 三层配置
- 🖼️ **画图前端**（本版新增）：`web/index.html` 单文件 Web UI，零依赖、无 CDN、离线可用；提示词中英双语、尺寸三档、steps/cfg 滑块、seed 复现与随机、历史画廊、下载 PNG、参数复制
- 🩺 **自检内建**：`doctor` 环境体检（驱动一致性检测）、`test-gen` 出图自检、CI 三岗静态检查（`bash -n` / `shellcheck` / 入口冒烟）
- 🇨🇳 **国内网络友好**：模型走 ModelScope 加速、GitHub 经代理断点续传、Docker 镜像源本地构建兜底
- 📚 **完整文档**：DEPLOY（架构与复现）/ API（参数与接入）/ BENCHMARK（实测基准）/ TROUBLESHOOTING（踩坑实录）/ VERIFICATION（验收清单）

### 基准

RTX 4090 实测（详见 [docs/BENCHMARK.md](docs/BENCHMARK.md)）：512² ≈ 1.0s · 768² ≈ 2.2s · 1024² ≈ 4.8s @ 8 steps，显存峰值 ≈ 8.4 GiB。

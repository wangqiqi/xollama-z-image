# 测试验证流程（部署验收清单）

本文是本项目实际执行过的验收流程。在**任何一台新机器**上完成部署后，按此清单逐项验证。
前四步的自动化入口：`./onekey_start.sh doctor` / `deploy` / `start` / `test-gen`。可选前端验收见第 5 节。

## 1. 环境体检（部署前）

```bash
./onekey_start.sh doctor
```

| # | 检查项 | 通过标准 |
|---|---|---|
| 1.1 | 工具链 | curl / zstd / python3 / git 全部 ✅ |
| 1.2 | Docker | `docker ps` 可用（用户在 docker 组或 root） |
| 1.3 | GPU | nvidia-smi 正常返回显卡与显存 |
| 1.4 | **驱动一致性** | `内核模块版本 == 用户态库版本`（不等 → 重启机器） |
| 1.5 | 代理 | 配置的 XO_PROXY 返回 204（不可用会自动回退直连，仅提示） |
| 1.6 | 磁盘 | 可用 ≥ XO_DL_MIN_GB（默认 27GB，含编辑模型） |
| 1.7 | 端口 | XO_PORT 空闲或由本服务占用 |

> 1.4 是本仓库踩过的真坑：Ubuntu 自动升级用户态驱动库而内核模块未重载，宿主 `nvidia-smi` 看似正常，容器内 CUDA 全挂。详见 [TROUBLESHOOTING.md](TROUBLESHOOTING.md#4-驱动部分升级容器宿主-cuda-全挂)。

## 2. 全量部署 + 幂等性

```bash
./onekey_start.sh deploy     # 首次：下载 → 校验 → 装配 → 构建
./onekey_start.sh deploy     # 第二次：所有步骤应显示"已存在/跳过"
```

| # | 验收项 | 通过标准 |
|---|---|---|
| 2.1 | 运行时下载 | 两个 tar.zst 通过 `unzstd -t`；脚本输出"已存在且校验通过，跳过" |
| 2.2 | 模型下载 | 3 个大文件 + 2 个小 blob，sha256 与官方 manifest 逐一吻合 |
| 2.3 | 装配 | `ollama-data/models/blobs/` 有 5 个 blob；manifest 就位 |
| 2.4 | 幂等 | 重跑 deploy 全部跳过，无重复下载/构建 |
| 2.5 | CI 静态检查 | GitHub Actions 三岗全绿（bash -n / shellcheck / 入口冒烟） |

## 3. 服务健康

```bash
./onekey_start.sh start && ./onekey_start.sh status
```

| # | 验收项 | 通过标准 |
|---|---|---|
| 3.1 | 版本接口 | `curl localhost:${XO_PORT}/api/version` 返回 xollama 版本号 |
| 3.2 | 模型识别 | `/api/tags` 中 `mannix/z-image:turbo` 存在，capabilities 含 `image_generation` |
| 3.3 | GPU 可见 | `docker exec xollama nvidia-smi` 返回显卡（GPU_MODE=none 时豁免） |
| 3.4 | 启动幂等 | 容器运行中重跑 `start` → "已在运行，跳过" |

## 4. 出图验收

```bash
./onekey_start.sh test-gen
```

| # | 验收项 | 通过标准 |
|---|---|---|
| 4.1 | 首次出图 | HTTP 200，冷启动 ≤ 90s（含模型加载） |
| 4.2 | 热身出图 | 第二次调用 ≤ 30s（RTX 4090 实测 ~5s） |
| 4.3 | 图片完整 | PNG ≥ 500KB，可正常打开 |
| 4.4 | 显存 | 峰值 < 16GiB（4090 实测 7.7GiB；wan2.2 等视频模型另计） |

## 5. 画图前端（可选）

```bash
./onekey_start.sh web && ./onekey_start.sh status
```

| # | 验收项 | 通过标准 |
|---|---|---|
| 5.1 | 前端启动 | 命令输出 `画图前端就绪`，打印本机与局域网地址 |
| 5.2 | 页面可访问 | 浏览器打开 `http://localhost:${XO_WEB_PORT}`，右上角显示「在线 · 版本号」 |
| 5.3 | 端到端文生图 | 填提示词点「生成」，出图并显示 seed/耗时（热身后 1024² ≤ 30s） |
| 5.4 | 启动幂等 | 重跑 `web` → "已在运行，跳过" |
| 5.5 | 停止 | `web-stop` 后端口释放，`status` 显示"未运行" |
| 5.6 | 图生图 | 装有编辑模型时（`/api/tags` 含 flux2-klein），切「图生图」上传参考图 + 编辑指令，出图成功且保持原图尺寸；未装时 tab 显示"未装模型"并有明确提示 |

> 前端为纯静态页（`web/index.html`），由 `python3 -m http.server` 挂起；浏览器直连 `${XO_PORT}` 的 API（xOllama 默认放行 localhost 来源，无需额外配置）。

## 6. 脱敏审计（每次公开推送前）

```bash
for pat in "jwzhou" "192\.168" "password\|passwd" "token" "secret"; do
  git grep -ilE "$pat" HEAD && echo "↑ 命中 $pat，需处理"
done
```

通过标准：全部无命中（`api_key="xollama"` 占位符与 Docker 网关常量 `172.17.0.1` 豁免）。
机器个性化值只允许存在于 gitignored 的 `.env` 与未跟踪的运行数据目录。

## 7. CI 说明

[.github/workflows/ci.yml](../.github/workflows/ci.yml) 在 push/PR 时运行三个 job：

| Job | 内容 | 门槛 |
|---|---|---|
| syntax | `bash -n` 全量脚本 | error 即失败 |
| lint | `shellcheck -S error` | error 级失败（warning 放行） |
| smoke | help 冒烟 + 配置默认值 + 未知命令非零退出 | 全部通过 |

GPU/Docker 相关路径（真实下载、容器启动、出图）无法在 CI 里运行，由第 1-4 节在目标机器上人工验收——这正是本文档存在的意义。

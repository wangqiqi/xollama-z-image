# 踩坑实录（2026-12-03 部署实测）

本文记录本次部署实际撞到并绕过的每一个坑，按"现象 → 原因 → 解法"组织。换了网络环境/换了机器，这些结论仍是最快的路线图。

## 1. 官方 Docker 镜像拉不到

**现象**：`docker pull mannixita/xollama`（以及 GHCR `ghcr.io/mann1x/xollama`）各路线全部失败。

**实测路线表**（2026-12，国内网络）：

| 路线 | 结果 |
|---|---|
| Docker Hub 直连 | TLS 全超时（被墙） |
| `docker.1ms.run` | 热门镜像可用（pgvector ✓）；**冷门镜像卡 manifest，10 分钟零字节** |
| DaoCloud `docker.m.daocloud.io` | 白名单机制，冷门镜像直接拒绝（返回 issue 链接提示不在白名单） |
| GHCR 直连 | TLS 可建连但 blob 零流量（被精准阻断） |
| `ghcr.m.daocloud.io` | 同样白名单拒绝 |
| `docker.1panel.live` / `hub.rat.dev` | 超时 |
| `docker.xuanyuan.me` | 要求开通付费 |
| `docker.aityp.com` | 要求注册登录 |
| `mirror.gcr.io` | 不可达 |

**解法**：放弃拉镜像，改为下载 GitHub Release 的两个 tar.zst 包本地构建（内容与官方镜像一致——镜像本身就是这两个包打的）。下载经代理 + 断点续传循环完成。

## 2. GitHub 直连/代理下载"突发-停滞"

**现象**：`github.com` 直连只有 ~28KB/s；走代理首连 6.6MB/s，但持续下载会周期性停滞（25 秒零字节）；`gh-proxy.com` 等公共代理对小文件（install.sh）可用，对 GB 级 release 资产反复失败；`ghfast.top`/`gh.llkk.cc`/`moeyy` 等一批公共代理对大文件全部 000/404/限流页。

**解法**：

```bash
curl -sL -C - --speed-limit 102400 --speed-time 30 -o FILE URL
# 失败就重试循环，-C - 续传；scripts/fetch_runtime.sh 已内置
```

另注意：`pkill -f` 的模式若与调用脚本自身命令行文本重合会自杀（本次真实踩到），清理进程时模式要避开自身。

## 3. ollama.com 模型下载限速

**现象**：单连接 ~165KB/s（5.96GB 要 10 小时+）；开 4 并发聚合也只有 ~0.5MB/s（按 IP 限速，并发无效）。

**解法**（本仓库已固化）：
- 主模型/编码器 → **ModelScope**（同一文件的字节与 ollama blob 完全一致，18-30MB/s）
- VAE（ModelScope 无镜像）→ ollama.com **8 连接 range 分片并行**后 `cat` 合并，聚合速度提升 ~3 倍
- `hf-mirror.com` 当时不可达；`huggingface.co` 直连同墙

**验证方法**：下载完的文件 sha256 必须等于官方 manifest 各 layer digest（`scripts/fetch_model.sh` 自动做）。

## 4. 驱动"部分升级"：容器/宿主 CUDA 全挂

**现象**：容器内 `nvidia-smi` 报 `Failed to initialize NVML: Driver/library version mismatch (NVML library version: 580.196)`，而宿主机 `nvidia-smi` 看似正常。

**原因**：Ubuntu 自动升级了用户态驱动库（580.178.04 → 580.196.07）但内核模块还是旧的（升级后未重启）。宿主 `nvidia-smi` 因静态链接 NVML 看不出来，但一切动态加载 libcuda 的程序（含容器）都会失败。

**诊断**：

```bash
cat /proc/driver/nvidia/version                # 内核模块版本
readlink -f /usr/lib/x86_64-linux-gnu/libcuda.so.1   # 用户态库版本
# 两者不一致 → 需要重启
```

**解法**：重启。重启后内核加载新模块，版本一致。重启前确认业务容器 RestartPolicy（`docker update --restart unless-stopped <name>`），否则重启后不自动拉起。

## 5. CDI 规格过期导致 GPU 容器起不来

**现象**：`docker run --gpus all` 和 `--device nvidia.com/gpu=all` 都报 `failed to fulfil mount request: open /run/nvidia-persistenced/socket: no such file or directory`。

**原因**：`/etc/cdi/nvidia.yaml` 是 2024 年生成的旧规格，包含 persistenced 套接字挂载项，而该守护进程未运行；文件属主 root，普通用户改不了。

**解法（三选一）**：
1. `sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml`（推荐，重新生成当前规格）
2. 启动 persistenced
3. **免 root 兜底（本仓库采用）**：手动直挂设备节点 + 驱动库：

```bash
docker run --device /dev/nvidia0 --device /dev/nvidiactl --device /dev/nvidia-uvm \
  -v /usr/lib/x86_64-linux-gnu/libcuda.so.1:/gpulibs/libcuda.so.1:ro \
  -v /usr/lib/x86_64-linux-gnu/libnvidia-ml.so.1:/gpulibs/libnvidia-ml.so.1:ro \
  -v /usr/bin/nvidia-smi:/usr/bin/nvidia-smi:ro \
  -e LD_LIBRARY_PATH=/gpulibs ...
```

设备节点默认 666 权限，不需要 video/render 组。`scripts/gpu_flags.sh` 会自动按 CDI → --gpus → 手动 的顺序探测。

⚠️ 升级 NVIDIA 驱动后如果设备路径/库版本变化，手动直挂的库文件路径要用 `readlink -f` 重新解析。

## 6. 本地装配模型的两个小坑

- ollama manifest 里 **layers 有 4 项**：3 个大文件 + 1 个模型定义 JSON（`application/vnd.ollama.image.json`），别漏掉；另有独立的 config blob。缺任何一个 `xollama` 都拒绝加载
- 装好后用 `GET /api/tags` 验证，capabilities 应含 `image_generation`（`xollama list` 是客户端命令，连不上服务端会误导）

## 7. 图生图（/v1/images/edits）：z-image 崩溃、TLS 拦截、单连接限速

**现象一：`POST /v1/images/edits` 对 `mannix/z-image:turbo` 稳定 502。** `/api/tags` 给 z-image 标了 `image_edit` 能力，但真调 edits 时容器日志显示进入 `z_image_omni` preset 的 EDIT 模式，在 qwen3 conditioner 阶段 media engine 直接崩溃（EOF，端口还会变号——进程被拉起过）。结论：**能力标注 ≠ 实际可用**，编辑要用专门的模型 `mannix/flux2-klein:4b`（上游文档确认的 reference-edit 模型，4090 上 1024² 峰值显存 ~14GiB）。

**现象二：容器内 `xollama pull mannix/flux2-klein:4b` 报 `x509: certificate signed by unknown authority`。** registry.ollama.ai 国内直连被 TLS 拦截；且 `docker exec -e HTTPS_PROXY=...` 无效——pull 由容器内常驻服务进程执行，环境变量传不进去。

**现象三：registry.ollama.ai 走代理也只有 0.1~16MB/s 且极不稳定（高并发会被代理限速回落）。** 最终方案是**三源国内策略**（`scripts/fetch_edit_model.sh`）：主权重走 ModelScope 的 unsloth 官方镜像（直连 20-40MB/s，240MB×12 分片）；VAE 走 ollama.com（直连 8 分片，bit-exact 官方 digest）； mannix 私有转换的主权重 blob 拿不到 bit-exact，改为**自造 manifest**——引擎配置 `xollama.json` 把 model digest 指向 ModelScope 文件，VAE/encoder 保持官方 digest（encoder 与 z-image 同 blob 直接复用）。装配后 `/api/tags` 正常、引擎加载实测通过。

⚠️ 分片续传的两个坑：curl 必须带 `--speed-limit/--speed-time` 防挂死（曾因缺超时导致 3 连接挂死拖垮整体）；`.rest` 续传片必须精确校验等于缺失区间再 append（否则残留数据污染分片触发重置）。manifest 必须在全部 blob 校验通过后才落盘（先落盘会被 `/api/tags` 误报"已装"）。

## 8. 常用排障命令速查

```bash
./onekey_start.sh doctor                      # 一键体检（含驱动一致性）
cat /proc/driver/nvidia/version               # 内核驱动版本
readlink -f /usr/lib/x86_64-linux-gnu/libcuda.so.1
docker logs --tail 100 xollama
docker exec xollama nvidia-smi                # 容器内 GPU 状态
nvidia-smi --query-gpu=memory.used --format=csv,noheader
```

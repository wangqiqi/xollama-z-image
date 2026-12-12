# API 用法

xOllama 在端口 **22434** 上提供 OpenAI 兼容 API（注意不是官方 Ollama 的 11434）。任何 API key 都被接受（未设置鉴权时），填 `xollama` 即可。

> 不想写代码？`./onekey_start.sh web` 启动画图前端（默认 http://localhost:22435），浏览器里点选参数直接出图。

## 生图

### curl

```bash
curl http://localhost:22434/v1/images/generations \
  -H "Content-Type: application/json" \
  -d '{
    "model": "mannix/z-image:turbo",
    "prompt": "a fishing harbour at 6 a.m., 35 mm photograph",
    "size": "1024x1024",
    "seed": 42,
    "steps": 8,
    "cfg_scale": 4,
    "negative_prompt": "blurry, low quality"
  }'
```

### Python（OpenAI SDK）

```python
from openai import OpenAI
import base64

client = OpenAI(base_url="http://localhost:22434/v1", api_key="xollama")
resp = client.images.generate(
    model="mannix/z-image:turbo",
    prompt="a red fox in the snow at dawn, telephoto shot",
    size="1024x1024",
)
open("out.png", "wb").write(base64.b64decode(resp.data[0].b64_json))
```

### 参数

| 参数 | 默认 | 说明 |
|---|---|---|
| `model` | 必填 | `mannix/z-image:turbo` |
| `prompt` | 必填 | 支持中英双语（模型对中文文字渲染友好） |
| `size` | `1024x1024` | 推荐保持 1024×1024 |
| `seed` | 随机 | 固定 seed 可复现同一张图 |
| `steps` | 8 | Turbo 蒸馏版 8 步即可，加多无明显收益 |
| `cfg_scale` | 4 | prompt 服从度 |
| `sampler` / `scheduler` | 引擎默认 | 采样器/调度器 |
| `negative_prompt` | 空 | 负向提示词 |
| `response_format` | `b64_json` | 默认返回 base64 |

### 图生图编辑（/v1/images/edits）

```bash
curl http://localhost:22434/v1/images/edits \
  -F "model=mannix/flux2-klein:4b" \
  -F "image=@input.png" \
  -F "prompt=给主体戴上一顶红色圣诞帽，其余保持不变"
```

- **模型必须用 `mannix/flux2-klein:4b`**：z-image:turbo 虽被 `/api/tags` 标注 `image_edit`，但编辑路径有引擎 bug 会 502 崩溃（详见 [TROUBLESHOOTING 第 7 节](TROUBLESHOOTING.md#7-图生图v1imageseditsz-image-崩溃tls-拦截单连接限速)）
- multipart：`image[]`（一张或多张参考图）+ `prompt` 编辑指令；不传 `size` 时结果保持第一张参考图尺寸
- 前端「图生图」tab 已封装此端点；模型由 `./onekey_start.sh fetch-edit-model` 拉取（~6.5GB）

## 其他媒体接口（同一进程，opencoti 引擎）

| 端点 | 用途 |
|---|---|
| `POST /v1/images/edits` | 图生图编辑（见上方专节，模型用 flux2-klein） |
| `POST /v1/audio/speech` | TTS（另需 `xollama pull` 对应模型） |
| `POST /v1/audio/transcriptions` | 语音转写 |
| `POST /v1/videos`（任务式） | 文生视频，轮询 `GET /v1/videos/{id}` |
| `GET /v1/models` / `GET /api/tags` | 模型列表 |

详见官方 media 文档：`github.com/mann1x/xollama/blob/dev/docs/xollama/media.mdx`

## 业务容器接入

宿主端口 22434 映射自容器 `0.0.0.0:22434`，其他 Docker 容器可经：

- **宿主网关**：`http://172.17.0.1:22434`（默认 bridge 网络）
- **宿主局域网 IP**：`http://<宿主机IP>:22434`
- **compose 同网**：把业务容器加入同一网络后用容器名 `http://xollama:22434`（需容器间通信时）

排障速查：

```bash
curl http://localhost:22434/api/version          # 服务活着？
docker exec xollama nvidia-smi                   # 容器里 GPU 可见？
docker logs --tail 50 xollama                    # 最近日志
```

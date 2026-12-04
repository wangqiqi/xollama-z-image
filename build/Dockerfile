# xollama 本地构建镜像（官方 release 二进制 + opencoti 引擎）
# 基底可经 --build-arg BASE_IMAGE=... 覆盖（任何 Debian 12 / Ubuntu 22.04+ 系镜像）
ARG BASE_IMAGE=docker.1ms.run/pgvector/pgvector:pg16
FROM ${BASE_IMAGE}

COPY base/ /usr/local/
COPY opencoti/ /usr/local/

# 端口由 XOLLAMA_HOST 控制（OLLAMA_HOST 不会被读取）；容器内必须监听 0.0.0.0
ENV XOLLAMA_HOST=0.0.0.0:22434 \
    PATH=/usr/local/bin:$PATH

EXPOSE 22434

ENTRYPOINT ["/usr/local/bin/xollama", "serve"]

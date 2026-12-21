#!/bin/sh
# lume-crm 生产启动脚本 —— 阿里云 47.101.189.64:8095 -> 容器 8089
#
# 为什么有这个脚本（2026-12-21）：
#   容器一直靠手敲 docker run 起，12-20 那次重建（提交 a95e63a，动机只是加
#   APK_MIRROR 走国内 apk 源）把认证变量误写成 LUME_CRM_AUTH_PASSWORD，而
#   docker-entrypoint.sh:13 只认 LUME_AUTH_PASSWORD。结果 htpasswd 没生成、
#   HTPASSWD_FILE 没 export，认证整条静默关闭，巡检「期望 401 得 200」
#   连报 30 小时 / 1813 次。参数固化成脚本 + env 文件，重建不再靠记忆。
#
# 不要在 lume-crm.env 里加 LUME_AUTH_PASSWORD：
#   本站是只读公开演示（LUME_CRM_READONLY=1），设计上无需鉴权；而 lume 的
#   Basic 是全局门（v0.8.1 语义），一开会把公开页面和 /api/visit 埋点一起拦成
#   401。真需要鉴权请做在 nginx 层（crm.lume 的 auth_pin 会主动跳过
#   `Basic <base64>`，反代认证是它预期的形态）。
#
# 匿名聊天端点已在 nginx 限流（zone crm_chat 2r/s，见 00-api-limits.conf）。
#
# 用法: ./start.sh [镜像tag]     不传则用 DEFAULT_IMAGE
set -eu

NAME=lume-crm-app
DEFAULT_IMAGE=lume-crm:20261220-053334
IMAGE=${1:-$DEFAULT_IMAGE}
ENV_FILE=/root/lume-crm/lume-crm.env
DATA_DIR=/opt/lume-crm-data

[ -f "$ENV_FILE" ] || { echo "缺少 $ENV_FILE" >&2; exit 1; }
[ -d "$DATA_DIR" ] || { echo "缺少数据目录 $DATA_DIR" >&2; exit 1; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "镜像不存在: $IMAGE" >&2; exit 1; }

# 幂等：同名容器先删。数据在 bind mount（$DATA_DIR）里，不在容器层，删容器不丢库。
if docker ps -a --format '{{.Names}}' | grep -qx "$NAME"; then
  echo "移除旧容器 $NAME"
  docker rm -f "$NAME" >/dev/null
fi

docker run -d --name "$NAME" \
  --restart unless-stopped \
  -p 8095:8089 \
  --memory 128m \
  -v "$DATA_DIR:/app/.data" \
  --env-file "$ENV_FILE" \
  "$IMAGE" >/dev/null

# 等应用就绪：只探本机端口，不依赖容器内工具
i=0
while [ "$i" -lt 20 ]; do
  if curl -fsS -o /dev/null --max-time 2 http://127.0.0.1:8095/health 2>/dev/null; then
    break
  fi
  i=$((i + 1))
  sleep 1
done

echo "容器: $(docker ps --filter "name=^${NAME}$" --format '{{.Status}}')"
echo "本机: /health $(curl -sS -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:8095/health 2>/dev/null)"
# 认证门只应有一处：nginx。这里确认应用侧确实是 htpasswd unset（公开只读演示）
docker logs --tail 40 "$NAME" 2>&1 | grep -i "htpasswd" || true

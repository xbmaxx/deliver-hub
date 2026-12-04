#!/usr/bin/env bash
# 无 docker compose 时的部署方式：纯 docker run 起三个容器。
# 适用于群晖/绿联/威联通等 Docker 版本较老、没装 compose 插件的 NAS。
#
# 用法：
#   ./scripts/init-secrets.sh      # 首次
#   ./scripts/run-standalone.sh    # 起/重建
#
# 停止： ./scripts/run-standalone.sh down
set -euo pipefail
cd "$(dirname "$0")/.."

NET="deliver-hub-net"
IMAGE="deliver-hub:latest"

if [ "${1:-}" = "down" ]; then
  docker rm -f deliver-hub-gateway deliver-hub-admin deliver-hub-auth 2>/dev/null || true
  echo "✓ 已停止（数据仍在 data/ 目录）"
  exit 0
fi

[ -f .env ] || { echo "✗ 缺少 .env，先执行 ./scripts/init-secrets.sh" >&2; exit 1; }
set -a; . ./.env; set +a
: "${ADMIN_TOKEN:?ADMIN_TOKEN 为空，检查 .env}"
: "${AUTH_SECRET:?AUTH_SECRET 为空，检查 .env}"
PORT="${PORT:-8990}"
TZ="${TZ:-Asia/Shanghai}"

command -v docker >/dev/null 2>&1 || { echo "✗ 需要 docker" >&2; exit 1; }

echo "→ 创建网络 $NET"
docker network inspect "$NET" >/dev/null 2>&1 || docker network create "$NET" >/dev/null

echo "→ 构建镜像 $IMAGE"
docker build -t "$IMAGE" .

echo "→ 重建容器"
docker rm -f deliver-hub-gateway deliver-hub-admin deliver-hub-auth 2>/dev/null || true

mkdir -p data/deliver data/config
if [ ! -f data/config/projects.json ] && [ -f config/projects.example.json ]; then
  cp config/projects.example.json data/config/projects.json
fi

docker run -d --name deliver-hub-admin --restart unless-stopped --network "$NET" \
  --network-alias admin \
  -e PORT=8992 \
  -e DELIVER_DIR=/data/deliver \
  -e PROJECTS_JSON=/data/config/projects.json \
  -e ADMIN_HTML=/app/admin.html \
  -e ADMIN_TOKEN="$ADMIN_TOKEN" \
  -e AUTH_SECRET="$AUTH_SECRET" \
  -e TZ="$TZ" \
  -v "$PWD/data:/data" \
  "$IMAGE" python3 /app/deliver_admin.py >/dev/null

docker run -d --name deliver-hub-auth --restart unless-stopped --network "$NET" \
  --network-alias auth \
  -e AUTH_PORT=8991 \
  -e AUTH_BIND=0.0.0.0 \
  -e AUTH_SECRET="$AUTH_SECRET" \
  -e TZ="$TZ" \
  "$IMAGE" python3 /app/download_auth.py >/dev/null

# nginx 启动时会解析上游容器名，必须等 admin/auth 就绪
echo "→ 等待后端就绪"
ok=0
for _ in $(seq 1 30); do
  if docker exec deliver-hub-admin python3 -c \
      "import urllib.request;urllib.request.urlopen('http://127.0.0.1:8992/api/health',timeout=2)" >/dev/null 2>&1; then
    ok=1; break
  fi
  sleep 1
done
[ "$ok" = "1" ] || { echo "✗ admin 未就绪，看日志：docker logs deliver-hub-admin" >&2; exit 1; }

docker run -d --name deliver-hub-gateway --restart unless-stopped --network "$NET" \
  -p "$PORT:80" \
  -v "$PWD/nginx/nginx.conf:/etc/nginx/nginx.conf:ro" \
  -v "$PWD/data/deliver:/data/deliver:ro" \
  nginx:1.27-alpine >/dev/null

sleep 1
docker ps --filter name=deliver-hub --format '  {{.Names}}\t{{.Status}}\t{{.Ports}}'

IP=$(hostname -i 2>/dev/null | awk '{print $1}' || true)
echo
echo "✓ 已启动。管理台: http://${IP:-<本机IP>}:$PORT/"
echo "  管理口令见 .env 里的 ADMIN_TOKEN"

#!/usr/bin/env bash
# 可选：用 Cloudflare Quick Tunnel 把管理台临时暴露到公网。
# 每次重启域名都会变；长期使用请改用命名隧道或自己的反向代理 + 域名。
set -euo pipefail
cd "$(dirname "$0")/.."

command -v docker >/dev/null 2>&1 || { echo "✗ 需要 docker" >&2; exit 1; }

docker compose --profile tunnel up -d tunnel

echo "等待隧道域名..."
i=0
while [ $i -lt 45 ]; do
  # 排除 api./www./developers. 等 API 域名干扰
  URL=$(docker logs deliver-hub-tunnel 2>&1 \
        | grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' \
        | grep -vE '://(api|www|developers)\.' | head -1 || true)
  if [ -n "$URL" ]; then
    echo "$URL" > data/tunnel-url.txt
    echo
    echo "✓ 公网地址: $URL"
    echo "  已保存到 data/tunnel-url.txt"
    exit 0
  fi
  sleep 2
  i=$((i + 1))
done

echo "✗ 90 秒内没拿到域名，最近日志：" >&2
docker logs deliver-hub-tunnel 2>&1 | tail -8 >&2
exit 1

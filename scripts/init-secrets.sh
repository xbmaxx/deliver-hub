#!/usr/bin/env bash
# 生成 .env（管理口令 + 签名密钥）
# 用法：./scripts/init-secrets.sh [--force]
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -f .env ] && [ "${1:-}" != "--force" ]; then
  echo "✓ .env 已存在，未改动。要重新生成请加 --force"
  exit 0
fi

need_py=""
for c in python3 python; do
  command -v "$c" >/dev/null 2>&1 && need_py="$c" && break
done
if [ -z "$need_py" ]; then
  echo "✗ 需要 python3（或 python）来生成随机凭据" >&2
  exit 1
fi

TOKEN=$("$need_py" -c 'import secrets;print(secrets.token_urlsafe(24))')
SECRET=$("$need_py" -c 'import secrets;print(secrets.token_hex(32))')

cat > .env <<EOF
# 由 scripts/init-secrets.sh 生成于 $(date '+%Y-%m-%d %H:%M:%S')
ADMIN_TOKEN=$TOKEN
AUTH_SECRET=$SECRET
PORT=8990
TZ=Asia/Shanghai
EOF

chmod 600 .env

# 首次启动时把示例项目注册表落地（已存在则不覆盖）
mkdir -p data/config data/deliver
if [ ! -f data/config/projects.json ] && [ -f config/projects.example.json ]; then
  cp config/projects.example.json data/config/projects.json
  echo "✓ 已写入示例项目注册表 data/config/projects.json（可自行编辑）"
fi

echo "✓ .env 已生成（chmod 600）"
echo
echo "  管理口令 ADMIN_TOKEN : $TOKEN"
echo "                        ↑ 打开管理台时输入这个"
echo
echo "  下一步： docker compose up -d --build"

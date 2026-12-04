#!/usr/bin/env bash
# 冒烟测试：不依赖 docker，直接起两个 Python 服务验证鉴权与签名链路。
# 用法：./tests/smoke.sh
set -uo pipefail
HUB="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/deliver/mobile-app/v1.0.0" "$T/config" "$T/build"
cp "$HUB/config/projects.example.json" "$T/config/projects.json"
head -c 400000 /dev/zero | tr '\0' 'A' > "$T/build/app-release.zip"

export ADMIN_TOKEN="smoke_token_0123456789"
export AUTH_SECRET="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
export DELIVER_DIR="$T/deliver"
export PROJECTS_JSON="$T/config/projects.json"
export ADMIN_HTML="$HUB/app/admin.html"

PASS=0; FAIL=0
chk() { # chk <说明> <期望> <实际>
  if [ "$2" = "$3" ]; then echo "  ✓ $1"; PASS=$((PASS+1));
  else echo "  ✗ $1 (期望 $2，实际 $3)"; FAIL=$((FAIL+1)); fi
}

echo "[1] 弱凭据应拒绝启动"
OUT=$(ADMIN_TOKEN=short python3 "$HUB/app/deliver_admin.py" 2>&1); RC=$?
chk "短 ADMIN_TOKEN 退出码非 0" "1" "$RC"

echo "[2] publish.sh 发布"
export DELIVER_OVERRIDE=1
( cd "$HUB" && bash scripts/publish.sh mobile-app v1.0.0 "$T/build/app-release.zip" --name "移动端" >/dev/null 2>&1 )
chk "包已落盘" "1" "$(find "$T/deliver/mobile-app/v1.0.0" -name '*.zip' | wc -l | tr -d ' ')"

echo "[3] 起服务"
PORT=18992 python3 "$HUB/app/deliver_admin.py" 2>"$T/admin.err" & A=$!
AUTH_PORT=18991 AUTH_BIND=127.0.0.1 python3 "$HUB/app/download_auth.py" 2>"$T/auth.err" & B=$!
sleep 2
trap 'kill $A $B 2>/dev/null; rm -rf "$T"' EXIT
chk "admin 已监听" "1" "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18992/api/health | grep -c 200)"

echo "[4] 鉴权边界"
chk "无口令 → 401" "401" "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18992/api/projects)"
chk "有口令 → 200" "200" "$(curl -s -o /dev/null -w '%{http_code}' -H "X-Admin-Token: $ADMIN_TOKEN" http://127.0.0.1:18992/api/projects)"
chk "健康检查免鉴权 → 200" "200" "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18992/api/health)"
chk "管理页 → 200" "200" "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18992/)"

echo "[5] 签名链路"
SHARE=$(curl -s -X POST -H "X-Admin-Token: $ADMIN_TOKEN" -H "Content-Type: application/json" \
  -d '{"project":"mobile-app","version":"v1.0.0","component":"app-release.zip","expire_days":7}' \
  http://127.0.0.1:18992/api/share)
REL=$(printf '%s' "$SHARE" | python3 -c 'import json,sys;print(json.load(sys.stdin)["url"])' 2>/dev/null)
chk "签名链接已生成" "1" "$([ -n "$REL" ] && echo 1 || echo 0)"
chk "正确签名 → 200" "200" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18991$REL")"
TAMPER="${REL%????}beef"
chk "篡改签名 → 401" "401" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18991$TAMPER")"
chk "无签名 → 401" "401" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18991/mobile-app/v1.0.0/app-release.zip")"
EXPO=$(( $(date +%s) - 100 ))
SIGO=$(python3 -c "import hmac,hashlib;p='/mobile-app/v1.0.0/app-release.zip';e='$EXPO';print(hmac.new(b'$AUTH_SECRET',f'{p}|{e}'.encode(),hashlib.sha256).hexdigest())")
chk "过期链接 → 401" "401" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18991/mobile-app/v1.0.0/app-release.zip?exp=$EXPO&sig=$SIGO")"
chk "路径穿越 → 非200" "401" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18991/mobile-app/../../etc/passwd?exp=99999999999&sig=x")"

echo
echo "结果: $PASS 通过 / $FAIL 失败"
[ "$FAIL" -eq 0 ]

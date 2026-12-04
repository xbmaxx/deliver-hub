#!/usr/bin/env bash
# 发布一个新版本到本地发布区。
#
# 用法：
#   ./scripts/publish.sh <project> <version> <文件...> [选项]
#
# 选项：
#   --notes <文件>   更新说明（会存成版本目录下的 notes.md）
#   --name <显示名>  项目显示名（写入 data/config/projects.json）
#   --desc <描述>    项目描述
#   --force          允许覆盖同名同版本的已有文件
#
# 例：
#   ./scripts/publish.sh mobile-app v1.0.0 build/*.zip --notes CHANGELOG-1.0.0.md --name "移动端"
#
# 幂等：同一版本重复发布同名文件时，内容 sha256 相同则跳过；不同则报错（除非 --force）。
set -euo pipefail
cd "$(dirname "$0")/.."

die() { echo "✗ $*" >&2; exit 1; }

[ $# -ge 2 ] || die "用法: $0 <project> <version> <文件...> [--notes 文件] [--name 显示名] [--desc 描述] [--force]"

PROJECT="$1"; shift
VERSION="$1"; shift

NOTES_SRC=""; PROJ_NAME=""; PROJ_DESC=""; FORCE=0
FILES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --notes) NOTES_SRC="${2:-}"; shift 2 ;;
    --name)  PROJ_NAME="${2:-}";  shift 2 ;;
    --desc)  PROJ_DESC="${2:-}";  shift 2 ;;
    --force) FORCE=1; shift ;;
    -*) die "未知选项: $1" ;;
    *)  FILES+=("$1"); shift ;;
  esac
done

# 与后端一致的命名约束，避免建出 UI 扫不到的目录 / 路径穿越
[[ "$PROJECT" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || die "项目 id 只能含字母数字 _ -，且不以符号开头：$PROJECT"
[[ "$VERSION" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "版本号必须是 vX.Y.Z 形式：$VERSION"
[ ${#FILES[@]} -gt 0 ] || die "至少给一个 .zip 文件"

need_py=""
for c in python3 python; do
  command -v "$c" >/dev/null 2>&1 && need_py="$c" && break
done
[ -n "$need_py" ] || die "需要 python3（用于更新 projects.json）"

DELIVER="${DELIVER_DIR:-data/deliver}"
PROJECTS_JSON_PATH="${PROJECTS_JSON:-data/config/projects.json}"
export PROJECTS_JSON_PATH
VDIR="$DELIVER/$PROJECT/$VERSION"
mkdir -p "$VDIR"

for f in "${FILES[@]}"; do
  [ -f "$f" ] || die "文件不存在: $f"
  case "$f" in
    *.zip|*.ZIP) ;;
    *) die "只接受 .zip（管理台按 zip 扫描组件）: $f" ;;
  esac
  base="$(basename "$f")"
  dst="$VDIR/$base"
  if [ -f "$dst" ]; then
    new_h=$("$need_py" -c "import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())" "$f")
    old_h=$("$need_py" -c "import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],'rb').read()).hexdigest())" "$dst")
    if [ "$new_h" = "$old_h" ]; then
      echo "= 跳过（内容相同）: $PROJECT/$VERSION/$base"
      continue
    fi
    [ "$FORCE" -eq 1 ] || die "已存在且内容不同: $PROJECT/$VERSION/$base（确认要覆盖加 --force）"
    echo "! 覆盖: $PROJECT/$VERSION/$base"
  fi
  cp "$f" "$dst"
  echo "✓ 已发布: $PROJECT/$VERSION/$base ($(du -h "$dst" | cut -f1))"
done

# 更新说明
if [ -n "$NOTES_SRC" ]; then
  [ -f "$NOTES_SRC" ] || die "说明文件不存在: $NOTES_SRC"
  cp "$NOTES_SRC" "$VDIR/notes.md"
  echo "✓ 更新说明: $PROJECT/$VERSION/notes.md"
elif [ ! -f "$VDIR/notes.md" ]; then
  printf '# %s %s\n\n- \n' "$PROJECT" "$VERSION" > "$VDIR/notes.md"
  echo "✓ 已生成占位说明: $PROJECT/$VERSION/notes.md"
fi

# 注册/更新项目元数据
"$need_py" - "$PROJECT" "$PROJ_NAME" "$PROJ_DESC" "$PROJECTS_JSON_PATH" <<'PY'
import json, os, sys
proj, name, desc, path = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    data = {"projects": []}
items = data.setdefault("projects", [])
cur = next((p for p in items if p.get("id") == proj), None)
if cur is None:
    items.append({"id": proj, "name": name or proj, "description": desc or "", "order": len(items) + 1})
    action = "新增"
else:
    if name:
        cur["name"] = name
    if desc:
        cur["description"] = desc
    action = "更新"
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
    f.write("\n")
print(f"✓ 项目注册表{action}: {proj}")
PY

echo
echo "完成。打开管理台即可看到 $PROJECT $VERSION 并生成限时下载链接。"

# -*- coding: utf-8 -*-
"""
deliver-admin — 自托管项目发布管理台（多项目 / 独立版本线 / 限时签名下载）

监听 0.0.0.0:$PORT（默认 8992），对外只通过 nginx gateway 反代暴露。

存储布局：
    <DELIVER_DIR>/<project>/<version>/<component>.zip   ← 项目化布局（推荐）
    <DELIVER_DIR>/<version>/<component>.zip             ← 旧平铺布局（仅兼容老链接，不在 UI 展示）
    <DELIVER_DIR>/<version>.zip                         ← 旧平铺单文件（仅兼容老链接）

版本目录内放任意单个 .md 即作为「更新说明」展示，优先取 notes.md。

API：
    GET  /api/projects                            全部项目 + 各自版本树
    GET  /api/versions[?project=<id>]             无参=旧布局平铺列表（兼容）；带参=某项目版本列表
    POST /api/share {project?, version, component, expire_days}  → 限时签名下载链接
    GET  /api/health                              健康检查（免鉴权）

鉴权：请求头 X-Admin-Token == 环境变量 ADMIN_TOKEN（常量时间比较）。
签名：hmac_sha256(AUTH_SECRET, "<path>|<exp>")，与 download_auth.py 完全一致。
"""
import hashlib
import hmac
import json
import os
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

AUTH_SECRET = os.environ.get("AUTH_SECRET", "").encode()
ADMIN_TOKEN = os.environ.get("ADMIN_TOKEN", "")
PORT = int(os.environ.get("PORT", "8992"))
DELIVER_DIR = os.environ.get("DELIVER_DIR", "/data/deliver")
PROJECTS_JSON = os.environ.get("PROJECTS_JSON", "/data/config/projects.json")

_ADMIN_HTML_CANDIDATES = ["/app/admin.html", "/data/config/admin.html"]
ADMIN_HTML = os.environ.get(
    "ADMIN_HTML",
    next((p for p in _ADMIN_HTML_CANDIDATES if os.path.exists(p)), _ADMIN_HTML_CANDIDATES[0]),
)

# 项目/版本命名约束（防路径注入；项目段不允许点号）
RE_PROJECT = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]*$")
RE_VERSION = re.compile(r"^v?\d+\.\d+\.\d+$")

MIN_TOKEN_LEN = 16
MIN_SECRET_LEN = 32


def require_config():
    """启动自检：凭据缺失或过短直接退出，避免半残状态上线。"""
    problems = []
    if not ADMIN_TOKEN:
        problems.append("ADMIN_TOKEN 未设置")
    elif len(ADMIN_TOKEN) < MIN_TOKEN_LEN:
        problems.append(f"ADMIN_TOKEN 长度 {len(ADMIN_TOKEN)} < {MIN_TOKEN_LEN}（太弱）")
    if not AUTH_SECRET:
        problems.append("AUTH_SECRET 未设置")
    elif len(AUTH_SECRET) < MIN_SECRET_LEN:
        problems.append(f"AUTH_SECRET 长度 {len(AUTH_SECRET)} < {MIN_SECRET_LEN}（太弱）")
    if problems:
        sys.stderr.write("FATAL: 配置不完整，拒绝启动：\n")
        for p in problems:
            sys.stderr.write(f"  - {p}\n")
        sys.stderr.write("提示：执行 scripts/init-secrets.sh 生成 .env\n")
        sys.exit(1)


def load_admin_html():
    try:
        with open(ADMIN_HTML, "r", encoding="utf-8") as f:
            return f.read()
    except Exception:
        return "<h1>admin.html not found</h1>"


def sig_for(path, exp):
    msg = f"{path}|{exp}".encode()
    return hmac.new(AUTH_SECRET, msg, hashlib.sha256).hexdigest()


def _human(n):
    for unit in ["B", "KB", "MB", "GB"]:
        if n < 1024:
            return f"{n:.1f} {unit}" if unit != "B" else f"{n} B"
        n /= 1024
    return f"{n:.1f} TB"


def _ver_key(name):
    """版本号数值排序键：v1.10.0 > v1.9.0（字符串序会排反）。"""
    m = re.match(r"^v?(\d+)\.(\d+)\.(\d+)$", name)
    if not m:
        return (0, 0, 0, name)
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)), "")


def _read_notes(vdir):
    """版本目录内的更新说明：优先 notes.md，其次任意单个 .md。返回 (文本, 文件名)。"""
    if not os.path.isdir(vdir):
        return "", ""
    try:
        names = sorted(f for f in os.listdir(vdir) if f.lower().endswith(".md"))
    except OSError:
        return "", ""
    if not names:
        return "", ""
    pick = "notes.md" if "notes.md" in names else names[0]
    try:
        with open(os.path.join(vdir, pick), encoding="utf-8") as fh:
            return fh.read()[:5000], pick
    except Exception:
        return "", pick


def _scan_components(vdir):
    comps = []
    try:
        entries = sorted(os.listdir(vdir))
    except OSError:
        return comps
    for f in entries:
        if not f.lower().endswith(".zip"):
            continue
        fp = os.path.join(vdir, f)
        if not os.path.isfile(fp):
            continue
        try:
            sz = os.path.getsize(fp)
        except OSError:
            continue
        comps.append({"file": f, "size": sz, "size_h": _human(sz)})
    return comps


def scan_versions(root):
    """扫描 root 下的版本目录（vX.Y.Z），返回版本+组件列表（新→旧）。"""
    out = []
    if not os.path.isdir(root):
        return out
    try:
        names = os.listdir(root)
    except OSError:
        return out
    for name in names:
        full = os.path.join(root, name)
        if not (os.path.isdir(full) and RE_VERSION.match(name)):
            continue
        notes, notes_file = _read_notes(full)
        out.append({
            "version": name,
            "components": _scan_components(full),
            "created": int(os.path.getmtime(full)),
            "notes": notes,
            "notes_file": notes_file,
        })
    out.sort(key=lambda v: _ver_key(v["version"]), reverse=True)
    return out


def load_registry():
    """projects.json → {id: {name, description, order}}（可缺省：目录名兜底）。"""
    try:
        with open(PROJECTS_JSON, encoding="utf-8") as f:
            data = json.load(f)
        return {p["id"]: p for p in data.get("projects", []) if p.get("id")}
    except Exception:
        return {}


def scan_projects():
    """项目 = 含至少一个版本目录的一级子目录。无版本目录的子目录（如公开内容源）自动跳过。"""
    reg = load_registry()
    projects = []
    if not os.path.isdir(DELIVER_DIR):
        return projects
    try:
        names = sorted(os.listdir(DELIVER_DIR))
    except OSError:
        return projects
    for name in names:
        full = os.path.join(DELIVER_DIR, name)
        if name.startswith(".") or not RE_PROJECT.match(name) or not os.path.isdir(full):
            continue
        versions = scan_versions(full)
        if not versions:
            continue
        meta = reg.get(name, {})
        projects.append({
            "id": name,
            "name": meta.get("name") or name,
            "description": meta.get("description") or "",
            "order": int(meta.get("order") or 99),
            "versions": versions,
            "version_count": len(versions),
            "latest": versions[0]["version"],
            "updated": max(v["created"] for v in versions),
        })
    projects.sort(key=lambda p: (p["order"], p["id"]))
    return projects


def list_legacy_versions():
    """旧布局（根目录 vX.Y.Z）平铺列表 — 兼容旧客户端/书签，不在新 UI 中展示。"""
    out = []
    if not os.path.isdir(DELIVER_DIR):
        return out
    try:
        names = os.listdir(DELIVER_DIR)
    except OSError:
        return out
    for name in names:
        full = os.path.join(DELIVER_DIR, name)
        if not (os.path.isdir(full) and RE_VERSION.match(name)):
            continue
        notes, _ = _read_notes(full)
        out.append({
            "version": name,
            "components": _scan_components(full),
            "created": int(os.path.getmtime(full)),
            "notes": notes,
        })
    out.sort(key=lambda v: _ver_key(v["version"]), reverse=True)
    return out


class Handler(BaseHTTPRequestHandler):
    server_version = "deliver-hub"

    def _json(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def _deny(self):
        self._json(401, {"error": "unauthorized"})

    def _authed(self):
        given = self.headers.get("X-Admin-Token") or ""
        return bool(ADMIN_TOKEN) and hmac.compare_digest(given, ADMIN_TOKEN)

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET,POST,OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type,X-Admin-Token")
        self.end_headers()

    def _html(self, content):
        body = content.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)

        # 健康检查免鉴权：供 docker healthcheck / 监控探活使用
        if parsed.path == "/api/health":
            return self._json(200, {"ok": True, "service": "deliver-admin"})

        if parsed.path in ("/", "/admin", "/admin/", "/index.html"):
            return self._html(load_admin_html())

        if not self._authed():
            return self._deny()

        if parsed.path == "/api/projects":
            return self._json(200, {"ok": True, "projects": scan_projects()})

        if parsed.path == "/api/versions":
            qs = parse_qs(parsed.query)
            project = (qs.get("project") or [""])[0].strip()
            if project:
                if not RE_PROJECT.match(project):
                    return self._json(400, {"error": "bad project"})
                pdir = os.path.join(DELIVER_DIR, project)
                if not os.path.isdir(pdir):
                    return self._json(404, {"error": "project not found"})
                return self._json(200, {"ok": True, "project": project, "versions": scan_versions(pdir)})
            return self._json(200, {"ok": True, "versions": list_legacy_versions()})

        self._json(404, {"error": "not found"})

    def do_POST(self):
        if not self._authed():
            return self._deny()
        parsed = urlparse(self.path)
        if parsed.path != "/api/share":
            return self._json(404, {"error": "not found"})
        try:
            ln = int(self.headers.get("Content-Length", "0"))
            if ln > 16384:  # 请求体上限，防内存滥用
                return self._json(413, {"error": "payload too large"})
            body = json.loads(self.rfile.read(ln) or b"{}")
        except Exception:
            return self._json(400, {"error": "bad json"})

        project = str(body.get("project") or "").strip()
        version = str(body.get("version") or "").strip()
        component = str(body.get("component") or "").strip()
        try:
            expire_days = int(body.get("expire_days", 7))
        except Exception:
            return self._json(400, {"error": "expire_days invalid"})
        if expire_days <= 0 or expire_days > 3650:
            return self._json(400, {"error": "expire_days invalid"})
        if not RE_VERSION.match(version):
            return self._json(404, {"error": "version not found"})

        comp = os.path.basename(component)  # 防路径穿越
        if not comp.lower().endswith(".zip"):
            return self._json(404, {"error": "component not found"})

        if project:
            if not RE_PROJECT.match(project):
                return self._json(400, {"error": "bad project"})
            vdir = os.path.join(DELIVER_DIR, project, version)
            rel = f"/{project}/{version}/{comp}"
        else:
            # 旧布局兼容（仅历史链接场景）
            vdir = os.path.join(DELIVER_DIR, version)
            rel = f"/{version}/{comp}"

        if not os.path.isdir(vdir):
            return self._json(404, {"error": "version not found"})
        cpath = os.path.join(vdir, comp)
        if not os.path.isfile(cpath):
            return self._json(404, {"error": "component not found"})

        exp = int(time.time()) + expire_days * 86400
        sig = sig_for(rel, exp)
        return self._json(200, {
            "ok": True,
            "project": project or None,
            "path": rel,
            "exp": exp,
            "expire_days": expire_days,
            "sig": sig,
            "url": f"{rel}?exp={exp}&sig={sig}",
        })

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    require_config()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    sys.stderr.write(f"deliver-admin listening on 0.0.0.0:{PORT} (DELIVER_DIR={DELIVER_DIR})\n")
    srv.serve_forever()

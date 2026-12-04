# -*- coding: utf-8 -*-
"""
download-auth — 版本下载的限时签名校验 sidecar

监听 $AUTH_BIND:$AUTH_PORT（默认 0.0.0.0:8991），只由 nginx 的 auth_request 内部调用，
不对外暴露。

签名格式：
    <path>?exp=<unix>&sig=<hex>
    sig = hmac_sha256(AUTH_SECRET, path + "|" + exp) 的 hex

行为：
    - 请求必须带 Query: exp（unix 秒）和 sig（hex）
    - exp 未过期 且 sig 匹配 → 200（nginx 放行下载）
    - 否则 → 401（nginx 侧 error_page 统一转 404，对外不区分「没有」与「没权限」）

path 允许三种形态：
    /<project>/v<x.y.z>/<component>.zip   ← 项目化布局（推荐）
    /v<x.y.z>/<component>.zip             ← 旧子目录布局（老链接兼容）
    /v<x.y.z>.zip                         ← 旧平铺形态（兼容）
"""
import hashlib
import hmac
import os
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SECRET = os.environ.get("AUTH_SECRET", "").encode()
if not SECRET or len(SECRET) < 32:
    sys.stderr.write("FATAL: AUTH_SECRET 未设置或长度 < 32，拒绝启动\n")
    sys.stderr.write("提示：执行 scripts/init-secrets.sh 生成 .env\n")
    sys.exit(1)

# 项目段(可选) + 版本段 + 一个 zip 文件名；或旧平铺。防路径注入。
RE_PATH = re.compile(
    r"^/((?:[A-Za-z0-9][A-Za-z0-9_-]*/)?v[\w.-]+/[\w.-]+\.zip)$"
    r"|^/(v[\w.-]+\.zip)$"
)


def sig_of(path, exp):
    msg = f"{path}|{exp}".encode()
    return hmac.new(SECRET, msg, hashlib.sha256).hexdigest()


class Handler(BaseHTTPRequestHandler):
    server_version = "deliver-hub-auth"

    def _deny(self):
        self.send_response(401)
        self.send_header("Content-Type", "text/plain")
        self.end_headers()
        self.wfile.write(b"denied")

    def do_GET(self):
        self._check()

    def do_HEAD(self):
        self._check()

    def _check(self):
        path = self.path
        qidx = path.find("?")
        if qidx == -1:
            return self._deny()
        raw_path = path[:qidx]
        query = path[qidx + 1:]
        params = dict(kv.split("=", 1) for kv in query.split("&") if "=" in kv)

        # 归一化多余斜杠：nginx merge_slashes 会合并后命中下载 location，
        # 但 $request_uri 原样带着双斜杠送达本服务。
        if "//" in raw_path:
            while "//" in raw_path:
                raw_path = raw_path.replace("//", "/")

        m = RE_PATH.match(raw_path)
        if not m:
            return self._deny()
        norm_path = m.group(1) or m.group(2)
        if not norm_path:
            return self._deny()

        exp = params.get("exp")
        sig = params.get("sig")
        if not exp or not sig:
            return self._deny()
        try:
            exp_i = int(exp)
        except ValueError:
            return self._deny()

        if time.time() > exp_i + 5:  # 5 秒时差宽限
            return self._deny()

        expect = sig_of("/" + norm_path, exp)
        if not hmac.compare_digest(sig, expect):
            return self._deny()

        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.end_headers()
        self.wfile.write(b"ok")

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    port = int(os.environ.get("AUTH_PORT", "8991"))
    bind = os.environ.get("AUTH_BIND", "0.0.0.0")
    srv = ThreadingHTTPServer((bind, port), Handler)
    sys.stderr.write(f"download-auth listening on {bind}:{port}\n")
    srv.serve_forever()

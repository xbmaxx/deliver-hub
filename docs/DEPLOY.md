# 部署指南

## 通用前提

- Docker 20.10+ 与 Docker Compose v2（`docker compose version` 能跑）
- 一个存放发布包的目录（本仓库的 `data/`），磁盘按你的安装包体积估
- 对外的 8990 端口（可用 `PORT` 改）

## 一、通用 Linux（Ubuntu / Debian / 群晖 SSH / 任意 VPS）

```bash
sudo apt-get update && sudo apt-get install -y docker.io docker-compose-plugin   # Debian 系示例
git clone <this-repo> /opt/deliver-hub && cd /opt/deliver-hub
./scripts/init-secrets.sh
docker compose up -d --build
docker compose ps
```

开机自启：四个 service 都是 `restart: unless-stopped`，docker 服务本身 enable 即可。

### 没有 docker compose 插件怎么办

很多 NAS 出厂只带 Docker 20.10 原生包，`docker compose` 直接报 `'compose' is not a docker command`。两条出路：

**出路一（推荐）：用纯 docker run 脚本，不需要 compose。**

```bash
./scripts/init-secrets.sh
./scripts/run-standalone.sh
```

它会自己建 `deliver-hub-net` 网络、构建镜像、按顺序起 admin → auth → gateway（gateway 启动时 nginx 要能解析上游，所以脚本会等后端健康再起它），并给容器打上 `admin` / `auth` 网络别名，与 compose 版共用同一份 nginx 配置。停止用 `./scripts/run-standalone.sh down`。

**出路二：手动装 compose 插件。**

```bash
sudo mkdir -p /usr/local/lib/docker/cli-plugins
sudo curl -fSL https://github.com/docker/compose/releases/latest/download/docker-compose-linux-x86_64 \
     -o /usr/local/lib/docker/cli-plugins/docker-compose
sudo chmod +x /usr/local/lib/docker/cli-plugins/docker-compose
docker compose version
```

ARM 机型把 `linux-x86_64` 换成 `linux-aarch64`。装完路径一照样能用。

## 二、绿联 NAS（UGOS）

1. 在 NAS 的「文件管理」里建目录，例如 `/volume1/docker/deliver-hub`，把这个仓库的**除 `data/` 以外**的内容传上去（或 SSH 里 `git clone`）。
2. 通过 SSH 进 NAS，`cd` 到该目录，执行 `./scripts/init-secrets.sh`。
3. `docker compose up -d --build`。
4. 绿联的 Docker 面板会列出 `deliver-hub-*` 三个容器，可在面板里查看日志和开关。

注意：

- 绿联部分机型的 Docker 数据目录归 `root`，若 `./data` 报权限错，`sudo chown -R $(id -u):$(id -g) data`。
- 容器内是 `linux/amd64` 或 `linux/arm64` 都能跑（纯 Python 标准库 + 官方 alpine 基础镜像）。

## 三、群晖 DSM（Container Manager）

1. DSM 里先建共享目录 `docker/deliver-hub`，用 File Station 上传仓库文件。
2. SSH 进 DSM，`cd /volume1/docker/deliver-hub`，`./scripts/init-secrets.sh`。
3. `sudo docker compose up -d --build`（群晖的 docker 需要 sudo）。
4. 如果 8990 被占用，改 `.env` 里 `PORT=8991x` 后 `docker compose up -d`。

## 四、更新到新版本

```bash
git pull
docker compose up -d --build
```

数据在 `data/`，重建容器不影响发布包与项目注册表。

## 五、迁移

把 `data/` 目录和 `.env` 一起拷到新机器，起容器即可。`.env` 决定签名密钥，换了密钥旧链接全部失效。

## 六、反向代理（推荐长期方案）

Nginx：

```nginx
server {
    listen 443 ssl http2;
    server_name release.example.com;

    ssl_certificate     /etc/letsencrypt/live/release.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/release.example.com/privkey.pem;

    client_max_body_size 1m;

    location / {
        proxy_pass http://127.0.0.1:8990;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_read_timeout 300s;   # 大包下载不要中途掐断
    }
}
```

Caddy 更省事：

```
release.example.com {
    reverse_proxy 127.0.0.1:8990
}
```

## 七、排查

| 现象 | 检查 |
|---|---|
| 页面 502 | `docker compose ps`，`docker compose logs admin` |
| 页面能开但登录失败 | `.env` 的 `ADMIN_TOKEN` 是否和输入的一致；改后需 `docker compose up -d` 重建 |
| 下载 404 | 链接是否带 `exp`/`sig`、是否过期；`AUTH_SECRET` 是否改过 |
| 下载 403/405 | 用了非 GET/HEAD 方法 |
| 版本不显示 | 目录名必须匹配 `vX.Y.Z`；文件必须 `.zip` |
| 容器起不来，日志说凭据太短 | 重新 `./scripts/init-secrets.sh --force` |

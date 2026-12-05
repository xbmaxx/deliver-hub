# deliver-hub · 自托管项目发布管理台

把「发版本给客户 / 发给测试同学」这件事从网盘和微信传输助手搬回自己的机器。

一套 Docker Compose 起三个容器，得到一个和 GitHub Releases 体验相近、但完全跑在你自己 NAS 上的发布后台：**多项目 → 多版本 → 多个组件包 → 一条限时签名下载链接**。别人拿到链接，在有效期内能下，过期作废；链接换不了路径，猜不到别的版本。

```
                 ┌──────────────────────────────┐
   浏览器 ──────►│  gateway (nginx :8990)        │
                 │   /            → 管理台页面   │
                 │   /api/*       → admin:8992  │
                 │   /<proj>/v1.2.0/x.zip + 签名 │
                 └──────────┬───────────────────┘
                            │ auth_request
                 ┌──────────▼──────────┐   ┌──────────────────┐
                 │ auth   :8991        │   │ admin  :8992     │
                 │ 校验 exp + HMAC     │   │ 项目/版本 API     │
                 └─────────────────────┘   │ 生成签名链接      │
                                           └──────────────────┘
                            ▼
                 ./data/deliver/<project>/<version>/*.zip
```

## 它解决什么

- **发布包不该躺在网盘里。** 谁下载过、哪个版本，网盘给不了你要的秩序。
- **下载链接不该永久有效。** 给客户发的包，一周后自动失效，比手动删文件可靠。
- **不需要 Git 服务。** 这不是代码仓库托管，只是构建产物/安装包的分发台。源码留你自己仓库里，这里只管 delivery。
- **一个后台管所有项目。** 每个项目独立版本线，互不干扰。

## 把这个仓库交给你的 Agent（推荐用法）

把仓库地址发给你的 Hermes / Claude Code 等编码 Agent，附一句：

> 按 README 部署这套发布管理台：先跑 `scripts/init-secrets.sh`，有 docker compose 就 `docker compose up -d --build`，没有就 `scripts/run-standalone.sh`。起好后告诉我访问地址和管理口令，并跑一遍 `tests/smoke.sh` 验证。

Agent 会自己看目录、挑部署路径、处理权限和端口冲突。`docs/DEPLOY.md` 里已经写明了绿联 / 群晖 / 通用 Linux 的差异和排查表，够它自己判断。

## 快速开始

要求：装了 Docker 的 Linux / macOS / 群晖 / 绿联等。**Docker Compose 不是必需**——没装就用第二条路径。

### A. 有 Docker Compose（推荐）

```bash
git clone <this-repo> deliver-hub && cd deliver-hub

# 1) 生成管理口令与签名密钥（写入 .env，权限 600）
./scripts/init-secrets.sh

# 2) 起服务
docker compose up -d --build

# 3) 打开 http://<你的机器IP>:8990/ ，输入上一步打印的管理口令
```

### B. 没有 Docker Compose（多数国产 NAS 的原生 Docker 属于这种）

```bash
git clone <this-repo> deliver-hub && cd deliver-hub

./scripts/init-secrets.sh
./scripts/run-standalone.sh          # 纯 docker run，自动建网络与三个容器
# 停止：./scripts/run-standalone.sh down
```

两条路径起的是同一套东西，共用同一份 `nginx/nginx.conf` 和 `data/`。

三分钟就有后台了。第一次进去是示例项目，发布一个真版本就会替换掉：

```bash
./scripts/publish.sh mobile-app v1.0.0 ./build/app-release.zip \
    --notes ./CHANGELOG.md --name "移动端" --desc "iOS / Android 安装包"
```

回到页面刷新，项目卡片出现，点「分享」→ 选有效期（1/7/30/365 天）→ 复制链接发人。

## 发布目录布局

```
data/
├── config/
│   └── projects.json          # 项目显示名/描述/排序（publish.sh 自动维护）
└── deliver/
    ├── mobile-app/
    │   ├── v1.0.0/
    │   │   ├── app-release.zip
    │   │   └── notes.md       # 版本更新说明（页面里折叠展示）
    │   └── v0.9.0/
    │       └── app-beta.zip
    ├── web-app/
    │   └── v2.1.0/dist.zip
    └── public/                # 可选：公开只读文件（版本检查 JSON、公告）
```

规则很简单：**一级目录是项目，二级目录是 `vX.Y.Z` 版本，版本目录里的 `.zip` 就是可下载组件**。手工往这些目录里放文件也能被扫到，`publish.sh` 只是把「建目录 + 拷贝 + 写说明 + 登记项目」这套动作变成一条命令。

## 签名下载是怎么生效的

1. 管理台点「分享」，后端用 `AUTH_SECRET` 算 `sig = HMAC-SHA256(path + "|" + exp)`，返回 `/<project>/<version>/<file>.zip?exp=<ts>&sig=<hex>`。
2. nginx 命中 zip 的 location，`auth_request` 把原始 URI 转给 auth sidecar。
3. sidecar 用同一个密钥重算签名、比对时间戳：通过放行，不通过返回 401。
4. nginx 把任何失败统一转成 **404** —— 外部无法分辨「文件不存在」和「签名不对」，不会漏出目录结构。

密钥只存在于 `.env` 和容器环境变量里，不进镜像、不进 git。

## 公网暴露（三选一）

| 方式 | 适合 | 做法 |
|---|---|---|
| 只在内网 | 公司/家庭内部分发 | 什么都不用做，直接访问 `IP:8990` |
| 已有域名 + 反代 | 长期使用（推荐） | 用 Nginx Proxy Manager / Caddy 反代到 `127.0.0.1:8990`，套 HTTPS |
| Cloudflare Quick Tunnel | 临时给外部客户看 | `./scripts/tunnel.sh`，域名每次重启会变 |

Named Tunnel（固定域名）请参考 Cloudflare 官方文档，把 `cloudflared` 指向 `http://gateway:80` 即可。

## 配置项

| 变量 | 默认 | 说明 |
|---|---|---|
| `PORT` | `8990` | gateway 对外端口 |
| `ADMIN_TOKEN` | 无（必填） | 管理台登录口令，≥16 位 |
| `AUTH_SECRET` | 无（必填） | 下载签名密钥，≥32 位 |
| `TZ` | `Asia/Shanghai` | 容器时区 |

缺失或过短时，admin 与 auth 容器会**拒绝启动并打印原因**，不会半残上线。

## API

鉴权头统一为 `X-Admin-Token`。

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/projects` | 全部项目 + 版本树（管理台一次拉全） |
| GET | `/api/versions?project=<id>` | 单个项目版本列表；不带 project 返回旧平铺布局（兼容） |
| POST | `/api/share` | `{project, version, component, expire_days}` → `{path, exp, sig, url}` |
| GET | `/api/health` | 探活，免鉴权 |

## 项目结构

```
app/            admin 与 auth 两个服务的源码 + 管理台页面（纯标准库，无第三方依赖）
nginx/          gateway 配置（反代 + auth_request 签名校验）
scripts/        初始化凭据 / 发布版本 / 无 compose 部署 / 临时隧道
tests/smoke.sh  冒烟测试：起两个 Python 服务验证鉴权与签名链路，不依赖 docker
config/         示例项目注册表
data/           运行时数据（git 忽略）：projects.json + 发布包
docs/           部署与安全说明
```

## 常见问题

**管理台打不开 / 502。** `docker compose ps` 看 admin 与 auth 是否 `Up`；`docker compose logs admin` 通常是凭据没配。

**下载 404，但文件明明在。** 链接必须带 `exp` 与 `sig` 且未过期。签名与 `AUTH_SECRET` 绑定，改过密钥后旧链接全部失效（这是预期行为）。

**NAS 上路径权限报错。** 群晖/绿联的 Docker 目录常需要 root；`./data` 归运行 docker 的用户所有即可，非 root 容器用户为 uid 10001，只需读权限，publish 由宿主机执行。

**能不能只放一个 zip 不给版本号？** 不建议。版本号是排序、更新说明和链接有效期的锚点。

## 安全说明

详见 [docs/SECURITY.md](docs/SECURITY.md)。一句话：管理口令走明文 HTTP，**公网部署必须套 HTTPS**，且口令要当密码对待（`.env` 权限 600，别提交）。

## 部署细节

三种环境的逐步说明见 [docs/DEPLOY.md](docs/DEPLOY.md)。

## License

Apache-2.0 © deliver-hub contributors

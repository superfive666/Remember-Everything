# Remember-Everything

一条命令，在一台 Linux 服务器上部署好 [Hindsight](https://github.com/vectorize-io/hindsight)（AI Agent 记忆系统）+ PostgreSQL/pgvector + 自动 HTTPS 的“一体机”。

- 自动适配 **Ubuntu / Debian 系** 与 **RHEL / Rocky / AlmaLinux / CentOS Stream 系**
- 入口脚本逐项提问：域名、TLS、API Key、大模型、数据库、备份
- 底层用 Ansible 执行，可重复运行：改配置、升级版本都是重新执行同一条命令

## 快速开始

```bash
git clone https://github.com/superfive666/Remember-Everything.git
cd Remember-Everything
sudo ./install.sh
```

按提示回答问题，确认后自动完成部署。结束时会打印访问地址、API Key 和界面访问密钥。

### 机器要求

| 项目 | 要求 |
|---|---|
| 系统 | Ubuntu 22.04 / 24.04，RHEL 系 8 / 9（x86_64 或 aarch64） |
| 内存 | 建议 4 GB 以上（Hindsight 在本机运行向量与重排模型） |
| 磁盘 | 建议 10 GB 以上（镜像约 5 GB，另加数据库数据） |
| 网络 | 能访问 Docker Hub、`images.hindsight.ai`、`download.docker.com` 和大模型接口 |
| 权限 | root 或 sudo |

## 安装时会问什么

| 步骤 | 问题 | 说明 |
|---|---|---|
| 1 | 有没有域名 | 有就填域名；没有就用 IP 访问 |
| 1 | 要不要 TLS | 有域名：Let's Encrypt 自动证书（推荐）/ 自带证书 / 自签 / 不要。无域名：不要 / 自签 / 自带证书 |
| 2 | 要不要 API Key | 开启后 API 需要 `Authorization: Bearer <key>`，管理界面需要访问密钥。可自动生成或手动输入 |
| 3 | 大模型 | OpenAI、Anthropic、Gemini、Groq、DeepSeek、Ollama、任意 OpenAI 兼容接口，或手填 provider |
| 4 | 数据库 | 内置 PostgreSQL + pgvector（密码自动生成），或连接已有的外部 PostgreSQL |
| 5 | 其他 | 安装目录、Hindsight 版本、每日备份、防火墙放行 |

答案保存在仓库根目录的 `config.yml`（权限 600，已加入 `.gitignore`）。

## 无人值守安装

```bash
cp config.example.yml config.yml   # 填写 llm_api_key 等字段
sudo ./install.sh -y
```

其他用法：

```bash
sudo ./install.sh --config /path/to/my.yml -y   # 指定配置文件
sudo ./install.sh --config-only                 # 只问答、生成配置，不部署
sudo ./install.sh -y -- -v                      # “--” 之后的参数传给 ansible-playbook
```

## 部署后的结构

```
                  ┌──────────────────────── 服务器 ────────────────────────┐
 用户 / Agent ───▶│ Caddy :80/:443 ──/v1/* /mcp/* /health──▶ Hindsight API │
                  │   （TLS 终结）  ──其余路径────────────────▶ Hindsight UI  │
                  │                                   │                     │
                  │                                   ▼                     │
                  │                         PostgreSQL + pgvector           │
                  └─────────────────────────────────────────────────────────┘
```

- 对外只开放 Caddy 的端口；Hindsight 的 8888 / 9999 只监听 `127.0.0.1`，数据库不对外。
- 鉴权使用 Hindsight 原生机制（`ApiKeyTenantExtension` 与 `HINDSIGHT_CP_ACCESS_KEY`）。

安装目录（默认 `/opt/hindsight`）：

| 路径 | 内容 |
|---|---|
| `docker-compose.yml` | 服务编排（由安装器生成，勿手改） |
| `hindsight.env` / `db.env` | 环境变量（由安装器生成，勿手改） |
| `extra.env` | 你自己追加的 `HINDSIGHT_*` 配置，安装器不会覆盖 |
| `caddy/Caddyfile` | 反向代理配置 |
| `data/postgres` | 数据库数据 |
| `data/caddy` | 证书 |
| `backups/` | 每日数据库备份 |
| `bin/backup.sh`、`bin/restore.sh` | 手动备份与恢复 |

## 日常运维

在安装目录下执行：

```bash
docker compose ps                    # 状态
docker compose logs -f hindsight     # 日志
docker compose restart               # 重启
sudo bin/backup.sh                   # 立即备份
sudo bin/restore.sh backups/hindsight-XXXX.sql.gz   # 恢复（会覆盖现有数据）
```

| 需求 | 做法 |
|---|---|
| 修改配置 | 重新执行 `sudo ./install.sh`，现有值会作为默认值 |
| 升级 Hindsight | 重新执行并填写新版本号；或改 `config.yml` 的 `hindsight_version` 后 `sudo ./install.sh -y` |
| 追加 Hindsight 配置 | 编辑安装目录下的 `extra.env`，然后 `docker compose up -d` |
| 卸载（保留数据） | `sudo ./uninstall.sh` |
| 彻底卸载（删除数据） | `sudo ./uninstall.sh --purge` |

## 调用示例

```bash
curl https://memory.example.com/health

curl -X POST https://memory.example.com/v1/default/banks/my-bank/memories \
  -H "Authorization: Bearer <API Key>" -H "Content-Type: application/json" \
  -d '{"items":[{"content":"Alice 在 Google 做软件工程师"}]}'
```

SDK 与完整 API 见 [Hindsight 文档](https://hindsight.ai/oss/developer/installation)。MCP 地址为 `https://<地址>/mcp/<bank_id>/`。

## 注意事项

- **Let's Encrypt** 要求域名已解析到本机，且 80、443 端口公网可达。安装器会检查解析并给出警告，但不会阻止安装。
- **数据库密码**只在首次初始化时生效，之后改 `config.yml` 里的 `db_password` 不会修改数据库里的密码。
- **PostgreSQL 大版本**默认是 18。跨大版本升级需要先备份再恢复，不能只改镜像标签。
- **防火墙**：只在 ufw / firewalld 已经启用时放行端口，安装器不会主动启用防火墙。云厂商的安全组需要你自己放行。
- **已有 Docker** 的机器不会被重装；RHEL 系上若装有 podman-docker，会被 Docker CE 替换。
- **Ollama** 不由本项目安装。本机的 Ollama 请监听 `0.0.0.0`，地址填 `http://host.docker.internal:11434/v1`。

## 仓库结构

```
install.sh              入口：识别系统 → 问答 → 安装 Ansible → 部署
uninstall.sh            卸载
config.example.yml      配置样例与字段说明
scripts/lib/            入口脚本的函数库（系统识别、预检、问答向导）
ansible/site.yml        主 playbook
ansible/group_vars/     全部变量的默认值
ansible/roles/common    校验配置、基础包、目录
ansible/roles/docker    安装 Docker（按系统分 Debian.yml / RedHat.yml）
ansible/roles/firewall  ufw / firewalld 放行
ansible/roles/stack     Compose、环境变量、Caddy 配置，启动并等待健康
ansible/roles/backup    备份脚本与 systemd 定时器
```

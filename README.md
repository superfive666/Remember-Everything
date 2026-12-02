# Remember-Everything

一条命令，在一台 Linux 服务器上部署好 [Hindsight](https://github.com/vectorize-io/hindsight)（AI Agent 记忆系统 / 知识库）一体机：

- **Hindsight** API 与管理界面
- **PostgreSQL**，自带 **pgvector**（向量）与 **Apache AGE**（图）两个插件
- **nginx** 对外，界面和 API 可以用两个子域名，证书自动申请与续期
- 独立**数据盘**的分区、格式化、挂载
- 出站**代理**（apt / yum、Docker、pip、npm、Hindsight 自身）
- **私有镜像仓库**或离线镜像包
- 每日**备份**、上传 **S3**、AES-256 加密的**一键迁移包**、从备份恢复

自动适配 **Ubuntu / Debian 系** 与 **RHEL / Rocky / AlmaLinux / CentOS Stream 系**。底层用 Ansible 执行，可重复运行。

## 快速开始

```bash
git clone https://github.com/superfive666/Remember-Everything.git
cd Remember-Everything
sudo ./install.sh
```

配置有几种给法，任选其一：

| 方式 | 命令 | 适合 |
|---|---|---|
| 问答 | `sudo ./install.sh` | 首次安装。只问关键项，其余取默认值 |
| 配置文件 | `sudo ./install.sh --init-config`，编辑 `config.yml`，再 `sudo ./install.sh -y` | 批量部署、需要调高级参数 |
| 两者结合 | 先问答，再编辑 `config.yml`，重新执行 | 大多数情况 |
| 命令行参数 | `sudo ./install.sh -y --set 键=值 …` | 脚本、AI 助手等自动化场景，见下文 |

`config.yml` 是**唯一的配置文件**，列出全部可配置参数，每项标有 `[必填]`、`[按需]` 或 `[可选]`。字段说明见 [config.example.yml](config.example.yml)。它含密钥，权限为 600，已加入 `.gitignore`。

### 机器要求

| 项目 | 要求 |
|---|---|
| 系统 | Ubuntu 22.04 / 24.04，RHEL 系 8 / 9（x86_64 或 aarch64），有 systemd |
| 预装软件 | 不需要。只要有 bash 和系统自带的包管理器，Python、Ansible、curl、gpg 等都由 `install.sh` 自动安装 |
| 内存 | 建议 4 GB 以上（Hindsight 在本机运行向量与重排模型） |
| 磁盘 | 系统盘 20 GB 以上；建议另挂一块数据盘放数据库与备份 |
| 网络 | 能直接或通过代理访问软件源、镜像仓库和大模型接口；或使用私有仓库 / 离线镜像包 |
| 权限 | root 或 sudo |

## 给 AI 助手 / 自动化工具的部署指南

这一节是写给代替用户执行部署的 AI 助手或脚本的，按顺序执行即可。所有步骤都不需要交互。

### 第 1 步：向用户确认这些信息

| 要问的问题 | 对应配置项 | 说明 |
|---|---|---|
| 用哪种方式部署？ | `deploy_mode` | `compose`（默认推荐）、`native`、`k8s` |
| 用哪家大模型？API Key 是什么？ | `llm_provider`、`llm_api_key` | **必填**。自建或兼容接口再问 `llm_base_url`、`llm_model` |
| 有没有域名？界面和 API 是否分开？ | `domain_ui`、`domain_api` | 没有域名都留空，自动用本机 IP |
| 要不要 HTTPS？ | `tls_mode` | 有域名且公网可达用 `letsencrypt`；否则 `none` 或 `selfsigned` |
| 要不要 API Key 鉴权？ | `auth_enabled` | 默认 `true`，密钥自动生成 |
| 有没有独立数据盘？ | `data_disk_device`、`data_mount_point` | 没有就留空。先用 `lsblk` 确认设备名 |
| 访问外网要不要代理？ | `http_proxy` | 不需要就留空 |
| 镜像从哪里来？ | `image_registry` 或 `images_archive` | 默认用官方公共仓库 |
| 要不要备份到 S3？ | `backup_s3_enabled` 及 `backup_s3_*` | 默认只做本地每日备份 |

用户没提到的项一律用默认值，不要猜。全部配置项及其默认值、必填标记见 [config.example.yml](config.example.yml)。

### 第 2 步：执行部署

在目标机器上，以 root 或 sudo 执行。只需要 bash、git 和系统包管理器，其余依赖由脚本自己安装。

```bash
git clone https://github.com/superfive666/Remember-Everything.git
cd Remember-Everything
sudo ./install.sh -y \
  --set deploy_mode=compose \
  --set llm_provider=openai \
  --set llm_api_key=sk-xxxx \
  --set domain_ui=ui.example.com \
  --set domain_api=api.example.com \
  --set tls_mode=letsencrypt
```

- 每个 `--set 键=值` 设置一个配置项并写入 `config.yml`；没有 `config.yml` 时会自动创建。
- 也可以先 `sudo ./install.sh --init-config` 生成 `config.yml`，编辑后执行 `sudo ./install.sh -y`。
- 首次部署要下载数 GB 内容，可能耗时 10 到 30 分钟，执行时不要设置过短的超时。
- 脚本可以重复执行。失败后修正原因再执行同一条命令即可，不需要先清理。

### 第 3 步：判断是否成功

| 检查 | 期望结果 |
|---|---|
| `install.sh` 的退出码 | `0`，且输出末尾有“部署完成” |
| `sudo hsctl status` | 数据库与 Hindsight 都在运行 |
| `curl -s http://127.0.0.1:8888/health`（`k8s` 方式改用下一行） | 返回 JSON，HTTP 200（开启鉴权时返回 401 也说明服务已启动） |
| `curl -sk <API 地址>/health` | 同上，说明 nginx 和证书也正常 |

部署完成后要告诉用户的内容都在输出末尾：管理界面地址、API 地址、API Key、界面访问密钥。之后也可以从 `config.yml` 的 `api_key`、`ui_access_key` 读取。

### 第 4 步：失败时怎么办

| 现象 | 原因与处理 |
|---|---|
| “基础软件包安装失败”或下载超时 | 机器访问不了软件源。问用户代理地址，加 `--set http_proxy=http://主机:端口` 重新执行 |
| “端口已被占用” | 用 `ss -ltnp` 查占用者，告诉用户；或用 `--set http_port=…` 等换端口 |
| “Let's Encrypt could not issue a certificate” | 域名没解析到本机或 80/443 不通。服务本身已在运行，让用户修好解析或安全组后重新执行 |
| 数据盘报 “neither blank nor a single ext4/xfs filesystem” | 盘上有其他内容。**不要自行擦盘**，把情况告诉用户，由用户决定 |
| “API 在 … 秒内没有通过健康检查” | 用 `sudo hsctl logs` 看日志，最常见的是大模型 Key 或地址不对、模型文件下载不下来 |
| 拉取镜像失败 | 配置 `http_proxy`、`docker_registry_mirrors`，或改用 `image_registry` / `images_archive` |

### 必须遵守的限制

- 不要执行 `wipefs`、`mkfs`、`parted`、`uninstall.sh --purge` 这类会删除数据的操作，除非用户明确要求。
- 不要修改已部署环境的 `pg_version`、`db_password`、`db_name`、`db_user`，这些只在首次初始化时生效。
- 不要手工编辑 `<install_dir>` 下的 `docker-compose.yml`、`hindsight.env` 和 `/etc/nginx/conf.d/hindsight.conf`，它们会在下次执行时被覆盖。要改配置就改 `config.yml` 后重新执行；要追加 Hindsight 环境变量就写到 `<install_dir>/extra.env`。
- `config.yml` 含密钥，不要把它的内容贴到日志、聊天记录或提交到版本库。

### 各种方式的验证状态

选择部署方式时请参考，未实测的方式第一次使用时更可能遇到问题：

| 场景 | 状态 |
|---|---|
| `compose` 方式，Ubuntu 22.04 / 24.04，从空白系统开始 | 已实测（数据库用 PostgreSQL 19 + pgvector） |
| nginx 双域名、自签证书、数据盘、备份、S3、快照加密与恢复 | 已实测 |
| 带 AGE 的 PostgreSQL 镜像构建、Let's Encrypt 签发 | 未实测 |
| `native` 方式、`k8s` 方式 | 未实测，仅通过语法与模板校验 |
| RedHat 系（RHEL / Rocky / Alma） | 未实测 |
| 真实 Hindsight 镜像的启动与鉴权 | 未实测，测试中用占位服务代替 |

## 三种部署方式

在问答第一步或 `deploy_mode` 里选择：

| `deploy_mode` | 说明 | PostgreSQL | Hindsight |
|---|---|---|---|
| `compose`（推荐） | Docker Compose | 容器：基于官方 `postgres:19` 镜像，用仓库里的 Dockerfile 加上 pgvector + AGE | Hindsight 官方镜像 |
| `native` | 单机裸装，systemd 管理；自动识别 Ubuntu/Debian 系（apt）或 RedHat 系（dnf/yum） | 直接安装 PostgreSQL 官方软件源的 PostgreSQL 19、pgvector、AGE 软件包 | `pip` 装 API，Node.js 跑界面 |
| `k8s` | 本机单节点 K3s + 官方 Helm chart | chart 内置的 StatefulSet | chart 的 api / control-plane |

三种方式下，对外入口都是本机 nginx，运维命令都是 `hsctl`。

`k8s` 方式要想带 AGE 图插件，需要一个可拉取的自定义 PostgreSQL 镜像：先用 `scripts/mirror-images.sh` 推到你的仓库并填写 `image_registry`，否则数据库使用只带 pgvector 的公共镜像。

### 只用 Docker Compose，不经过安装器

仓库里的 [docker/](docker/) 目录可以单独使用，适合只想把数据库和 Hindsight 跑起来、自己处理反向代理和证书的情况：

```bash
cd docker
cp .env.example .env          # 至少填 HINDSIGHT_API_LLM_API_KEY 和 POSTGRES_PASSWORD
docker compose up -d --build  # 首次会用 postgres/Dockerfile 构建带 pgvector + AGE 的数据库镜像
```

| 文件 | 作用 |
|---|---|
| `docker/docker-compose.yml` | 数据库与 Hindsight 两个服务 |
| `docker/.env.example` | 全部可调参数及说明 |
| `docker/postgres/Dockerfile` | 在官方 `postgres` 镜像上加装 pgvector 与 Apache AGE |

API 在 `127.0.0.1:8888`，界面在 `127.0.0.1:9999`。这种用法不包含 nginx、证书、数据盘、代理配置和 `hsctl` 备份；需要这些就用 `install.sh` 的 `compose` 方式，它会生成一份等价的 compose 文件到 `<install_dir>`。

## 域名与证书

| 情况 | 填法 | 结果 |
|---|---|---|
| 两个子域名 | `domain_ui: ui.example.com`、`domain_api: api.example.com` | 界面与 API 各一个站点；界面域名不暴露 API |
| 一个域名 | 只填 `domain_ui` | 同一域名，`/v1`、`/mcp`、`/health` 走 API，其余走界面 |
| 没有域名 | 都留空，用 `server_address`（IP） | 同上，按路径分流 |

`tls_mode`：

- `letsencrypt`：certbot 通过 nginx 自动申请，一张证书覆盖所有域名，定时自动续期并重载 nginx。要求域名已解析到本机、80/443 公网可达。
- `custom`：使用你提供的证书和私钥。
- `selfsigned`：生成自签证书。
- `none`：仅 HTTP。

## 数据盘

填写 `data_disk_device`（如 `/dev/sdb`）后，安装器按下面的规则处理，**绝不清除已有数据**：

| 磁盘状态 | 处理 |
|---|---|
| 完全空白 | 建 GPT 分区表和一个分区，格式化（`ext4` 或 `xfs`），按 UUID 写入 `/etc/fstab` 并挂载 |
| 已有一个 ext4 / xfs 文件系统 | 只挂载，不格式化（重装、迁移时数据保留） |
| 其他情况（多个分区、LVM、其他文件系统等） | 中止并提示，由你决定是否手工 `wipefs` |

挂载路径由 `data_mount_point` 指定（默认 `/data`），数据目录默认为 `<挂载路径>/hindsight`，可用 `data_dir` 改。数据盘已经自己挂好的话，留空 `data_disk_device`，只填 `data_dir` 即可。

## 代理、软件源与镜像来源

不能直连外网的机器，在 `config.yml` 第 7、8 节配置：

| 参数 | 作用 |
|---|---|
| `http_proxy` / `https_proxy` / `no_proxy` | 出站代理，自动配置给 apt、yum/dnf、Docker、K3s、pip、npm 和 Hindsight |
| `docker_registry_mirrors` | Docker Hub 加速地址 |
| `docker_repo_url`、`pgdg_apt_url`、`pgdg_yum_url`、`pip_index_url`、`npm_registry`、`node_dist_url`、`hf_endpoint` | 各软件源的镜像站 |
| `image_registry`（及 `registry_username` / `registry_password`） | 从你的私有仓库拉取全部镜像 |
| `images_archive` | 从离线镜像包导入，不联网拉取 |

把镜像放到你自己的仓库，或打成离线包（在一台能访问公网且有 Docker 的机器上执行）：

```bash
scripts/mirror-images.sh push registry.example.com/hindsight --version 1.3.0        # 推到私有仓库
scripts/mirror-images.sh save hindsight-images.tar.gz        --version 1.3.0        # 打离线包
# k8s 方式加 --k8s，会包含 hindsight-api 与 hindsight-control-plane 两个镜像
```

系统自带软件源（Ubuntu archive、RHEL BaseOS 等）的镜像站替换不在安装器范围内，请按发行版的常规方法配置，或直接使用代理。

## 备份、迁移与恢复

```bash
hsctl backup                 # 立即备份（按配置加密、上传 S3、清理过期备份）
hsctl export -o 快照名       # 一键打包快照：数据库 + 配置，用一次性口令 AES-256 加密
hsctl list                   # 列出本地与 S3 上的备份
hsctl verify  <来源>         # 解密并检查快照是否完整可用，不改动任何数据
hsctl decrypt <来源> -o 路径 # 把加密快照解密成明文文件
hsctl restore <来源>         # 解密并恢复，覆盖当前全部数据
```

`<来源>` 可以是本地文件（`.sql.gz`、`.sql.gz.gpg`、`.tar.gpg`）、`s3://<对象键>` 或 `s3://latest`。口令交互输入，或用环境变量 `HS_PASSPHRASE` 传入。

### 快照的备份、解密与恢复流程

```bash
# 1. 打包。提示输入两次口令，得到 snap.tar.gpg（内含 db.sql.gz、config.yml、extra.env、MANIFEST）
sudo hsctl export -o snap

# 2. 校验。确认口令正确、文件完整、数据库转储可用
sudo hsctl verify snap.tar.gpg

# 3a. 在本机恢复
sudo hsctl restore snap.tar.gpg

# 3b. 或者只解密出明文查看 / 手工处理
sudo hsctl decrypt snap.tar.gpg -o snap-plain

# 3c. 不依赖本工具，直接用 gpg 解密
gpg -d snap.tar.gpg | tar -xf -
```

恢复时依次执行：解密 → 校验转储完整 → 停止 Hindsight → 重建数据库并导入 → 启用插件 → 启动并等待健康检查通过。口令错误或文件损坏会在第一步中止，不会动现有数据。

| 功能 | 配置 |
|---|---|
| 每日自动备份 | `backup_enabled`、`backup_time`、`backup_retention_days` |
| 备份加密（AES-256） | `backup_passphrase` |
| 上传 S3 兼容存储 | `backup_s3_enabled` 及 `backup_s3_*`（AWS、MinIO、阿里云 OSS 等） |
| 安装时从备份恢复 | `restore_from`、`restore_passphrase`，或命令行 `--restore-from` |

迁移到新机器：

```bash
# 旧机器
sudo hsctl export -o hindsight-migrate        # 输入一次性口令，得到 hindsight-migrate.tar.gpg

# 新机器（把文件和本仓库拷过去）
sudo ./install.sh --restore-from hindsight-migrate.tar.gpg
```

新机器上会提示输入口令，取出原机器的配置作为默认值（域名、IP、数据盘等可在问答里改），部署完成后自动导入数据。每个备份只会自动恢复一次，重复执行 `install.sh` 不会覆盖新数据。

加密使用 GnuPG 对称加密（AES-256，口令经 SHA-512 迭代派生密钥），可以脱离本工具解密：`gpg -d 文件 > 输出`。口令丢失后无法恢复。使用外部数据库（`db_mode: external`）时不提供备份功能。

## 部署后的结构

```
                 ┌───────────────────────── 服务器 ─────────────────────────┐
 界面域名 ──────▶│ nginx :80/:443 ──────────────▶ Hindsight 界面 (127.0.0.1) │
 API 域名  ──────▶│  （证书、TLS）  ──────────────▶ Hindsight API  (127.0.0.1) │
                 │                                       │                   │
                 │                                       ▼                   │
                 │                      PostgreSQL + pgvector + AGE          │
                 │                      数据目录位于数据盘                     │
                 └───────────────────────────────────────────────────────────┘
```

- 对外只开放 nginx 的端口；Hindsight 与数据库只监听本机。
- 鉴权使用 Hindsight 原生机制：API 用 `Authorization: Bearer <api_key>`，界面用访问密钥。

| 路径 | 内容 |
|---|---|
| `<install_dir>/`（默认 `/opt/hindsight`） | Compose 文件或 venv、环境变量文件、`installer-config.yml` |
| `<install_dir>/extra.env` | 你自己追加的 `HINDSIGHT_*` 配置，安装器不会覆盖 |
| `<数据目录>/postgres` | 数据库数据 |
| `<数据目录>/backups` | 本地备份 |
| `/etc/nginx/conf.d/hindsight.conf` | nginx 站点（由安装器生成） |
| `/usr/local/bin/hsctl` | 运维命令 |

## 日常运维

| 需求 | 做法 |
|---|---|
| 查看状态 / 日志 | `hsctl status`、`hsctl logs` |
| 修改配置 | 编辑 `config.yml` 后 `sudo ./install.sh -y`，或重新走一遍问答 |
| 升级 Hindsight | 改 `hindsight_version` 后重新执行 |
| 追加 Hindsight 配置 | 编辑 `<install_dir>/extra.env` 后重新执行（compose / native） |
| 卸载（保留数据） | `sudo ./uninstall.sh` |
| 彻底卸载（删除数据） | `sudo ./uninstall.sh --purge` |

## 调用示例

```bash
curl https://api.example.com/health

curl -X POST https://api.example.com/v1/default/banks/my-bank/memories \
  -H "Authorization: Bearer <API Key>" -H "Content-Type: application/json" \
  -d '{"items":[{"content":"Alice 在 Google 做软件工程师"}]}'
```

SDK 与完整 API 见 [Hindsight 文档](https://hindsight.ai/oss/developer/installation)。MCP 地址为 `https://<API 域名>/mcp/<bank_id>/`。

## 注意事项

- **数据库密码**只在首次初始化时生效，之后改 `db_password` 不会修改数据库里的密码。
- **PostgreSQL 大版本**（`pg_version`，默认 19）装好后不要直接改；跨大版本升级请先 `hsctl backup`，换新数据目录部署后再 `hsctl restore`。
- **AGE 图插件**来自 PGDG 软件源的软件包。如果某个发行版或 PostgreSQL 版本没有该软件包，安装器会给出警告并继续，此时只有 pgvector 可用。
- **防火墙**：只在 ufw / firewalld 已启用时放行端口，不会主动启用防火墙。云厂商安全组需要你自己放行。
- **已有 nginx / Docker** 的机器不会被重装；安装器只新增一个 nginx 站点文件。RHEL 系上若装有 podman-docker，会被 Docker CE 替换。
- **无域名访问**时请用 `server_address` 里填的那个 IP 访问，nginx 按该地址匹配站点。
- **S3 上传**为单次 PUT，单个备份文件上限 5 GB。
- **Ollama** 不由本项目安装。compose 方式下本机的 Ollama 地址填 `http://host.docker.internal:11434/v1`。

## 仓库结构

```
install.sh                入口：识别系统 → 问答 / 读配置 → 安装 Ansible → 部署
uninstall.sh              卸载
config.example.yml        全部参数、默认值与说明（config.yml 由它生成）
scripts/lib/              入口脚本的函数库（系统识别、预检、问答向导）
scripts/mirror-images.sh  把镜像推到私有仓库 / 打离线包
docker/                   可单独使用的 docker-compose.yml、.env.example
docker/postgres/          带 pgvector + AGE 的 PostgreSQL 镜像（Dockerfile）
ansible/site.yml          主 playbook
ansible/group_vars/       由配置推导出的变量
ansible/roles/common      校验配置、apt / yum 代理、基础包
ansible/roles/storage     数据盘分区、格式化、挂载
ansible/roles/tools       hsctl、S3 工具、备份定时器
ansible/roles/docker      安装 Docker（compose 方式）
ansible/roles/stack       Compose 部署（compose 方式）
ansible/roles/native      PostgreSQL 与 Hindsight 裸机安装（native 方式）
ansible/roles/k8s         K3s、Helm、chart 部署（k8s 方式）
ansible/roles/finalize    健康检查、启用数据库插件、从备份恢复
ansible/roles/nginx       nginx 站点与证书
ansible/roles/firewall    ufw / firewalld 放行
```

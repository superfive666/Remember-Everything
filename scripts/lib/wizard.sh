#!/usr/bin/env bash
# Interactive wizard + config.yml load/save. All settings live in CFG_<key>.
# config.example.yml is the single source of truth: it defines every key, its
# default, its type and its documentation. config.yml is rendered from it.
# shellcheck shell=bash

CFG_TEMPLATE="${ROOT_DIR}/config.example.yml"
CFG_KEYS=()
declare -A CFG_TYPE=()   # key -> str | bare | secret

_cfg_parse_value() {
  local val=$1
  val=${val#!unsafe }
  if [[ $val =~ ^\"(.*)\"[[:space:]]*(#.*)?$ ]]; then
    val=${BASH_REMATCH[1]}
    val=${val//\\\"/\"}
    val=${val//\\\\/\\}
  elif [[ $val =~ ^\'(.*)\'[[:space:]]*(#.*)?$ ]]; then
    val=${BASH_REMATCH[1]}
    val=${val//\'\'/\'}
  else
    val=${val%%[[:space:]]#*}
    val=${val%"${val##*[![:space:]]}"}
  fi
  printf '%s' "$val"
}

# Load keys, types and defaults from the template.
cfg_init_defaults() {
  local line key raw
  CFG_KEYS=()
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^([a-z0-9_]+):[[:space:]]*(.*)$ ]] || continue
    key=${BASH_REMATCH[1]}; raw=${BASH_REMATCH[2]}
    CFG_KEYS+=("$key")
    if [[ $raw == '!unsafe '* ]]; then CFG_TYPE[$key]=secret
    elif [[ $raw == \"* || $raw == \'* ]]; then CFG_TYPE[$key]=str
    else CFG_TYPE[$key]=bare; fi
    printf -v "CFG_${key}" '%s' "$(_cfg_parse_value "$raw")"
  done <"$CFG_TEMPLATE"
}

# Minimal reader for the flat "key: value" YAML this installer writes.
cfg_load() {
  local file=$1 line key
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^([a-z0-9_]+):[[:space:]]*(.*)$ ]] || continue
    key=${BASH_REMATCH[1]}
    if [[ -z ${CFG_TYPE[$key]:-} ]]; then
      # Keys from the first release of this installer.
      [[ $key == domain ]] && CFG_domain_ui=$(_cfg_parse_value "${BASH_REMATCH[2]}")
      continue
    fi
    printf -v "CFG_${key}" '%s' "$(_cfg_parse_value "${BASH_REMATCH[2]}")"
  done <"$file"
}

_cfg_format() {
  local key=$1 var="CFG_$1"
  case ${CFG_TYPE[$key]} in
    bare)   printf '%s: %s' "$key" "${!var}" ;;
    secret) printf '%s: !unsafe %s' "$key" "$(yaml_quote "${!var}")" ;;
    *)      printf '%s: %s' "$key" "$(yaml_quote "${!var}")" ;;
  esac
}

# Render config.yml from the template, keeping all its comments.
cfg_save() {
  local file=$1 line tmp
  tmp=$(mktemp "${file}.XXXXXX")
  chmod 600 "$tmp"
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line =~ ^([a-z0-9_]+): ]]; then
      _cfg_format "${BASH_REMATCH[1]}"; echo
    else
      printf '%s\n' "$line"
    fi
  done <"$CFG_TEMPLATE" >"$tmp"
  mv -f "$tmp" "$file"
}

# Fill in generated secrets and normalise values. Runs in both interactive
# and unattended mode, so secrets stay stable across re-runs.
cfg_finalize() {
  local key v
  for key in "${CFG_KEYS[@]}"; do
    v="CFG_$key"
    if [[ ${CFG_TYPE[$key]} == bare && ! ${!v} =~ ^[0-9]+$ ]]; then
      case ${!v,,} in
        true|yes|y|1) printf -v "$v" true ;;
        *)            printf -v "$v" false ;;
      esac
    fi
  done
  [[ -n $CFG_domain_api && -z $CFG_domain_ui ]] && { CFG_domain_ui=$CFG_domain_api; CFG_domain_api=''; }
  [[ $CFG_domain_api == "$CFG_domain_ui" ]] && CFG_domain_api=''
  if [[ $CFG_auth_enabled == true ]]; then
    [[ -n $CFG_api_key ]]       || CFG_api_key="hsk_$(gen_secret 40)"
    [[ -n $CFG_ui_access_key ]] || CFG_ui_access_key=$(gen_secret 24)
  fi
  if [[ $CFG_db_mode == internal && -z $CFG_db_password ]]; then
    CFG_db_password=$(gen_secret 32)
  fi
  if [[ -z $CFG_domain_ui && -z $CFG_server_address ]]; then
    CFG_server_address=$(detect_primary_ip)
  fi
  CFG_install_dir=${CFG_install_dir%/}
  CFG_data_mount_point=${CFG_data_mount_point%/}
  CFG_data_dir=${CFG_data_dir%/}
  return 0
}

_is_domain() { [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ && $1 == *.* ]]; }

cfg_validate() {
  local e=()
  [[ $CFG_deploy_mode =~ ^(compose|native|k8s)$ ]] || e+=("deploy_mode 必须是 compose / native / k8s")
  [[ $CFG_tls_mode =~ ^(letsencrypt|custom|selfsigned|none)$ ]] || e+=("tls_mode 必须是 letsencrypt / custom / selfsigned / none")
  [[ $CFG_db_mode =~ ^(internal|external)$ ]] || e+=("db_mode 必须是 internal 或 external")
  [[ $CFG_tls_mode == letsencrypt && -z $CFG_domain_ui ]] && e+=("tls_mode=letsencrypt 需要填写 domain_ui")
  [[ $CFG_tls_mode == letsencrypt && ( $CFG_http_port != 80 || $CFG_https_port != 443 ) ]] && e+=("tls_mode=letsencrypt 要求 http_port=80 且 https_port=443")
  [[ $CFG_tls_mode == custom && ( -z $CFG_tls_cert_file || -z $CFG_tls_key_file ) ]] && e+=("tls_mode=custom 需要填写 tls_cert_file 和 tls_key_file")
  [[ -z $CFG_domain_ui && -z $CFG_server_address ]] && e+=("没有域名时需要填写 server_address（本机 IP）")
  [[ -n $CFG_domain_ui ]] && ! _is_domain "$CFG_domain_ui" && e+=("domain_ui 格式不正确：${CFG_domain_ui}")
  [[ -n $CFG_domain_api ]] && ! _is_domain "$CFG_domain_api" && e+=("domain_api 格式不正确：${CFG_domain_api}")
  [[ -z $CFG_llm_provider ]] && e+=("llm_provider 不能为空")
  [[ $CFG_db_mode == external && -z $CFG_db_external_url ]] && e+=("db_mode=external 需要填写 db_external_url")
  [[ $CFG_install_dir == /* && $CFG_install_dir != / ]] || e+=("install_dir 必须是绝对路径")
  [[ $CFG_backup_time =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || e+=("backup_time 格式应为 HH:MM")
  if [[ -n $CFG_data_disk_device ]]; then
    [[ $CFG_data_disk_device == /dev/* ]] || e+=("data_disk_device 应为 /dev/ 开头的设备路径")
    [[ $CFG_data_disk_fstype =~ ^(ext4|xfs)$ ]] || e+=("data_disk_fstype 必须是 ext4 或 xfs")
    [[ $CFG_data_mount_point == /* && $CFG_data_mount_point != / ]] || e+=("data_mount_point 必须是绝对路径")
  fi
  [[ -z $CFG_data_dir || $CFG_data_dir == /* ]] || e+=("data_dir 必须是绝对路径")
  [[ -z $CFG_http_proxy || $CFG_http_proxy =~ ^(https?|socks5h?):// ]] || e+=("http_proxy 应以 http:// 等协议开头")
  if [[ $CFG_backup_s3_enabled == true ]]; then
    [[ -n $CFG_backup_s3_bucket && -n $CFG_backup_s3_access_key && -n $CFG_backup_s3_secret_key ]] \
      || e+=("backup_s3_enabled=true 需要填写 backup_s3_bucket / backup_s3_access_key / backup_s3_secret_key")
    [[ -z $CFG_backup_s3_endpoint || $CFG_backup_s3_endpoint =~ ^https?:// ]] || e+=("backup_s3_endpoint 应以 http:// 或 https:// 开头")
  fi
  [[ $CFG_restore_from == s3://* && $CFG_backup_s3_enabled != true ]] && e+=("restore_from 使用 s3:// 时需要先配置 backup_s3_*")
  [[ $CFG_deploy_mode == k8s && $CFG_db_mode == internal && -z $CFG_image_registry && -z $CFG_postgres_image ]] \
    && warn "k8s 模式未配置 image_registry / postgres_image：数据库将使用只带 pgvector 的公共镜像，没有 AGE 图插件"
  local p v
  for p in http_port https_port app_api_port app_ui_port backup_retention_days backup_s3_retention_days pg_version health_timeout; do
    v="CFG_$p"
    [[ ${!v} =~ ^[0-9]+$ ]] || e+=("${p} 必须是数字")
  done
  if (( ${#e[@]} )); then
    err "配置有误："
    printf '    - %s\n' "${e[@]}" >&2
    return 1
  fi
}

detect_primary_ip() {
  local ip=''
  if have ip; then
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i == "src") {print $(i+1); exit}}')
  fi
  [[ -n $ip ]] || ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  printf '%s' "${ip:-127.0.0.1}"
}

cfg_data_dir() {
  if [[ -n $CFG_data_dir ]]; then printf '%s' "$CFG_data_dir"
  elif [[ -n $CFG_data_disk_device ]]; then printf '%s/hindsight' "$CFG_data_mount_point"
  else printf '%s/data' "$CFG_install_dir"; fi
}

# cfg_url ui|api
cfg_url() {
  local host=${CFG_domain_ui:-$CFG_server_address} scheme=https port=$CFG_https_port std=443
  [[ $1 == api && -n $CFG_domain_api ]] && host=$CFG_domain_api
  if [[ $CFG_tls_mode == none ]]; then scheme=http; port=$CFG_http_port; std=80; fi
  if [[ $port == "$std" ]]; then printf '%s://%s' "$scheme" "$host"; else printf '%s://%s:%s' "$scheme" "$host" "$port"; fi
}

# Whole disks that carry no mounted filesystem (candidates for the data disk).
list_free_disks() {
  have lsblk || return 0
  local name size
  while read -r name size; do
    [[ -n $name ]] || continue
    if ! lsblk -nro MOUNTPOINT "$name" 2>/dev/null | grep -q .; then
      printf '%s|%s\n' "$name" "$size"
    fi
  done < <(lsblk -dnpo NAME,SIZE,TYPE 2>/dev/null | awk '$3 == "disk" {print $1, $2}')
}

_yn_default() { [[ $1 == true ]] && echo y || echo n; }

# --------------------------------------------------------------------------
# Interactive wizard. Current CFG_* values are offered as defaults, so a
# second run only needs Enter for anything that should stay the same.
# Only the important settings are asked; everything else lives in config.yml.
# --------------------------------------------------------------------------
run_wizard() {
  local ans def

  title "1/8 部署方式"
  ask_choice CFG_deploy_mode "选择部署方式" "$CFG_deploy_mode" \
    "compose|Docker Compose — 容器化，最省心（推荐）" \
    "native|裸机部署 — PostgreSQL 和 Hindsight 直接装在系统上，由 systemd 管理" \
    "k8s|K3s + Helm — 在本机装单节点 K3s，用 Helm chart 部署"

  title "2/8 域名与 HTTPS（由本机 nginx 对外提供）"
  if ask_yn "是否有域名（已经或即将解析到这台服务器）？" "$([[ -n $CFG_domain_ui ]] && echo y || echo n)"; then
    if ask_yn "界面和 API 使用两个不同的子域名？（否则共用一个域名）" "$([[ -n $CFG_domain_ui && -z $CFG_domain_api ]] && echo n || echo y)"; then
      while true; do
        ask CFG_domain_ui "管理界面域名（如 ui.example.com）" "$CFG_domain_ui"
        _is_domain "$CFG_domain_ui" && break; warn "域名格式不正确，请重新输入"
      done
      def=$CFG_domain_api; [[ -n $def ]] || def="api.${CFG_domain_ui#*.}"
      while true; do
        ask CFG_domain_api "API 域名（如 api.example.com）" "$def"
        _is_domain "$CFG_domain_api" && [[ $CFG_domain_api != "$CFG_domain_ui" ]] && break
        warn "域名格式不正确，或与界面域名相同"
      done
    else
      while true; do
        ask CFG_domain_ui "域名（如 memory.example.com）" "$CFG_domain_ui"
        _is_domain "$CFG_domain_ui" && break; warn "域名格式不正确，请重新输入"
      done
      CFG_domain_api=''
    fi
    def=$CFG_tls_mode; [[ -z ${_CFG_EXISTING:-} ]] && def=letsencrypt
    ask_choice CFG_tls_mode "需要 TLS（HTTPS）证书吗？" "$def" \
      "letsencrypt|需要 — 自动申请并续期 Let's Encrypt 免费证书（推荐，要求 80/443 端口公网可达）" \
      "custom|需要 — 使用我自己的证书文件" \
      "selfsigned|需要 — 自签证书（浏览器会提示不受信任）" \
      "none|不需要 — 仅 HTTP（不建议用于公网）"
  else
    CFG_domain_ui=''; CFG_domain_api=''
    ask CFG_server_address "通过哪个 IP 访问本机？" "${CFG_server_address:-$(detect_primary_ip)}"
    def=$CFG_tls_mode; [[ $def == letsencrypt ]] && def=none
    ask_choice CFG_tls_mode "需要 TLS（HTTPS）吗？（没有域名无法申请公网可信证书）" "$def" \
      "none|不需要 — 仅 HTTP（适合内网 / 试用）" \
      "selfsigned|需要 — 自签证书（浏览器会提示不受信任）" \
      "custom|需要 — 使用我自己的证书文件"
  fi
  case $CFG_tls_mode in
    letsencrypt)
      CFG_http_port=80; CFG_https_port=443
      ask CFG_acme_email "证书到期提醒邮箱（可留空）" "$CFG_acme_email"
      ;;
    custom)
      while true; do
        ask CFG_tls_cert_file "证书文件路径（PEM，含完整证书链）" "$CFG_tls_cert_file"
        [[ -r $CFG_tls_cert_file ]] && break; warn "文件不存在或不可读"
      done
      while true; do
        ask CFG_tls_key_file "私钥文件路径（PEM）" "$CFG_tls_key_file"
        [[ -r $CFG_tls_key_file ]] && break; warn "文件不存在或不可读"
      done
      ;;
  esac

  title "3/8 访问鉴权（API Key）"
  echo "  开启后：调用 API 需要带 Authorization: Bearer <API Key>，打开管理界面需要输入访问密钥。"
  if ask_yn "是否开启 API Key 鉴权？（暴露到公网时强烈建议开启）" "$(_yn_default "$CFG_auth_enabled")"; then
    CFG_auth_enabled=true
    if [[ -n $CFG_api_key ]]; then
      ask_yn "已有 API Key（$(mask "$CFG_api_key")），继续沿用？" y || CFG_api_key=''
    fi
    if [[ -z $CFG_api_key ]]; then
      ask_choice ans "API Key 如何设置？" auto "auto|自动生成（推荐）" "manual|我自己输入"
      if [[ $ans == manual ]]; then
        while true; do
          ask_secret CFG_api_key "请输入 API Key（至少 16 位，输入不回显）"
          (( ${#CFG_api_key} >= 16 )) && break; warn "长度不足 16 位"
        done
        CFG_ui_access_key=''
      fi
    fi
  else
    CFG_auth_enabled=false
    warn "已关闭鉴权：任何能访问到该地址的人都可以读写全部记忆数据，请仅在可信内网使用"
  fi

  title "4/8 大模型（LLM）配置"
  echo "  Hindsight 需要调用一个大模型来抽取和整理记忆。"
  local prov_default=$CFG_llm_provider
  [[ $prov_default == openai && -n $CFG_llm_base_url ]] && prov_default=compatible
  [[ " openai anthropic gemini groq deepseek ollama compatible " == *" $prov_default "* ]] || prov_default=other
  ask_choice ans "选择大模型服务商" "$prov_default" \
    "openai|OpenAI" \
    "anthropic|Anthropic (Claude)" \
    "gemini|Google Gemini" \
    "groq|Groq" \
    "deepseek|DeepSeek" \
    "ollama|Ollama（本机或内网自建，不需要 API Key）" \
    "compatible|其他 OpenAI 兼容接口（自定义 Base URL，如 vLLM / 通义 / 智谱 / 硅基流动）" \
    "other|其他（手动输入 Hindsight 支持的 provider 名称）"
  local need_key=y
  case $ans in
    compatible)
      CFG_llm_provider=openai
      while true; do
        ask CFG_llm_base_url "Base URL（如 https://api.example.com/v1）" "$CFG_llm_base_url"
        [[ $CFG_llm_base_url =~ ^https?:// ]] && break; warn "需要以 http:// 或 https:// 开头"
      done
      ;;
    ollama)
      CFG_llm_provider=ollama; need_key=n; CFG_llm_api_key=''
      echo "  提示：Ollama 装在本机且用 compose 部署时，请用 host.docker.internal 访问，并让 Ollama 监听 0.0.0.0。"
      def=$CFG_llm_base_url
      if [[ $def != *11434* ]]; then
        if [[ $CFG_deploy_mode == compose ]]; then def=http://host.docker.internal:11434/v1; else def=http://127.0.0.1:11434/v1; fi
      fi
      ask CFG_llm_base_url "Ollama 地址" "$def"
      ;;
    other)
      ask CFG_llm_provider "provider 名称（见 https://hindsight.ai/oss/developer/models）" "$CFG_llm_provider"
      ask CFG_llm_base_url "Base URL（没有则留空）" "$CFG_llm_base_url"
      ask_yn "该 provider 需要 API Key 吗？" y || { need_key=n; CFG_llm_api_key=''; }
      ;;
    *)
      [[ $CFG_llm_provider == "$ans" ]] || CFG_llm_model=''
      CFG_llm_provider=$ans; CFG_llm_base_url=''
      ;;
  esac
  if [[ $need_key == y ]]; then
    while true; do
      ask_secret CFG_llm_api_key "大模型 API Key（输入不回显）" "$CFG_llm_api_key"
      [[ -n $CFG_llm_api_key ]] && break; warn "API Key 不能为空"
    done
  fi
  if [[ $CFG_llm_provider == ollama || $ans == compatible || $ans == other ]]; then
    while true; do
      ask CFG_llm_model "模型名称" "$CFG_llm_model"
      [[ -n $CFG_llm_model ]] && break; warn "该服务商必须指定模型名称"
    done
  else
    ask CFG_llm_model "模型名称（留空使用 Hindsight 对该服务商的默认模型）" "$CFG_llm_model"
  fi

  title "5/8 数据库与数据盘"
  ask_choice CFG_db_mode "PostgreSQL 数据库用哪一个？" "$CFG_db_mode" \
    "internal|内置 — 在本机部署 PostgreSQL，自带 pgvector 向量插件和 AGE 图插件（推荐）" \
    "external|外部 — 连接已有的 PostgreSQL（需已安装 pgvector 扩展）"
  if [[ $CFG_db_mode == external ]]; then
    while true; do
      ask_secret CFG_db_external_url "连接串 postgresql://用户:密码@主机:5432/库名（输入不回显）" "$CFG_db_external_url"
      [[ $CFG_db_external_url =~ ^postgres(ql)?:// ]] && break; warn "需要以 postgresql:// 开头"
    done
    CFG_backup_enabled=false
  fi
  local disks=() d
  while IFS= read -r d; do [[ -n $d ]] && disks+=("$d"); done < <(list_free_disks)
  if (( ${#disks[@]} )); then
    echo "  检测到未挂载的磁盘："
    for d in "${disks[@]}"; do printf '    %s  (%s)\n' "${d%%|*}" "${d#*|}"; done
  else
    echo "  没有检测到未挂载的空闲磁盘（数据盘已挂载好的话，下面选 n，再指定数据目录即可）。"
  fi
  if ask_yn "是否使用独立数据盘（由安装器分区、格式化并挂载）？" "$([[ -n $CFG_data_disk_device ]] && echo y || echo n)"; then
    def=$CFG_data_disk_device; [[ -n $def || ${#disks[@]} -eq 0 ]] || def=${disks[0]%%|*}
    while true; do
      ask CFG_data_disk_device "数据盘设备（整块磁盘，如 /dev/sdb）" "$def"
      [[ -b $CFG_data_disk_device ]] && break; warn "${CFG_data_disk_device} 不是块设备"
    done
    ask_choice CFG_data_disk_fstype "文件系统" "$CFG_data_disk_fstype" "ext4|ext4" "xfs|xfs"
    while true; do
      ask CFG_data_mount_point "挂载路径" "$CFG_data_mount_point"
      [[ $CFG_data_mount_point == /* && $CFG_data_mount_point != / ]] && break; warn "请输入绝对路径"
    done
    echo "  说明：空白盘会被分区并格式化；盘上已有文件系统时只挂载、不格式化；有其他内容则中止，不会清除数据。"
    [[ $CFG_data_dir == "$CFG_install_dir/data" ]] && CFG_data_dir=''
  else
    CFG_data_disk_device=''
  fi
  while true; do
    ask CFG_data_dir "数据目录（数据库数据与备份；留空 = $(CFG_data_dir='' cfg_data_dir)）" "$CFG_data_dir"
    [[ -z $CFG_data_dir || $CFG_data_dir == /* ]] && break; warn "请输入绝对路径或留空"
  done

  title "6/8 网络与镜像来源"
  if ask_yn "这台机器访问外网需要走代理吗？" "$([[ -n $CFG_http_proxy ]] && echo y || echo n)"; then
    while true; do
      ask CFG_http_proxy "代理地址（如 http://10.0.0.1:7890）" "$CFG_http_proxy"
      [[ $CFG_http_proxy =~ ^(https?|socks5h?):// ]] && break; warn "需要以 http:// 等协议开头"
    done
    echo "  代理会配置给 apt / yum、Docker、pip、npm 和 Hindsight。软件源镜像站可在 config.yml 第 7 节设置。"
  else
    CFG_http_proxy=''; CFG_https_proxy=''
  fi
  if ask_yn "是否从私有镜像仓库拉取镜像？" "$([[ -n $CFG_image_registry ]] && echo y || echo n)"; then
    while true; do
      ask CFG_image_registry "仓库前缀（如 registry.example.com/hindsight）" "$CFG_image_registry"
      [[ -n $CFG_image_registry && $CFG_image_registry != *://* ]] && break; warn "不要带 http(s)://，且不能为空"
    done
    CFG_image_registry=${CFG_image_registry%/}
    if ask_yn "该仓库需要登录吗？" "$([[ -n $CFG_registry_username ]] && echo y || echo n)"; then
      ask CFG_registry_username "仓库用户名" "$CFG_registry_username"
      ask_secret CFG_registry_password "仓库密码（输入不回显）" "$CFG_registry_password"
    else
      CFG_registry_username=''; CFG_registry_password=''
    fi
  else
    CFG_image_registry=''
  fi

  title "7/8 备份"
  if [[ $CFG_db_mode == internal ]]; then
    if ask_yn "是否开启数据库每日自动备份？" "$(_yn_default "$CFG_backup_enabled")"; then
      CFG_backup_enabled=true
      while true; do
        ask CFG_backup_time "每天几点备份（HH:MM）" "$CFG_backup_time"
        [[ $CFG_backup_time =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] && break; warn "格式应为 HH:MM"
      done
      while true; do
        ask CFG_backup_retention_days "本地备份保留天数" "$CFG_backup_retention_days"
        [[ $CFG_backup_retention_days =~ ^[1-9][0-9]*$ ]] && break; warn "请输入正整数"
      done
    else
      CFG_backup_enabled=false
    fi
    if ask_yn "是否把备份同时上传到 S3 兼容对象存储？" "$(_yn_default "$CFG_backup_s3_enabled")"; then
      CFG_backup_s3_enabled=true
      ask CFG_backup_s3_endpoint "S3 地址（AWS 留空；MinIO 等填 https://s3.example.com）" "$CFG_backup_s3_endpoint"
      ask CFG_backup_s3_region "Region" "$CFG_backup_s3_region"
      while true; do
        ask CFG_backup_s3_bucket "Bucket 名称" "$CFG_backup_s3_bucket"
        [[ -n $CFG_backup_s3_bucket ]] && break; warn "不能为空"
      done
      ask CFG_backup_s3_prefix "对象前缀" "$CFG_backup_s3_prefix"
      while true; do
        ask CFG_backup_s3_access_key "Access Key" "$CFG_backup_s3_access_key"
        [[ -n $CFG_backup_s3_access_key ]] && break; warn "不能为空"
      done
      while true; do
        ask_secret CFG_backup_s3_secret_key "Secret Key（输入不回显）" "$CFG_backup_s3_secret_key"
        [[ -n $CFG_backup_s3_secret_key ]] && break; warn "不能为空"
      done
    else
      CFG_backup_s3_enabled=false
    fi
    if [[ $CFG_backup_enabled == true || $CFG_backup_s3_enabled == true ]]; then
      if ask_yn "是否对每日备份做 AES-256 加密？" "$([[ -n $CFG_backup_passphrase ]] && echo y || echo n)"; then
        while true; do
          ask_secret CFG_backup_passphrase "备份加密口令（至少 8 位，恢复时需要，请牢记）" "$CFG_backup_passphrase"
          (( ${#CFG_backup_passphrase} >= 8 )) && break; warn "长度不足 8 位"
        done
      else
        CFG_backup_passphrase=''
      fi
    fi
  else
    echo "  使用外部数据库时不提供自动备份，请在数据库侧自行备份。"
    CFG_backup_enabled=false; CFG_backup_s3_enabled=false
  fi

  title "8/8 其他"
  while true; do
    ask CFG_install_dir "安装目录" "$CFG_install_dir"
    [[ $CFG_install_dir == /* && $CFG_install_dir != / ]] && break; warn "请输入绝对路径"
  done
  ask CFG_hindsight_version "Hindsight 版本（latest 或具体版本号，生产环境建议固定版本）" "$CFG_hindsight_version"
  if ask_yn "若系统防火墙（ufw / firewalld）已启用，是否自动放行所需端口？" "$(_yn_default "$CFG_manage_firewall")"; then
    CFG_manage_firewall=true
  else
    CFG_manage_firewall=false
  fi
}

print_summary() {
  title "配置确认"
  local mode_desc tls_desc db_desc auth_desc llm_desc bk_desc
  case $CFG_deploy_mode in
    compose) mode_desc="Docker Compose" ;;
    native)  mode_desc="裸机（systemd）" ;;
    k8s)     mode_desc="K3s + Helm" ;;
  esac
  case $CFG_tls_mode in
    letsencrypt) tls_desc="Let's Encrypt 自动证书" ;;
    custom)      tls_desc="自带证书（${CFG_tls_cert_file}）" ;;
    selfsigned)  tls_desc="自签证书" ;;
    none)        tls_desc="不启用（仅 HTTP）" ;;
  esac
  if [[ $CFG_db_mode == internal ]]; then db_desc="内置 PostgreSQL ${CFG_pg_version} + pgvector + AGE"; else db_desc="外部 PostgreSQL"; fi
  if [[ $CFG_auth_enabled == true ]]; then auth_desc="开启（API Key：$(mask "$CFG_api_key")）"; else auth_desc="${C_YELLOW}关闭${C_RESET}"; fi
  llm_desc="${CFG_llm_provider} / ${CFG_llm_model:-默认模型}"
  [[ -n $CFG_llm_base_url ]] && llm_desc+=" @ ${CFG_llm_base_url}"
  bk_desc="关闭"
  [[ $CFG_backup_enabled == true ]] && bk_desc="每天 ${CFG_backup_time}，本地保留 ${CFG_backup_retention_days} 天"
  [[ $CFG_backup_s3_enabled == true ]] && bk_desc+="；上传 S3（${CFG_backup_s3_bucket}/${CFG_backup_s3_prefix}）"
  [[ -n $CFG_backup_passphrase ]] && bk_desc+="；AES-256 加密"
  cat <<EOF
  部署方式     ${mode_desc}
  管理界面     $(cfg_url ui)
  API 地址     $(cfg_url api)
  TLS          ${tls_desc}
  鉴权         ${auth_desc}
  大模型       ${llm_desc}（Key：$(mask "$CFG_llm_api_key")）
  数据库       ${db_desc}
  数据盘       $([[ -n $CFG_data_disk_device ]] && echo "${CFG_data_disk_device} → ${CFG_data_mount_point}（${CFG_data_disk_fstype}）" || echo "不使用独立数据盘")
  数据目录     $(cfg_data_dir)
  安装目录     ${CFG_install_dir}
  版本         ${CFG_hindsight_version}
  出站代理     ${CFG_http_proxy:-不使用}
  镜像来源     $([[ -n $CFG_images_archive ]] && echo "离线包 ${CFG_images_archive}" || echo "${CFG_image_registry:-官方公共仓库}")
  自动备份     ${bk_desc}
  防火墙放行   $([[ $CFG_manage_firewall == true ]] && echo "是" || echo "否")
EOF
  [[ -n $CFG_restore_from ]] && echo "  从备份恢复   ${CFG_restore_from}"
  return 0
}

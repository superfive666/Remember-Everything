#!/usr/bin/env bash
# Interactive wizard + config.yml load/save. All settings live in CFG_<key>.
# shellcheck shell=bash

# key|default — the single source of truth for what goes into config.yml.
CFG_KEYS=(
  "domain|"
  "server_address|"
  "tls_mode|none"
  "acme_email|"
  "tls_cert_file|"
  "tls_key_file|"
  "http_port|80"
  "https_port|443"
  "auth_enabled|true"
  "api_key|"
  "ui_access_key|"
  "llm_provider|openai"
  "llm_model|"
  "llm_api_key|"
  "llm_base_url|"
  "db_mode|internal"
  "db_name|hindsight_db"
  "db_user|hindsight_user"
  "db_password|"
  "db_external_url|"
  "install_dir|/opt/hindsight"
  "hindsight_version|latest"
  "app_api_port|8888"
  "app_ui_port|9999"
  "backup_enabled|true"
  "backup_time|03:30"
  "backup_retention_days|7"
  "manage_firewall|true"
)
# Written with !unsafe so Ansible never treats their content as a template.
CFG_SECRET_KEYS=" api_key ui_access_key llm_api_key db_password db_external_url "
# Written as bare YAML scalars (booleans / integers).
CFG_BARE_KEYS=" http_port https_port app_api_port app_ui_port backup_retention_days auth_enabled backup_enabled manage_firewall "

cfg_init_defaults() {
  local kv
  for kv in "${CFG_KEYS[@]}"; do
    printf -v "CFG_${kv%%|*}" '%s' "${kv#*|}"
  done
}

# Minimal reader for the flat "key: value" YAML this installer writes.
cfg_load() {
  local file=$1 line key val
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^([a-z_]+):[[:space:]]*(.*)$ ]] || continue
    key=${BASH_REMATCH[1]}; val=${BASH_REMATCH[2]}
    [[ " ${CFG_KEYS[*]} " == *" ${key}|"* ]] || continue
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
    printf -v "CFG_${key}" '%s' "$val"
  done <"$file"
}

cfg_save() {
  local file=$1 kv key var tmp
  tmp=$(mktemp "${file}.XXXXXX")
  chmod 600 "$tmp"
  {
    echo "# Hindsight 一体机部署配置 — 由 install.sh 生成，可手工修改后重新执行 install.sh"
    echo "# 本文件包含密钥，请勿提交到版本库或外传。字段说明见 config.example.yml"
    for kv in "${CFG_KEYS[@]}"; do
      key=${kv%%|*}; var="CFG_${key}"
      if [[ $CFG_BARE_KEYS == *" ${key} "* ]]; then
        printf '%s: %s\n' "$key" "${!var}"
      elif [[ $CFG_SECRET_KEYS == *" ${key} "* ]]; then
        printf '%s: !unsafe %s\n' "$key" "$(yaml_quote "${!var}")"
      else
        printf '%s: %s\n' "$key" "$(yaml_quote "${!var}")"
      fi
    done
  } >"$tmp"
  mv -f "$tmp" "$file"
}

# Fill in generated secrets and normalise values. Runs in both interactive
# and unattended mode, so secrets stay stable across re-runs.
cfg_finalize() {
  local b
  for b in auth_enabled backup_enabled manage_firewall; do
    local v="CFG_$b"
    case ${!v,,} in
      true|yes|y|1) printf -v "$v" true ;;
      *)            printf -v "$v" false ;;
    esac
  done
  if [[ $CFG_auth_enabled == true ]]; then
    [[ -n $CFG_api_key ]]       || CFG_api_key="hsk_$(gen_secret 40)"
    [[ -n $CFG_ui_access_key ]] || CFG_ui_access_key=$(gen_secret 24)
  fi
  if [[ $CFG_db_mode == internal && -z $CFG_db_password ]]; then
    CFG_db_password=$(gen_secret 32)
  fi
  if [[ -z $CFG_domain && -z $CFG_server_address ]]; then
    CFG_server_address=$(detect_primary_ip)
  fi
}

cfg_validate() {
  local e=()
  [[ $CFG_tls_mode =~ ^(letsencrypt|custom|selfsigned|none)$ ]] || e+=("tls_mode 必须是 letsencrypt / custom / selfsigned / none")
  [[ $CFG_db_mode =~ ^(internal|external)$ ]] || e+=("db_mode 必须是 internal 或 external")
  [[ $CFG_tls_mode == letsencrypt && -z $CFG_domain ]] && e+=("tls_mode=letsencrypt 需要填写 domain")
  [[ $CFG_tls_mode == letsencrypt && ( $CFG_http_port != 80 || $CFG_https_port != 443 ) ]] && e+=("tls_mode=letsencrypt 要求 http_port=80 且 https_port=443")
  [[ $CFG_tls_mode == custom && ( -z $CFG_tls_cert_file || -z $CFG_tls_key_file ) ]] && e+=("tls_mode=custom 需要填写 tls_cert_file 和 tls_key_file")
  [[ -z $CFG_domain && -z $CFG_server_address ]] && e+=("没有域名时需要填写 server_address（本机 IP）")
  [[ -n $CFG_domain && ! $CFG_domain =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] && e+=("domain 格式不正确：${CFG_domain}")
  [[ -z $CFG_llm_provider ]] && e+=("llm_provider 不能为空")
  [[ $CFG_db_mode == external && -z $CFG_db_external_url ]] && e+=("db_mode=external 需要填写 db_external_url")
  [[ $CFG_install_dir == /* && $CFG_install_dir != / ]] || e+=("install_dir 必须是绝对路径")
  [[ $CFG_backup_time =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || e+=("backup_time 格式应为 HH:MM")
  local p
  for p in http_port https_port app_api_port app_ui_port backup_retention_days; do
    local v="CFG_$p"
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

cfg_public_host() { printf '%s' "${CFG_domain:-$CFG_server_address}"; }

cfg_public_url() {
  local host; host=$(cfg_public_host)
  if [[ $CFG_tls_mode == none ]]; then
    if [[ $CFG_http_port == 80 ]]; then printf 'http://%s' "$host"; else printf 'http://%s:%s' "$host" "$CFG_http_port"; fi
  else
    if [[ $CFG_https_port == 443 ]]; then printf 'https://%s' "$host"; else printf 'https://%s:%s' "$host" "$CFG_https_port"; fi
  fi
}

# --------------------------------------------------------------------------
# Interactive wizard. Current CFG_* values are offered as defaults, so a
# second run only needs Enter for anything that should stay the same.
# --------------------------------------------------------------------------
run_wizard() {
  local ans

  title "1/5 访问地址与 HTTPS"
  if ask_yn "是否有域名（已经或即将解析到这台服务器）？" "$([[ -n $CFG_domain ]] && echo y || echo n)"; then
    while true; do
      ask CFG_domain "请输入域名（如 memory.example.com）" "$CFG_domain"
      [[ $CFG_domain =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ && $CFG_domain == *.* ]] && break
      warn "域名格式不正确，请重新输入"
    done
    local def=$CFG_tls_mode; [[ -z ${_CFG_EXISTING:-} ]] && def=letsencrypt
    ask_choice CFG_tls_mode "需要 TLS（HTTPS）吗？" "$def" \
      "letsencrypt|需要 — 自动申请并续期 Let's Encrypt 免费证书（推荐，要求 80/443 端口公网可达）" \
      "custom|需要 — 使用我自己的证书文件" \
      "selfsigned|需要 — 自签证书（浏览器会提示不受信任）" \
      "none|不需要 — 仅 HTTP（不建议用于公网）"
  else
    CFG_domain=''
    ask CFG_server_address "通过哪个 IP 访问本机？" "${CFG_server_address:-$(detect_primary_ip)}"
    local def=$CFG_tls_mode; [[ $def == letsencrypt ]] && def=none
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

  title "2/5 访问鉴权（API Key）"
  echo "  开启后：调用 API 需要带 Authorization: Bearer <API Key>，打开管理界面需要输入访问密钥。"
  if ask_yn "是否开启 API Key 鉴权？（暴露到公网时强烈建议开启）" "$([[ $CFG_auth_enabled == false ]] && echo n || echo y)"; then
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

  title "3/5 大模型（LLM）配置"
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
      echo "  提示：Ollama 装在本机时请用 host.docker.internal 访问，并让 Ollama 监听 0.0.0.0。"
      local d=$CFG_llm_base_url; [[ $d == *11434* ]] || d=http://host.docker.internal:11434/v1
      ask CFG_llm_base_url "Ollama 地址" "$d"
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

  title "4/5 数据库"
  ask_choice CFG_db_mode "PostgreSQL 数据库用哪一个？" "$CFG_db_mode" \
    "internal|内置 — 在本机一并部署 PostgreSQL + pgvector，密码自动生成（推荐）" \
    "external|外部 — 连接已有的 PostgreSQL（需已安装 pgvector 扩展）"
  if [[ $CFG_db_mode == external ]]; then
    while true; do
      ask_secret CFG_db_external_url "连接串 postgresql://用户:密码@主机:5432/库名（输入不回显）" "$CFG_db_external_url"
      [[ $CFG_db_external_url =~ ^postgres(ql)?:// ]] && break; warn "需要以 postgresql:// 开头"
    done
    CFG_backup_enabled=false
  fi

  title "5/5 其他"
  while true; do
    ask CFG_install_dir "安装与数据目录" "$CFG_install_dir"
    [[ $CFG_install_dir == /* && $CFG_install_dir != / ]] && break; warn "请输入绝对路径"
  done
  CFG_install_dir=${CFG_install_dir%/}
  ask CFG_hindsight_version "Hindsight 版本（latest 或具体版本号，生产环境建议固定版本）" "$CFG_hindsight_version"
  if [[ $CFG_db_mode == internal ]]; then
    if ask_yn "是否开启数据库每日自动备份？" "$([[ $CFG_backup_enabled == false ]] && echo n || echo y)"; then
      CFG_backup_enabled=true
      while true; do
        ask CFG_backup_time "每天几点备份（HH:MM）" "$CFG_backup_time"
        [[ $CFG_backup_time =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] && break; warn "格式应为 HH:MM"
      done
      while true; do
        ask CFG_backup_retention_days "备份保留天数" "$CFG_backup_retention_days"
        [[ $CFG_backup_retention_days =~ ^[1-9][0-9]*$ ]] && break; warn "请输入正整数"
      done
    else
      CFG_backup_enabled=false
    fi
  fi
  if ask_yn "若系统防火墙（ufw / firewalld）已启用，是否自动放行所需端口？" "$([[ $CFG_manage_firewall == false ]] && echo n || echo y)"; then
    CFG_manage_firewall=true
  else
    CFG_manage_firewall=false
  fi
}

print_summary() {
  title "配置确认"
  local tls_desc db_desc auth_desc llm_desc
  case $CFG_tls_mode in
    letsencrypt) tls_desc="Let's Encrypt 自动证书" ;;
    custom)      tls_desc="自带证书（${CFG_tls_cert_file}）" ;;
    selfsigned)  tls_desc="自签证书" ;;
    none)        tls_desc="不启用（仅 HTTP）" ;;
  esac
  if [[ $CFG_db_mode == internal ]]; then db_desc="内置 PostgreSQL + pgvector"; else db_desc="外部 PostgreSQL"; fi
  if [[ $CFG_auth_enabled == true ]]; then auth_desc="开启（API Key：$(mask "$CFG_api_key")）"; else auth_desc="${C_YELLOW}关闭${C_RESET}"; fi
  llm_desc="${CFG_llm_provider} / ${CFG_llm_model:-默认模型}"
  [[ -n $CFG_llm_base_url ]] && llm_desc+=" @ ${CFG_llm_base_url}"
  cat <<EOF
  访问地址     $(cfg_public_url)
  TLS          ${tls_desc}
  鉴权         ${auth_desc}
  大模型       ${llm_desc}（Key：$(mask "$CFG_llm_api_key")）
  数据库       ${db_desc}
  安装目录     ${CFG_install_dir}
  版本         ${CFG_hindsight_version}
  自动备份     $([[ $CFG_backup_enabled == true ]] && echo "每天 ${CFG_backup_time}，保留 ${CFG_backup_retention_days} 天" || echo "关闭")
  防火墙放行   $([[ $CFG_manage_firewall == true ]] && echo "是" || echo "否")
EOF
}

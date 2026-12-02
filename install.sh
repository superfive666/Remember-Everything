#!/usr/bin/env bash
# Hindsight + PostgreSQL all-in-one installer.
#
#   sudo ./install.sh                     交互式安装 / 更新
#   sudo ./install.sh --init-config       生成完整配置文件 config.yml，手工编辑
#   sudo ./install.sh -y                  按 config.yml 无人值守安装
#   sudo ./install.sh --restore-from F    部署并从备份 / 迁移包恢复数据
#
set -Eeuo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/common.sh
source "$ROOT_DIR/scripts/lib/common.sh"
# shellcheck source=scripts/lib/os.sh
source "$ROOT_DIR/scripts/lib/os.sh"
# shellcheck source=scripts/lib/preflight.sh
source "$ROOT_DIR/scripts/lib/preflight.sh"
# shellcheck source=scripts/lib/wizard.sh
source "$ROOT_DIR/scripts/lib/wizard.sh"

CONFIG_FILE="$ROOT_DIR/config.yml"
ASSUME_YES=false
CONFIG_ONLY=false
INIT_CONFIG=false
RESTORE_FROM=''
SETS=()
EXTRA_ANSIBLE_ARGS=()

usage() {
  cat <<EOF
用法: sudo ./install.sh [选项] [-- 传给 ansible-playbook 的参数]

  -c, --config FILE      使用指定的配置文件（默认：${ROOT_DIR}/config.yml）
      --init-config      生成包含全部参数（标明必填/可选）的配置文件后退出，供手工编辑
      --set 键=值        设置一个配置项并写入配置文件，可重复使用。适合脚本和自动化工具，
                         例如 --set deploy_mode=compose --set llm_api_key=sk-xxx
  -y, --yes              无人值守：不提问，直接按配置文件部署
      --config-only      只运行问答并生成配置文件，不部署
      --restore-from SRC 部署完成后从备份恢复。SRC 可以是本地备份文件、
                         hsctl export 生成的迁移包（.tar.gpg），或 s3://latest
  -h, --help             显示帮助

三种配置方式：
  1) 直接运行，按提示回答关键问题（其余参数取默认值）
  2) --init-config 生成 config.yml，编辑后用 -y 部署
  3) 两者结合：先问答，再编辑 config.yml 调整高级参数，重新执行
再次运行会以现有配置为默认值，可用于修改配置或升级版本。
EOF
}

ORIG_ARGS=("$@")
while (( $# )); do
  case $1 in
    -c|--config) [[ $# -ge 2 ]] || die "--config 需要一个文件路径"; CONFIG_FILE=$2; shift 2 ;;
    --init-config) INIT_CONFIG=true; shift ;;
    --set) [[ $# -ge 2 && $2 == *=* ]] || die "--set 的格式是 --set 键=值"; SETS+=("$2"); shift 2 ;;
    -y|--yes) ASSUME_YES=true; shift ;;
    --config-only) CONFIG_ONLY=true; shift ;;
    --restore-from) [[ $# -ge 2 ]] || die "--restore-from 需要一个备份来源"; RESTORE_FROM=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; EXTRA_ANSIBLE_ARGS=("$@"); break ;;
    *) usage >&2; die "未知参数：$1" ;;
  esac
done

if [[ $EUID -ne 0 ]]; then
  if have sudo; then
    info "需要 root 权限，正在通过 sudo 重新执行 ..."
    exec sudo -E bash "$0" "${ORIG_ARGS[@]}"
  fi
  die "请使用 root 用户或 sudo 执行本脚本"
fi

trap 'err "安装在第 ${LINENO} 行中断（退出码 $?）。修正问题后可直接重新执行，本脚本可重复运行。"' ERR

cat <<EOF
${C_BOLD}
  Hindsight 一体机部署工具
  Hindsight（AI 记忆系统）+ PostgreSQL（pgvector + AGE）+ nginx / 自动证书
${C_RESET}
EOF

cfg_init_defaults

# Apply --set key=value pairs on top of whatever is loaded.
apply_sets() {
  local kv key
  for kv in "${SETS[@]}"; do
    key=${kv%%=*}
    [[ -n ${CFG_TYPE[$key]:-} ]] || die "--set：未知的配置项 ${key}（全部配置项见 config.example.yml）"
    printf -v "CFG_${key}" '%s' "${kv#*=}"
  done
}

# ---- --init-config ---------------------------------------------------------
if [[ $INIT_CONFIG == true ]]; then
  [[ -f $CONFIG_FILE ]] && die "${CONFIG_FILE} 已存在。要重新生成请先移走它；要修改请直接编辑"
  apply_sets
  cfg_save "$CONFIG_FILE"
  ok "已生成配置文件：${CONFIG_FILE}"
  cat <<EOF
  文件里列出了全部可配置参数，每项标有 [必填] / [按需] / [可选]。
  至少需要填写：deploy_mode、llm_provider、llm_api_key；有域名时再填 domain_ui / domain_api / tls_mode。
  编辑完成后执行：sudo ./install.sh -y
EOF
  exit 0
fi

(( BASH_VERSINFO[0] >= 4 )) || die "需要 bash 4 及以上版本"
detect_os
preflight_system

# ---- restore source --------------------------------------------------------
RESTORE_PASSPHRASE=${HS_PASSPHRASE:-}
if [[ -n $RESTORE_FROM && $RESTORE_FROM != s3://* ]]; then
  [[ -r $RESTORE_FROM ]] || die "找不到备份文件：${RESTORE_FROM}"
  RESTORE_FROM=$(readlink -f "$RESTORE_FROM")
  if [[ $RESTORE_FROM == *.gpg && -z $RESTORE_PASSPHRASE ]]; then
    ask_secret RESTORE_PASSPHRASE "备份文件已加密，请输入口令（输入不回显）"
    [[ -n $RESTORE_PASSPHRASE ]] || die "口令不能为空"
  fi
  # A migration bundle carries the config of the machine it came from.
  if [[ $RESTORE_FROM == *.tar.gpg && ! -f $CONFIG_FILE ]]; then
    if ! have gpg; then
      info "安装 gpg（解密迁移包需要）..."
      if [[ $OS_FAMILY == debian ]]; then _pkg _apt update || true; _pkg _apt install -y --no-install-recommends gnupg || die "安装 gnupg 失败"
      else _pkg _dnf install -y gnupg2 || die "安装 gnupg2 失败"; fi
    fi
    info "从迁移包中取出原机器的配置作为默认值 ..."
    ( umask 077
      gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 3 -d "$RESTORE_FROM" 3<<<"$RESTORE_PASSPHRASE" \
        | tar -xO config.yml >"$CONFIG_FILE" ) \
      || { rm -f "$CONFIG_FILE"; die "解密失败：口令错误或文件损坏"; }
    ok "已取出配置：${CONFIG_FILE}（域名、IP、数据盘等与原机器不同的项请在接下来的问答中修改）"
  fi
fi

# ---- configuration -------------------------------------------------------
if [[ -f $CONFIG_FILE ]]; then
  info "读取已有配置：${CONFIG_FILE}"
  cfg_load "$CONFIG_FILE"
  _CFG_EXISTING=1
elif [[ $ASSUME_YES == true && ${#SETS[@]} -eq 0 ]]; then
  die "无人值守模式需要配置文件：请先执行 sudo ./install.sh --init-config 并填写，或用 --set 键=值 直接给出配置"
fi
apply_sets

if [[ $ASSUME_YES == false && ! -t 0 && -z ${HS_WIZARD_STDIN:-} ]] && ! { : </dev/tty; } 2>/dev/null; then
  die "当前没有可交互的终端。请先执行 --init-config 生成并填写 config.yml，再用 -y 无人值守部署"
fi

if [[ $ASSUME_YES == false ]]; then
  while true; do
    run_wizard
    cfg_finalize
    cfg_validate || { warn "请重新填写"; continue; }
    print_summary
    ask_yn "确认以上配置并开始部署？（选 n 重新填写）" y && break
  done
else
  cfg_finalize
  cfg_validate || die "请修正 ${CONFIG_FILE} 后重试"
  print_summary
fi

if [[ -f $CONFIG_FILE ]]; then cp -pf "$CONFIG_FILE" "${CONFIG_FILE}.bak"; fi
cfg_save "$CONFIG_FILE"
ok "配置已保存：${CONFIG_FILE}（权限 600，含密钥，请妥善保管）"
[[ $ASSUME_YES == false ]] && echo "  其余高级参数（软件源镜像、离线镜像包、K3s、端口等）可直接编辑该文件后重新执行。"

if [[ $CONFIG_ONLY == true ]]; then
  info "已按 --config-only 生成配置，未执行部署。部署请运行：sudo ./install.sh -y"
  exit 0
fi

[[ -d /opt/hindsight-installer/venv/bin ]] && export PATH="/opt/hindsight-installer/venv/bin:$PATH"

# The proxy must be in effect before anything is downloaded.
if [[ -n $CFG_http_proxy ]]; then
  export http_proxy=$CFG_http_proxy HTTP_PROXY=$CFG_http_proxy
  export https_proxy=${CFG_https_proxy:-$CFG_http_proxy} HTTPS_PROXY=${CFG_https_proxy:-$CFG_http_proxy}
  export no_proxy=$CFG_no_proxy NO_PROXY=$CFG_no_proxy
  info "已启用出站代理：${CFG_http_proxy}"
fi

[[ -n $CFG_pip_index_url ]] && export PIP_INDEX_URL=$CFG_pip_index_url
bootstrap_packages
preflight_config

# ---- deploy --------------------------------------------------------------
title "安装 Ansible"
ensure_ansible

title "开始部署（首次需要下载数 GB 的镜像或软件包，请耐心等待）"
export ANSIBLE_CONFIG="$ROOT_DIR/ansible/ansible.cfg"
ANSIBLE_ARGS=(-e "@${CONFIG_FILE}" -e "config_file_path=${CONFIG_FILE}" -e "ansible_python_interpreter=$(system_python)")
if [[ -n $RESTORE_FROM ]]; then ANSIBLE_ARGS+=(-e "restore_from=${RESTORE_FROM}"); fi
if [[ -n $RESTORE_PASSPHRASE ]]; then export HS_PASSPHRASE=$RESTORE_PASSPHRASE; fi
cd "$ROOT_DIR/ansible"
ansible-playbook site.yml "${ANSIBLE_ARGS[@]}" "${EXTRA_ANSIBLE_ARGS[@]}"

# ---- result --------------------------------------------------------------
UI_URL=$(cfg_url ui); API_URL=$(cfg_url api)
title "部署完成"
cat <<EOF
  管理界面     ${UI_URL}/
  API 地址     ${API_URL}/v1/...        健康检查：${API_URL}/health
  MCP 地址     ${API_URL}/mcp/<bank_id>/
EOF
if [[ $CFG_auth_enabled == true ]]; then
  cat <<EOF
  API Key      ${CFG_api_key}
               调用时加请求头  Authorization: Bearer <API Key>
  界面访问密钥 ${CFG_ui_access_key}
EOF
else
  warn "鉴权未开启，请勿把该地址暴露到公网"
fi
[[ $CFG_tls_mode == selfsigned ]] && echo "  注意         自签证书不受浏览器信任；客户端可导入 /etc/nginx/hindsight-certs/fullchain.pem"
cat <<EOF

  运维命令（任意目录）：
    hsctl status            查看状态          hsctl logs       查看日志
    hsctl backup            立即备份          hsctl list       列出备份
    hsctl restore <来源>    从备份恢复        hsctl export     一键打包迁移（AES-256 加密）
  修改配置 / 升级：编辑 ${CONFIG_FILE} 或重新执行 sudo ./install.sh
  卸载：sudo ./uninstall.sh
EOF

#!/usr/bin/env bash
# Hindsight + PostgreSQL all-in-one installer.
#
#   sudo ./install.sh                     交互式安装 / 更新
#   sudo ./install.sh --config my.yml -y  无人值守安装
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
EXTRA_ANSIBLE_ARGS=()

usage() {
  cat <<EOF
用法: sudo ./install.sh [选项] [-- 传给 ansible-playbook 的参数]

  -c, --config FILE   使用指定的配置文件（默认：${ROOT_DIR}/config.yml）
  -y, --yes           无人值守：不提问，直接按配置文件部署
      --config-only   只运行问答并生成配置文件，不部署
  -h, --help          显示帮助

首次运行会逐项提问并把答案保存到配置文件；再次运行会以现有配置为默认值，
可用于修改配置或升级版本。配置文件字段说明见 config.example.yml。
EOF
}

ORIG_ARGS=("$@")
while (( $# )); do
  case $1 in
    -c|--config) [[ $# -ge 2 ]] || die "--config 需要一个文件路径"; CONFIG_FILE=$2; shift 2 ;;
    -y|--yes) ASSUME_YES=true; shift ;;
    --config-only) CONFIG_ONLY=true; shift ;;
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
  Hindsight（AI 记忆系统）+ PostgreSQL/pgvector + 自动 HTTPS
${C_RESET}
EOF

detect_os
preflight_system

# ---- configuration -------------------------------------------------------
cfg_init_defaults
if [[ -f $CONFIG_FILE ]]; then
  info "读取已有配置：${CONFIG_FILE}"
  cfg_load "$CONFIG_FILE"
  _CFG_EXISTING=1
elif [[ $ASSUME_YES == true ]]; then
  die "无人值守模式需要配置文件：请先 cp config.example.yml config.yml 并填写，或用 --config 指定"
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

if [[ $CONFIG_ONLY == true ]]; then
  info "已按 --config-only 生成配置，未执行部署。部署请运行：sudo ./install.sh -y"
  exit 0
fi

preflight_config

# ---- deploy --------------------------------------------------------------
title "安装 Ansible"
ensure_ansible

title "开始部署（首次需要下载约 5 GB 镜像，请耐心等待）"
export ANSIBLE_CONFIG="$ROOT_DIR/ansible/ansible.cfg"
cd "$ROOT_DIR/ansible"
ansible-playbook site.yml -e "@${CONFIG_FILE}" "${EXTRA_ANSIBLE_ARGS[@]}"

# ---- result --------------------------------------------------------------
URL=$(cfg_public_url)
title "部署完成"
cat <<EOF
  管理界面     ${URL}/
  API 地址     ${URL}/v1/...        健康检查：${URL}/health
  MCP 地址     ${URL}/mcp/<bank_id>/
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
[[ $CFG_tls_mode == selfsigned ]] && echo "  注意         自签证书不受浏览器信任；客户端需关闭证书校验或导入 ${CFG_install_dir}/data/caddy/caddy/pki/authorities/local/root.crt"
[[ $CFG_tls_mode == letsencrypt ]] && echo "  注意         证书在首次访问前后自动签发，通常需要几十秒"
cat <<EOF

  常用命令（在 ${CFG_install_dir} 目录下执行）：
    docker compose ps                 查看状态
    docker compose logs -f hindsight  查看日志
    docker compose restart            重启
  修改配置 / 升级：重新执行 sudo ./install.sh
  卸载：sudo ./uninstall.sh
EOF

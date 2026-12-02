#!/usr/bin/env bash
# Remove the Hindsight stack. Data is kept unless --purge is given.
#
#   sudo ./uninstall.sh            停止并移除容器，保留数据与备份
#   sudo ./uninstall.sh --purge    连同数据库数据、证书、备份一并删除（不可恢复）
#
set -Eeuo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/common.sh
source "$ROOT_DIR/scripts/lib/common.sh"
# shellcheck source=scripts/lib/wizard.sh
source "$ROOT_DIR/scripts/lib/wizard.sh"

CONFIG_FILE="$ROOT_DIR/config.yml"
PURGE=false
ASSUME_YES=false
INSTALL_DIR=''

while (( $# )); do
  case $1 in
    --purge) PURGE=true; shift ;;
    -y|--yes) ASSUME_YES=true; shift ;;
    -c|--config) [[ $# -ge 2 ]] || die "--config 需要一个文件路径"; CONFIG_FILE=$2; shift 2 ;;
    -d|--dir) [[ $# -ge 2 ]] || die "--dir 需要一个目录"; INSTALL_DIR=$2; shift 2 ;;
    -h|--help) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; echo "  -d, --dir DIR   安装目录（默认读取 config.yml，否则 /opt/hindsight）"; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "请使用 root 用户或 sudo 执行本脚本"

if [[ -z $INSTALL_DIR ]]; then
  cfg_init_defaults
  if [[ -f $CONFIG_FILE ]]; then cfg_load "$CONFIG_FILE"; fi
  INSTALL_DIR=$CFG_install_dir
fi
[[ $INSTALL_DIR == /* && $INSTALL_DIR != / ]] || die "安装目录不合法：${INSTALL_DIR}"
[[ -f $INSTALL_DIR/docker-compose.yml ]] || die "${INSTALL_DIR} 下没有找到 Hindsight 部署（缺少 docker-compose.yml）"

if [[ $PURGE == true ]]; then
  warn "将删除 ${INSTALL_DIR} 下的全部内容，包括数据库数据、证书和备份，且无法恢复。"
  if [[ $ASSUME_YES == false ]]; then
    ask ans "确认请输入 purge"
    [[ $ans == purge ]] || die "已取消"
  fi
elif [[ $ASSUME_YES == false ]]; then
  ask_yn "停止并移除 Hindsight 容器？（数据保留在 ${INSTALL_DIR}/data）" y || die "已取消"
fi

if have systemctl && [[ -f /etc/systemd/system/hindsight-backup.timer ]]; then
  info "移除备份定时器 ..."
  systemctl disable --now hindsight-backup.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/hindsight-backup.timer /etc/systemd/system/hindsight-backup.service
  systemctl daemon-reload || true
fi

info "停止并移除容器 ..."
(cd "$INSTALL_DIR" && docker compose down --remove-orphans)

if [[ $PURGE == true ]]; then
  rm -rf --one-file-system "$INSTALL_DIR"
  ok "已彻底卸载，${INSTALL_DIR} 已删除"
else
  ok "容器已移除。数据仍保留在 ${INSTALL_DIR}，重新执行 install.sh 即可恢复服务"
fi
echo "  说明：Docker 本身和防火墙放行规则未改动；${CONFIG_FILE} 仍保留。"

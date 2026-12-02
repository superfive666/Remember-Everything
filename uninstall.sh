#!/usr/bin/env bash
# Remove the Hindsight deployment. Data is kept unless --purge is given.
#
#   sudo ./uninstall.sh            停止并移除服务，保留数据与备份
#   sudo ./uninstall.sh --purge    连同数据库数据、备份一并删除（不可恢复）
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

while (( $# )); do
  case $1 in
    --purge) PURGE=true; shift ;;
    -y|--yes) ASSUME_YES=true; shift ;;
    -c|--config) [[ $# -ge 2 ]] || die "--config 需要一个文件路径"; CONFIG_FILE=$2; shift 2 ;;
    -h|--help) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done

[[ $EUID -eq 0 ]] || die "请使用 root 用户或 sudo 执行本脚本"

cfg_init_defaults
if [[ -f $CONFIG_FILE ]]; then
  cfg_load "$CONFIG_FILE"
else
  warn "找不到 ${CONFIG_FILE}，按默认配置（compose 模式，/opt/hindsight）卸载"
fi
INSTALL_DIR=$CFG_install_dir
DATA_ROOT=$(cfg_data_dir)
[[ $INSTALL_DIR == /* && $INSTALL_DIR != / ]] || die "安装目录不合法：${INSTALL_DIR}"
[[ $DATA_ROOT == /* && $DATA_ROOT != / ]] || die "数据目录不合法：${DATA_ROOT}"
[[ -d $INSTALL_DIR ]] || die "${INSTALL_DIR} 不存在，没有找到 Hindsight 部署"

if [[ $PURGE == true ]]; then
  warn "将删除 ${INSTALL_DIR} 和 ${DATA_ROOT} 下的全部内容，包括数据库数据和备份，且无法恢复。"
  if [[ $ASSUME_YES == false ]]; then
    ask ans "确认请输入 purge"
    [[ $ans == purge ]] || die "已取消"
  fi
elif [[ $ASSUME_YES == false ]]; then
  ask_yn "停止并移除 Hindsight 服务？（数据保留在 ${DATA_ROOT}）" y || die "已取消"
fi

if have systemctl && [[ -f /etc/systemd/system/hindsight-backup.timer ]]; then
  info "移除备份定时器 ..."
  systemctl disable --now hindsight-backup.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/hindsight-backup.timer /etc/systemd/system/hindsight-backup.service
fi

case $CFG_deploy_mode in
  compose)
    if [[ -f $INSTALL_DIR/docker-compose.yml ]]; then
      info "停止并移除容器 ..."
      (cd "$INSTALL_DIR" && docker compose down --remove-orphans)
    fi
    ;;
  native)
    info "停止并移除 Hindsight 服务 ..."
    systemctl disable --now hindsight-ui hindsight-api >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/hindsight-api.service /etc/systemd/system/hindsight-ui.service
    if [[ $PURGE == true && $CFG_db_mode == internal ]]; then
      info "停止 PostgreSQL ..."
      systemctl disable --now postgresql "postgresql-${CFG_pg_version}" "postgresql@${CFG_pg_version}-main" >/dev/null 2>&1 || true
    fi
    ;;
  k8s)
    export KUBECONFIG=$CFG_kubeconfig
    if have helm; then
      info "卸载 Helm release ..."
      helm uninstall hindsight --namespace "$CFG_k8s_namespace" 2>/dev/null || true
    fi
    if [[ $PURGE == true ]]; then
      kubectl_cmd=(kubectl); [[ $CFG_k8s_install_k3s == true ]] && kubectl_cmd=(k3s kubectl)
      "${kubectl_cmd[@]}" delete namespace "$CFG_k8s_namespace" --ignore-not-found --timeout=120s || true
    fi
    ;;
esac
have systemctl && systemctl daemon-reload 2>/dev/null || true

if [[ -f /etc/nginx/conf.d/hindsight.conf ]]; then
  info "移除 nginx 站点配置 ..."
  rm -f /etc/nginx/conf.d/hindsight.conf
  if nginx -t >/dev/null 2>&1; then nginx -s reload 2>/dev/null || true; fi
fi
rm -f /usr/local/bin/hsctl

if [[ $PURGE == true ]]; then
  rm -rf --one-file-system "$INSTALL_DIR"
  if [[ $DATA_ROOT != "$INSTALL_DIR"/* ]]; then rm -rf --one-file-system "$DATA_ROOT"; fi
  ok "已彻底卸载，${INSTALL_DIR} 与 ${DATA_ROOT} 已删除"
else
  ok "服务已移除。数据仍保留在 ${DATA_ROOT}，重新执行 install.sh 即可恢复服务"
fi
cat <<EOF
  未改动的内容：nginx、Docker / K3s / PostgreSQL 软件包、证书、防火墙规则、数据盘挂载（/etc/fstab）、
  代理设置，以及 ${CONFIG_FILE}。K3s 可用 /usr/local/bin/k3s-uninstall.sh 单独卸载。
EOF

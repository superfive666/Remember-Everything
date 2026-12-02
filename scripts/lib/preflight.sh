#!/usr/bin/env bash
# Pre-flight checks. Hard failures call die; soft problems only warn.
# shellcheck shell=bash

preflight_system() {
  title "环境预检"
  ok "操作系统：${OS_NAME} (${OS_FAMILY}, ${OS_ARCH})"

  [[ -d /run/systemd/system ]] || warn "未检测到 systemd，服务管理与定时备份可能无法正常工作"

  local mem_mb
  mem_mb=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)
  if (( mem_mb < 3500 )); then
    warn "内存 ${mem_mb} MB，偏低。Hindsight 会在本机运行向量和重排模型，建议至少 4 GB"
  else
    ok "内存：${mem_mb} MB"
  fi
}

_check_dns() {
  local domain=$1 resolved mine hit='' a
  resolved=$(getent ahosts "$domain" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ')
  if [[ -z $resolved ]]; then
    warn "域名 ${domain} 目前解析不到任何地址。Let's Encrypt 签发证书前必须先把域名解析到本机公网 IP"
    return 0
  fi
  mine=$( (hostname -I 2>/dev/null; curl -fsS -m 5 https://api.ipify.org 2>/dev/null || true) | tr '\n' ' ')
  for a in $resolved; do [[ " $mine " == *" $a "* ]] && hit=$a; done
  if [[ -n $hit ]]; then
    ok "域名 ${domain} 已解析到本机（${hit}）"
  else
    warn "域名 ${domain} 解析到 ${resolved}，与本机地址（${mine}）不一致。若前面没有 NAT/负载均衡，证书签发会失败"
  fi
}

preflight_config() {
  local probe avail_gb data_dir
  data_dir=$(cfg_data_dir)

  if [[ -n $CFG_data_disk_device ]]; then
    [[ -b $CFG_data_disk_device ]] || die "数据盘 ${CFG_data_disk_device} 不存在或不是块设备（lsblk 可查看磁盘列表）"
    local root_src
    root_src=$(findmnt -no SOURCE / 2>/dev/null || true)
    [[ -n $root_src && $root_src == "${CFG_data_disk_device}"* ]] && die "${CFG_data_disk_device} 是系统盘，不能用作数据盘"
    ok "数据盘：${CFG_data_disk_device}（$(lsblk -dno SIZE "$CFG_data_disk_device" 2>/dev/null | tr -d ' ')）→ ${CFG_data_mount_point}"
  else
    probe=$data_dir
    while [[ ! -d $probe ]]; do probe=$(dirname "$probe"); done
    avail_gb=$(df -Pk "$probe" | awk 'NR==2 {printf "%d", $4/1024/1024}')
    if (( avail_gb < 10 )); then
      warn "${data_dir} 所在磁盘仅剩 ${avail_gb} GB，建议至少 10 GB"
    else
      ok "磁盘空间：${data_dir} 可用 ${avail_gb} GB"
    fi
  fi

  # Ports must be free unless an earlier run of this installer holds them.
  local ports=("$CFG_http_port") p busy=()
  [[ $CFG_tls_mode != none ]] && ports+=("$CFG_https_port")
  [[ $CFG_deploy_mode != k8s ]] && ports+=("$CFG_app_api_port" "$CFG_app_ui_port")
  if have ss; then
    for p in "${ports[@]}"; do
      if ss -Hltn "sport = :$p" 2>/dev/null | grep -q .; then busy+=("$p"); fi
    done
  fi
  if (( ${#busy[@]} )); then
    if [[ -x /usr/local/bin/hsctl ]]; then
      ok "端口 ${busy[*]} 由已有的 Hindsight 部署占用（本次为更新）"
    elif have nginx && [[ " ${busy[*]} " != *" $CFG_app_api_port "* && " ${busy[*]} " != *" $CFG_app_ui_port "* ]]; then
      warn "端口 ${busy[*]} 已被占用（本机已有 nginx）。安装器会新增一个站点配置，不改动已有站点"
    else
      die "端口已被占用：${busy[*]}。请释放端口，或在配置中修改 http_port / https_port / app_api_port / app_ui_port"
    fi
  else
    ok "端口可用：${ports[*]}"
  fi

  if [[ $CFG_tls_mode == letsencrypt ]]; then
    _check_dns "$CFG_domain_ui"
    [[ -n $CFG_domain_api ]] && _check_dns "$CFG_domain_api"
  fi

  if [[ $CFG_tls_mode == custom ]]; then
    [[ -r $CFG_tls_cert_file ]] || die "找不到证书文件：${CFG_tls_cert_file}"
    [[ -r $CFG_tls_key_file ]]  || die "找不到私钥文件：${CFG_tls_key_file}"
    ok "自带证书文件存在"
  fi

  if [[ -n $CFG_images_archive ]]; then
    [[ -r $CFG_images_archive ]] || die "找不到离线镜像包：${CFG_images_archive}"
    ok "离线镜像包：${CFG_images_archive}"
  fi
  return 0
}

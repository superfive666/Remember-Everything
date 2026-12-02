#!/usr/bin/env bash
# Pre-flight checks. Hard failures call die; soft problems only warn.
# shellcheck shell=bash

preflight_system() {
  title "环境预检"
  ok "操作系统：${OS_NAME} (${OS_FAMILY}, ${OS_ARCH})"

  [[ -d /run/systemd/system ]] || warn "未检测到 systemd，Docker 服务与定时备份可能无法正常工作"

  local mem_mb
  mem_mb=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)
  if (( mem_mb < 3500 )); then
    warn "内存 ${mem_mb} MB，偏低。Hindsight 会在本机运行向量和重排模型，建议至少 4 GB"
  else
    ok "内存：${mem_mb} MB"
  fi
}

preflight_config() {
  local dir=$CFG_install_dir probe=$CFG_install_dir avail_gb
  while [[ ! -d $probe ]]; do probe=$(dirname "$probe"); done
  avail_gb=$(df -Pk "$probe" | awk 'NR==2 {printf "%d", $4/1024/1024}')
  if (( avail_gb < 10 )); then
    warn "${dir} 所在磁盘仅剩 ${avail_gb} GB，建议至少 10 GB（镜像约 5 GB，外加数据库数据）"
  else
    ok "磁盘空间：${dir} 可用 ${avail_gb} GB"
  fi

  # Ports must be free unless our own stack already holds them.
  local ports=("$CFG_http_port" "$CFG_app_api_port" "$CFG_app_ui_port") p busy=()
  [[ $CFG_tls_mode != none ]] && ports+=("$CFG_https_port")
  if have ss; then
    for p in "${ports[@]}"; do
      if ss -Hltn "sport = :$p" 2>/dev/null | grep -q .; then busy+=("$p"); fi
    done
  fi
  if (( ${#busy[@]} )); then
    if have docker && docker ps --format '{{.Label "com.docker.compose.project"}}' 2>/dev/null | grep -qx hindsight; then
      ok "端口 ${busy[*]} 由已有的 Hindsight 部署占用（本次为更新）"
    else
      die "端口已被占用：${busy[*]}。请释放端口，或在配置中修改 http_port / https_port / app_api_port / app_ui_port"
    fi
  else
    ok "端口可用：${ports[*]}"
  fi

  if [[ $CFG_tls_mode == letsencrypt ]]; then
    local resolved
    resolved=$(getent ahosts "$CFG_domain" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ')
    if [[ -z $resolved ]]; then
      warn "域名 ${CFG_domain} 目前解析不到任何地址。Let's Encrypt 签发证书前必须先把域名解析到本机公网 IP"
    else
      local mine
      mine=$( (hostname -I 2>/dev/null; curl -fsS -m 5 https://api.ipify.org 2>/dev/null || true) | tr '\n' ' ')
      local hit='' a
      for a in $resolved; do [[ " $mine " == *" $a "* ]] && hit=$a; done
      if [[ -n $hit ]]; then
        ok "域名 ${CFG_domain} 已解析到本机（${hit}）"
      else
        warn "域名 ${CFG_domain} 解析到 ${resolved}，与本机地址（${mine}）不一致。若前面没有 NAT/负载均衡，证书签发会失败"
      fi
    fi
  fi

  if [[ $CFG_tls_mode == custom ]]; then
    [[ -r $CFG_tls_cert_file ]] || die "找不到证书文件：${CFG_tls_cert_file}"
    [[ -r $CFG_tls_key_file ]]  || die "找不到私钥文件：${CFG_tls_key_file}"
    ok "自带证书文件存在"
  fi
}

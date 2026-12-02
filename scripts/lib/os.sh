#!/usr/bin/env bash
# OS detection: sets OS_ID, OS_VERSION, OS_NAME, OS_FAMILY (debian|rhel), OS_ARCH.
# shellcheck shell=bash

detect_os() {
  [[ -r /etc/os-release ]] || die "无法识别操作系统：缺少 /etc/os-release"
  # shellcheck disable=SC1091
  OS_ID=$(. /etc/os-release && printf '%s' "${ID:-}")
  # shellcheck disable=SC1091
  OS_VERSION=$(. /etc/os-release && printf '%s' "${VERSION_ID:-}")
  # shellcheck disable=SC1091
  OS_NAME=$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-$ID}")
  local like
  # shellcheck disable=SC1091
  like=$(. /etc/os-release && printf '%s' "${ID_LIKE:-}")
  OS_ARCH=$(uname -m)

  case " $OS_ID $like " in
    *" ubuntu "*|*" debian "*)                 OS_FAMILY=debian ;;
    *" rhel "*|*" centos "*|*" fedora "*)      OS_FAMILY=rhel ;;
    *) die "不支持的系统：${OS_NAME}。目前支持 Ubuntu/Debian 系与 RHEL/Rocky/Alma/CentOS Stream 系。" ;;
  esac

  local major=${OS_VERSION%%.*}
  case $OS_ID in
    ubuntu) [[ $OS_VERSION == 22.04 || $OS_VERSION == 24.04 ]] || warn "${OS_NAME} 未经完整验证（已验证：Ubuntu 22.04 / 24.04），继续尝试。" ;;
    rhel|rocky|almalinux|centos|ol) [[ $major == 8 || $major == 9 ]] || warn "${OS_NAME} 未经完整验证（已验证：RHEL 系 8 / 9），继续尝试。" ;;
    *) warn "${OS_NAME} 未经完整验证，将按 ${OS_FAMILY} 系处理。" ;;
  esac

  case $OS_ARCH in
    x86_64|aarch64) ;;
    *) die "不支持的 CPU 架构：${OS_ARCH}（支持 x86_64 / aarch64）" ;;
  esac
}

# Run a package-manager command quietly; show its output only if it fails.
_pkg() {
  local log
  log=$(mktemp)
  if "$@" >"$log" 2>&1; then rm -f "$log"; return 0; fi
  tail -n 15 "$log" >&2
  rm -f "$log"
  return 1
}

_apt() { DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 -o Acquire::Retries=3 "$@"; }
_dnf() { if have dnf; then dnf "$@"; else yum "$@"; fi; }

# A freshly created cloud VM is often still running cloud-init and unattended
# upgrades, which hold the package manager lock. Wait instead of failing.
wait_for_system() {
  if have cloud-init; then
    info "等待 cloud-init 初始化完成 ..."
    timeout 600 cloud-init status --wait >/dev/null 2>&1 || true
  fi
  if [[ $OS_FAMILY == debian ]]; then
    local waited=0
    while pgrep -x -u 0 'apt|apt-get|dpkg|unattended-upgr' >/dev/null 2>&1; do
      (( waited == 0 )) && info "系统正在自动更新软件包，等待其完成（最多 10 分钟）..."
      sleep 5; waited=$((waited + 5))
      (( waited >= 600 )) && { warn "等待超时，继续尝试"; break; }
    done
  fi
  return 0
}

# Nothing is assumed about the machine beyond bash and a package manager:
# install the handful of basic tools the installer itself relies on.
bootstrap_packages() {
  title "准备基础环境"
  # Ansible refuses to run without a UTF-8 locale; minimal images default to POSIX.
  export LANG=C.UTF-8 LC_ALL=C.UTF-8
  wait_for_system

  local missing=() cmd pkg
  if [[ $OS_FAMILY == debian ]]; then
    have apt-get || die "找不到 apt-get，无法安装依赖"
    _pkg _apt update || warn "apt-get update 失败（见上方输出），继续尝试；若后续安装失败请检查软件源或代理配置"
    # command -> package
    for cmd in python3:python3 curl:curl gpg:gnupg ip:iproute2 ss:iproute2 lsblk:util-linux findmnt:util-linux \
               openssl:openssl tar:tar gzip:gzip pgrep:procps getent:libc-bin; do
      have "${cmd%%:*}" || missing+=("${cmd#*:}")
    done
    [[ -e /etc/ssl/certs/ca-certificates.crt ]] || missing+=(ca-certificates)
    python3 -c 'import apt' >/dev/null 2>&1 || missing+=(python3-apt)
    if (( ${#missing[@]} )); then
      mapfile -t missing < <(printf '%s\n' "${missing[@]}" | sort -u)
      info "安装缺少的基础软件包：${missing[*]}"
      _pkg _apt install -y --no-install-recommends "${missing[@]}" \
        || die "基础软件包安装失败（见上方输出）。请检查软件源；不能直连外网时在 config.yml 里配置 http_proxy"
    fi
  else
    have dnf || have yum || die "找不到 dnf / yum，无法安装依赖"
    # curl is skipped when curl-minimal already provides it (the two conflict).
    for cmd in curl:curl gpg:gnupg2 ip:iproute ss:iproute lsblk:util-linux findmnt:util-linux \
               openssl:openssl tar:tar gzip:gzip pgrep:procps-ng getent:glibc-common; do
      have "${cmd%%:*}" || missing+=("${cmd#*:}")
    done
    [[ -e /etc/pki/tls/certs/ca-bundle.crt ]] || missing+=(ca-certificates)
    [[ -x /usr/libexec/platform-python ]] || have python3 || missing+=(python3)
    if (( ${#missing[@]} )); then
      mapfile -t missing < <(printf '%s\n' "${missing[@]}" | sort -u)
      info "安装缺少的基础软件包：${missing[*]}"
      _pkg _dnf install -y "${missing[@]}" \
        || die "基础软件包安装失败（见上方输出）。RHEL 请确认系统已注册订阅；不能直连外网时在 config.yml 里配置 http_proxy"
    fi
    # Ansible needs the SELinux bindings of the system Python on SELinux hosts.
    if have getenforce && [[ $(getenforce 2>/dev/null) != Disabled ]]; then
      _pkg _dnf install -y python3-libselinux || warn "python3-libselinux 安装失败，SELinux 开启时部署可能出错"
    fi
  fi
  ok "基础环境就绪"
}

# The interpreter Ansible modules run under on this machine: the distribution's
# own Python, which is the one that has the apt / dnf / SELinux bindings.
system_python() {
  if [[ -x /usr/libexec/platform-python ]]; then echo /usr/libexec/platform-python
  elif [[ -x /usr/bin/python3 ]]; then echo /usr/bin/python3
  else command -v python3; fi
}

_ansible_usable() {
  have ansible-playbook || return 1
  # Reject very old releases (Ubuntu 20.04's 2.9 and similar).
  local v
  v=$(ansible-playbook --version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+' | head -n1)
  [[ -n $v ]] || return 1
  (( ${v%%.*} > 2 || ( ${v%%.*} == 2 && ${v#*.} >= 12 ) ))
}

# Install ansible-core from the distribution repos; fall back to a private venv.
ensure_ansible() {
  if _ansible_usable; then
    ok "Ansible 已安装：$(ansible-playbook --version | head -n1)"
    return 0
  fi
  info "正在安装 Ansible ..."
  if [[ $OS_FAMILY == debian ]]; then
    _apt install -y ansible-core >/dev/null 2>&1 || true
  else
    _dnf install -y ansible-core >/dev/null 2>&1 || true
  fi
  if ! _ansible_usable; then
    warn "系统软件源中没有可用的 Ansible，改用独立 Python 虚拟环境安装"
    local venv=/opt/hindsight-installer/venv py=python3 spec='ansible-core'
    if [[ $OS_FAMILY == debian ]]; then
      _pkg _apt install -y python3-venv python3-pip || die "安装 python3-venv 失败（见上方输出），请检查软件源与网络"
    else
      # RHEL 8's default Python (3.6) is too old for a current Ansible, and its
      # platform Python needs an Ansible release that still supports 3.6 targets.
      if [[ ${OS_VERSION%%.*} == 8 ]]; then
        _pkg _dnf install -y python3.12 python3.12-pip || _pkg _dnf install -y python3.11 python3.11-pip \
          || die "安装 Python 3.11/3.12 失败（见上方输出），请检查软件源与网络"
        if have python3.12; then py=python3.12; else py=python3.11; fi
        spec='ansible-core>=2.15,<2.17'
      else
        _pkg _dnf install -y python3 python3-pip || die "安装 python3 失败（见上方输出），请检查软件源与网络"
      fi
    fi
    rm -rf "$venv"
    "$py" -m venv "$venv" || die "创建 Python 虚拟环境失败"
    "$venv/bin/pip" install -q --upgrade pip >/dev/null 2>&1 || true
    _pkg "$venv/bin/pip" install "$spec" || die "通过 pip 安装 ansible-core 失败（见上方输出）；可在环境变量 PIP_INDEX_URL 中指定 pip 镜像后重试"
    export PATH="$venv/bin:$PATH"
    hash -r
  fi
  _ansible_usable || die "Ansible 安装失败，请手动安装 ansible-core（2.12 及以上）后重试"
  ok "Ansible 安装完成：$(ansible-playbook --version | head -n1)"
}

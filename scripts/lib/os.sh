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

# Install ansible-core from the distribution repos; fall back to a private venv.
ensure_ansible() {
  if have ansible-playbook; then
    ok "Ansible 已安装：$(ansible-playbook --version | head -n1)"
    return 0
  fi
  info "正在安装 Ansible ..."
  local pm=dnf; have dnf || pm=yum
  if [[ $OS_FAMILY == debian ]]; then
    export DEBIAN_FRONTEND=noninteractive
    _pkg apt-get update || warn "apt-get update 失败，继续尝试安装"
    apt-get install -y ansible-core >/dev/null 2>&1 \
      || apt-get install -y ansible >/dev/null 2>&1 || true
  else
    "$pm" install -y ansible-core >/dev/null 2>&1 || true
  fi
  if ! have ansible-playbook; then
    warn "系统软件源中没有可用的 Ansible，改用独立 Python 虚拟环境安装"
    local venv=/opt/hindsight-installer/venv
    if [[ $OS_FAMILY == debian ]]; then
      _pkg apt-get install -y python3 python3-venv || die "安装 python3-venv 失败（见上方输出），请检查软件源与网络"
    else
      _pkg "$pm" install -y python3 python3-pip || die "安装 python3 失败（见上方输出），请检查软件源与网络"
    fi
    python3 -m venv "$venv" || die "创建 Python 虚拟环境失败"
    "$venv/bin/pip" install -q --upgrade pip >/dev/null 2>&1 || true
    _pkg "$venv/bin/pip" install ansible-core || die "通过 pip 安装 ansible-core 失败（见上方输出）"
    export PATH="$venv/bin:$PATH"
  fi
  have ansible-playbook || die "Ansible 安装失败，请手动安装 ansible-core 后重试"
  ok "Ansible 安装完成：$(ansible-playbook --version | head -n1)"
}

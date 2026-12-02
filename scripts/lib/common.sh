#!/usr/bin/env bash
# Shared helpers: logging, prompts, secrets, YAML quoting.
# shellcheck shell=bash

if [[ -t 1 ]]; then
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[36m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'; C_RESET=$'\033[0m'
else
  C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_BOLD=''; C_DIM=''; C_RESET=''
fi

info()  { printf '%s\n' "${C_BLUE}[*]${C_RESET} $*"; }
ok()    { printf '%s\n' "${C_GREEN}[✓]${C_RESET} $*"; }
warn()  { printf '%s\n' "${C_YELLOW}[!]${C_RESET} $*" >&2; }
err()   { printf '%s\n' "${C_RED}[✗]${C_RESET} $*" >&2; }
die()   { err "$*"; exit 1; }
title() { printf '\n%s\n' "${C_BOLD}== $* ==${C_RESET}"; }

# Read one line of user input. Works when the script itself is piped
# (curl | bash) by falling back to the controlling terminal.
_read_line() {
  local __var=$1 __silent=${2:-}
  local __line=''
  if [[ -t 0 || -n ${HS_WIZARD_STDIN:-} ]]; then
    if [[ -n $__silent ]]; then IFS= read -r -s __line || true; echo; else IFS= read -r __line || true; fi
  else
    if [[ -n $__silent ]]; then IFS= read -r -s __line </dev/tty || true; echo; else IFS= read -r __line </dev/tty || true; fi
  fi
  # Trim surrounding whitespace.
  __line="${__line#"${__line%%[![:space:]]*}"}"
  __line="${__line%"${__line##*[![:space:]]}"}"
  printf -v "$__var" '%s' "$__line"
}

# ask VAR "question" [default]
ask() {
  local __var=$1 __q=$2 __def=${3:-} __ans
  if [[ -n $__def ]]; then
    printf '%s' "${C_BOLD}?${C_RESET} ${__q} ${C_DIM}[${__def}]${C_RESET}: "
  else
    printf '%s' "${C_BOLD}?${C_RESET} ${__q}: "
  fi
  _read_line __ans
  printf -v "$__var" '%s' "${__ans:-$__def}"
}

# ask_secret VAR "question" [current] — input hidden; Enter keeps the current value.
ask_secret() {
  local __var=$1 __q=$2 __cur=${3:-} __ans
  if [[ -n $__cur ]]; then
    printf '%s' "${C_BOLD}?${C_RESET} ${__q} ${C_DIM}[回车保留现有值]${C_RESET}: "
  else
    printf '%s' "${C_BOLD}?${C_RESET} ${__q}: "
  fi
  _read_line __ans silent
  printf -v "$__var" '%s' "${__ans:-$__cur}"
}

# ask_yn "question" default(y|n) — returns 0 for yes.
ask_yn() {
  local __q=$1 __def=${2:-y} __ans __hint='Y/n'
  [[ $__def == n ]] && __hint='y/N'
  while true; do
    printf '%s' "${C_BOLD}?${C_RESET} ${__q} ${C_DIM}[${__hint}]${C_RESET}: "
    _read_line __ans
    __ans=${__ans:-$__def}
    case ${__ans,,} in
      y|yes|是) return 0 ;;
      n|no|否)  return 1 ;;
      *) warn "请输入 y 或 n" ;;
    esac
  done
}

# ask_choice VAR "question" default "value|label" ...
ask_choice() {
  local __var=$1 __q=$2 __def=$3; shift 3
  local __opts=("$@") __i __ans __defidx=1
  printf '%s\n' "${C_BOLD}?${C_RESET} ${__q}"
  for __i in "${!__opts[@]}"; do
    [[ ${__opts[$__i]%%|*} == "$__def" ]] && __defidx=$((__i + 1))
    printf '    %d) %s\n' "$((__i + 1))" "${__opts[$__i]#*|}"
  done
  while true; do
    printf '  请选择 %s: ' "${C_DIM}[${__defidx}]${C_RESET}"
    _read_line __ans
    __ans=${__ans:-$__defidx}
    if [[ $__ans =~ ^[0-9]+$ ]] && (( __ans >= 1 && __ans <= ${#__opts[@]} )); then
      printf -v "$__var" '%s' "${__opts[$((__ans - 1))]%%|*}"
      return 0
    fi
    warn "请输入 1-${#__opts[@]} 之间的数字"
  done
}

# Alphanumeric secret (safe in URLs, env files and YAML).
gen_secret() {
  local len=${1:-32} s=''
  while (( ${#s} < len )); do
    s+=$(head -c 256 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' || true)
  done
  printf '%s' "${s:0:len}"
}

# Emit a YAML double-quoted scalar.
yaml_quote() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  printf '"%s"' "$s"
}

mask() {
  local s=$1
  if (( ${#s} == 0 )); then printf '(未设置)';
  elif (( ${#s} <= 8 )); then printf '********';
  else printf '%s…%s' "${s:0:4}" "${s: -2}"; fi
}

have() { command -v "$1" >/dev/null 2>&1; }

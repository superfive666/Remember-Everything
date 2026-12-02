#!/usr/bin/env bash
# Publish the images this installer needs to your own registry, or pack them
# into one file for machines that cannot reach the public registries.
# Run it on any machine that has Docker and can reach the public registries.
#
#   scripts/mirror-images.sh push registry.example.com/hindsight [选项]
#   scripts/mirror-images.sh save hindsight-images.tar.gz        [选项]
#
#   --version V      Hindsight 版本（默认 latest；离线包和 k8s 建议写具体版本号）
#   --pg-version N   PostgreSQL 大版本（默认 17）
#   --k8s            同时包含 Helm chart 用到的 hindsight-api / hindsight-control-plane 镜像
#   --source PREFIX  上游镜像前缀（默认 images.hindsight.ai）
#
# 之后在目标机器的 config.yml 里填写：
#   push → image_registry: "registry.example.com/hindsight"
#   save → images_archive: "/path/to/hindsight-images.tar.gz"
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
die() { echo "mirror-images: $*" >&2; exit 1; }

action=${1:-}; target=${2:-}
[[ $action == push || $action == save ]] && [[ -n $target ]] || { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
shift 2

version=latest; pg_version=17; k8s=false; source_prefix=images.hindsight.ai
while (( $# )); do
  case $1 in
    --version) version=$2; shift 2 ;;
    --pg-version) pg_version=$2; shift 2 ;;
    --k8s) k8s=true; shift ;;
    --source) source_prefix=${2%/}; shift 2 ;;
    *) die "未知参数：$1" ;;
  esac
done
command -v docker >/dev/null || die "需要 docker"

apps=(hindsight)
[[ $k8s == true ]] && apps+=(hindsight-api hindsight-control-plane)

echo "==> 构建 PostgreSQL 镜像（pgvector + AGE）: hindsight-postgres:${pg_version}"
docker build --build-arg "PG_VERSION=${pg_version}" -t "hindsight-postgres:${pg_version}" "$ROOT_DIR/images/postgres"

for app in "${apps[@]}"; do
  echo "==> 拉取 ${source_prefix}/${app}:${version}"
  docker pull "${source_prefix}/${app}:${version}"
done

if [[ $action == push ]]; then
  target=${target%/}
  for app in "${apps[@]}"; do
    docker tag "${source_prefix}/${app}:${version}" "${target}/${app}:${version}"
    docker push "${target}/${app}:${version}"
  done
  docker tag "hindsight-postgres:${pg_version}" "${target}/hindsight-postgres:${pg_version}"
  docker push "${target}/hindsight-postgres:${pg_version}"
  cat <<EOF

完成。目标机器的 config.yml 填写：
  image_registry: "${target}"
  hindsight_version: "${version}"
  pg_version: ${pg_version}
EOF
else
  images=("hindsight-postgres:${pg_version}")
  for app in "${apps[@]}"; do images+=("${source_prefix}/${app}:${version}"); done
  echo "==> 打包 ${images[*]}"
  docker save "${images[@]}" | gzip >"$target"
  cat <<EOF

完成：${target} ($(du -h "$target" | cut -f1))
把它拷到目标机器，config.yml 填写：
  images_archive: "/path/to/$(basename "$target")"
  hindsight_version: "${version}"
  pg_version: ${pg_version}
EOF
fi

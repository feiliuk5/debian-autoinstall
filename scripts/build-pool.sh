#!/bin/bash
# 在 debian:trixie 容器内执行：从 Debian 镜像下载全部需要的 .deb 到 /pool
# 用法：bash build-pool.sh <pool_dir> <packages_file>
set -euo pipefail
POOL="${1:-/pool}"
LIST="${2:-/packages.list}"
export DEBIAN_FRONTEND=noninteractive

cat > /etc/apt/sources.list <<'EOF'
deb http://deb.debian.org/debian trixie main contrib non-free non-free-firmware
EOF
rm -f /etc/apt/sources.list.d/*.sources 2>/dev/null || true
# docker 镜像自带清理钩子，会删 /var/cache/apt/archives，这里必须去掉
rm -f /etc/apt/apt.conf.d/docker-clean

apt-get update -qq
PKGS=$(sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$LIST" | grep -v '^$' | tr '\n' ' ')
echo "[pool] installing $(echo $PKGS | wc -w) packages: $PKGS"
apt-get install -y -o Dir::Cache::archives="$POOL" $PKGS
rm -rf "$POOL/partial" "$POOL/lock"
dpkg-query -W -f='${Package} ${Version}\n' | sort > "$POOL/PACKAGES.txt"
echo "[pool] debs: $(ls -1 "$POOL"/*.deb | wc -l), size: $(du -sm "$POOL" | cut -f1) MB"

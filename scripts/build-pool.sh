#!/bin/bash
# 在 debian:<suite> 容器内执行：从 Debian 镜像下载全部需要的 .deb 到 /pool
# 用法：bash build-pool.sh <pool_dir> <packages_file>
set -euo pipefail
POOL="${1:-/pool}"
LIST="${2:-/packages.list}"
SUITE="${SUITE:-trixie}"
export DEBIAN_FRONTEND=noninteractive

cat > /etc/apt/sources.list <<EOF
deb http://deb.debian.org/debian ${SUITE} main contrib non-free non-free-firmware
EOF
rm -f /etc/apt/sources.list.d/*.sources 2>/dev/null || true
# docker 镜像自带清理钩子，会删 /var/cache/apt/archives，这里必须去掉
rm -f /etc/apt/apt.conf.d/docker-clean

apt-get update -qq
USER_PKGS=$(sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$LIST" | grep -v '^$' | tr '\n' ' ')
# Debian 没有 task-standard 元包：standard 任务 = 所有 Priority: standard 的包
STANDARD=$(apt-cache dumpavail | awk -v RS="" '{p="";a="";pr=""; for(i=1;i<=NF;i++){ if($i=="Package:") p=$(i+1); else if($i=="Architecture:") a=$(i+1); else if($i=="Priority:") pr=$(i+1)} if(pr=="standard" && (a=="amd64"||a=="all")) print p}' | sort -u | tr '\n' ' ')
PKGS="$STANDARD $USER_PKGS"
# 提前检查追加的包在 Debian 镜像里是否存在（例如误填了 tailscale / frp 这类不在 Debian 里的软件），
# 给出比 apt 的 "Unable to locate package" 更直白的提示
MISSING=""
for p in $USER_PKGS; do
  [ -n "$(apt-cache show "$p" 2>/dev/null | head -n1)" ] || MISSING="$MISSING $p"
done
if [ -n "$MISSING" ]; then
  echo "[pool] 这些包在 Debian 镜像里找不到：$MISSING"
  echo "[pool] 提示：frp / tailscale / headscale 请勾选 profile 开关（第三方源提供），虚包请改填真实包名"
  exit 1
fi
echo "[pool] standard=$(echo $STANDARD | wc -w) user=$(echo $USER_PKGS | wc -w)"
echo "[pool] installing: $PKGS"
apt-get install -y -o Dir::Cache::archives="$POOL" $PKGS
rm -rf "$POOL/partial" "$POOL/lock"
dpkg-query -W -f='${Package} ${Version}\n' | sort > "$POOL/PACKAGES.txt"
echo "[pool] debs: $(ls -1 "$POOL"/*.deb | wc -l), size: $(du -sm "$POOL" | cut -f1) MB"

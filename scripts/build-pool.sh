#!/bin/bash
# 在 debian:<suite> 容器内执行：从 Debian 镜像下载全部需要的 .deb 到 /pool
# 用法：bash build-pool.sh <pool_dir> <packages_file>
#
# 要点：不能依赖容器里「已经装了什么」来决定下载哪些包——官方 debian:<suite>
# 镜像自带安全更新版本的 base 包（例如 bookworm 镜像的 perl-base 已是
# 5.36.0-7+deb12u4，而 bookworm 主线还是 u3），只开 debian 源会直接依赖冲突；
# 而且容器已装的包不会进池，池就不自洽。这里统一：
#   1) 源用 ${SUITE} + ${SUITE}-updates + ${SUITE}-security（与官方镜像一致）
#   2) 用一个空的 dpkg status 解析依赖（当作什么都没装），把完整依赖闭包
#      全部 --download-only 到 /pool，保证目标机离线安装时池是自洽的。
set -euo pipefail
POOL="${1:-/pool}"
LIST="${2:-/packages.list}"
SUITE="${SUITE:-trixie}"
export DEBIAN_FRONTEND=noninteractive
mkdir -p "$POOL"

cat > /etc/apt/sources.list <<EOF
deb http://deb.debian.org/debian ${SUITE} main contrib non-free non-free-firmware
deb http://deb.debian.org/debian ${SUITE}-updates main contrib non-free non-free-firmware
deb http://deb.debian.org/debian-security ${SUITE}-security main contrib non-free non-free-firmware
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

# 用空 status 文件解析：忽略容器内已装包，按纯依赖闭包下载全部 .deb
EMPTY_STATUS=/tmp/empty-dpkg-status
: > "$EMPTY_STATUS"
apt-get install -y --download-only \
  -o Dir::State::status="$EMPTY_STATUS" \
  -o Dir::Cache::archives="$POOL" \
  $PKGS
rm -rf "$POOL/partial" "$POOL/lock"
: > "$POOL/PACKAGES.txt"
for f in "$POOL"/*.deb; do
  dpkg-deb -f "$f" Package Version >> "$POOL/PACKAGES.txt"
done
sort -o "$POOL/PACKAGES.txt" "$POOL/PACKAGES.txt"
echo "[pool] debs: $(ls -1 "$POOL"/*.deb | wc -l), size: $(du -sm "$POOL" | cut -f1) MB"

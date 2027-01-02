#!/bin/bash
# 在 --privileged 的 debian:<suite> 容器里执行：
# 用官方 debootstrap 造一个与安装器一致的 base（required+important），
# 只挂 /pool 这个本地源，dry-run 安装目标系统的全部包 —— 验证离线池自洽。
# 环境变量 PACKAGES：空格分隔的包名列表；SUITE：bookworm / trixie（默认 trixie）
set -euo pipefail
SUITE="${SUITE:-trixie}"
echo "[verify] SUITE=$SUITE PACKAGES=$PACKAGES"
export DEBIAN_FRONTEND=noninteractive

apt-get update -qq
apt-get install -y -qq debootstrap >/dev/null

ROOTFS=/rootfs
rm -rf "$ROOTFS"
debootstrap --arch=amd64 "$SUITE" "$ROOTFS" http://deb.debian.org/debian >/dev/null

rm -f "$ROOTFS/etc/apt/sources.list"
rm -f "$ROOTFS"/etc/apt/sources.list.d/* 2>/dev/null || true
mkdir -p "$ROOTFS/etc/apt/sources.list.d"
rm -rf "$ROOTFS/opt/deb-pool"
cp -a /pool "$ROOTFS/opt/deb-pool"
echo "deb [trusted=yes] file:/opt/deb-pool ./" > "$ROOTFS/etc/apt/sources.list.d/offline.list"

mount -t proc proc "$ROOTFS/proc" 2>/dev/null || true

chroot "$ROOTFS" apt-get update -qq -o APT::Get::List-Cleanup=0
STANDARD=$(chroot "$ROOTFS" apt-cache dumpavail | awk -v RS="" '{p="";a="";pr=""; for(i=1;i<=NF;i++){ if($i=="Package:") p=$(i+1); else if($i=="Architecture:") a=$(i+1); else if($i=="Priority:") pr=$(i+1)} if(pr=="standard" && (a=="amd64"||a=="all")) print p}' | sort -u | tr '\n' ' ')
echo "[verify] standard=$(echo $STANDARD | wc -w) requested=$(echo $PACKAGES | wc -w)"
if ! chroot "$ROOTFS" apt-get install -s -y $STANDARD $PACKAGES >/tmp/sim.log 2>&1; then
  echo "[verify] FAILED: 离线池不自洽，apt dry-run 报错："
  tail -n 40 /tmp/sim.log
  exit 1
fi
echo "[verify] OK: 离线池自洽，dry-run 通过，将安装 $(grep -c '^Inst ' /tmp/sim.log) 个包"

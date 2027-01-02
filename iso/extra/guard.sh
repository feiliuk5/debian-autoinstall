#!/bin/sh
# 运行时机：partman/early_command —— 分区器启动前、任何写盘动作之前。
# 规则（越简单越不容易出错）：
#   1) 启动方式自动跟随：UEFI 启动就装 UEFI，BIOS(传统) 启动就装 BIOS，不需要配置；
#   2) 自动排除「正在运行安装器的启动介质」所在的整块盘（U 盘刻录的安装盘 / 光驱都不算目标盘）；
#   3) 排除启动盘后，剩下的硬盘必须恰好 1 块才继续（主板硬盘、USB 硬盘都算候选）。
#   任一条件不满足：打印原因与候选清单、等 30 秒、强制关机，绝不碰磁盘。
# 校验通过后才设置 partman-auto/disk 与 grub-installer/bootdev。

GUARD_LOG=/var/log/autoinstall-guard.log

msg() {
  echo "$*" >>"$GUARD_LOG" 2>/dev/null || true
  echo "$*" >/dev/tty1 2>/dev/null || true
  echo "$*" >/dev/console 2>/dev/null || true
}

fail() {
  msg "================================================================"
  msg "[guard] 已中止安装：$*"
  msg "[guard] 未对任何磁盘做写入。30 秒后自动关机。"
  msg "================================================================"
  sleep 30
  poweroff -f
  exit 1
}

size_mb() { # $1=/dev/sdX → 约多少 MB
  s=$(cat "/sys/block/$(basename "$1")/size" 2>/dev/null || echo 0)
  echo $((s / 2048))
}

. /cdrom/extra/flags 2>/dev/null || true
ALLOW_REINSTALL=${ALLOW_REINSTALL:-0}

# 1) 启动方式：自动跟随（UEFI / BIOS）
if [ -d /sys/firmware/efi ]; then
  BOOT_MODE=uefi
else
  BOOT_MODE=bios
fi

# 2) 找出启动介质（安装器把光盘/U 盘镜像挂在 /cdrom 等位置）所在的整块盘，后面从候选里排除
BOOT_SRC=""
for mp in /cdrom /media/cdrom /media/cdrom0 /run/live/medium; do
  while read -r dev mnt rest; do
    if [ "$mnt" = "$mp" ]; then BOOT_SRC="$dev"; break; fi
  done < /proc/mounts
  if [ -n "$BOOT_SRC" ]; then break; fi
done
[ -n "$BOOT_SRC" ] || fail "无法判断启动介质挂载在哪个块设备（/proc/mounts 里找不到 /cdrom），为避免误写磁盘已中止安装。"

BOOT_DISK=""
SRC_BASE=$(basename "$BOOT_SRC")
if [ -f "/sys/class/block/$SRC_BASE/partition" ]; then
  # 分区（如 /dev/sdb1、/dev/nvme0n1p1）→ 取它所在的整盘
  BOOT_DISK=$(basename "$(dirname "$(readlink -f "/sys/class/block/$SRC_BASE" 2>/dev/null || true)")" 2>/dev/null || true)
else
  # 整盘设备（如 /dev/sr0、/dev/sdb）本身就是启动介质
  BOOT_DISK="$SRC_BASE"
fi
[ -n "$BOOT_DISK" ] || fail "无法判断启动介质所在的磁盘（源设备 $BOOT_SRC），为避免误写磁盘已中止安装。"

# 3) 候选硬盘 = 所有磁盘 - 启动介质所在盘
DISKS=""
for d in $(list-devices disk 2>/dev/null); do
  b=$(basename "$d")
  if [ "$b" = "$BOOT_DISK" ]; then
    msg "[guard] 已排除启动介质所在磁盘：$d"
    continue
  fi
  DISKS="$DISKS $d"
done

# 4) 必须恰好 1 块候选硬盘
set -- $DISKS
if [ "$#" -eq 0 ]; then
  fail "除了启动介质（$BOOT_DISK）之外，没有检测到任何可安装的硬盘。请接好硬盘（主板硬盘或 USB 硬盘均可）后重新安装。"
fi
if [ "$#" -ne 1 ]; then
  LIST=""
  for d in $DISKS; do
    LIST="$LIST
    $d（约 $(size_mb "$d") MB）"
  done
  fail "检测到 $# 块候选硬盘，规则要求恰好 1 块（启动盘 $BOOT_DISK 已自动排除）。候选：$LIST
    请只保留一块要装系统的硬盘（主板硬盘或 USB 硬盘都行），其余硬盘先拔掉，再重新启动安装。"
fi
DISK="$1"

# 5) 目标盘上已有分区/文件系统（旧系统、旧数据盘等，UEFI 旧盘的 ESP 也是 vfat）→ 默认拒绝，防误清；
#    确实要清空重装时把 profile 里的 ALLOW_REINSTALL 改为 1
if [ "$ALLOW_REINSTALL" != "1" ]; then
  HAS_FS=""
  for p in $(list-devices partition 2>/dev/null); do
    case "$p" in
      "$DISK"*) ;;
      *) continue ;;
    esac
    t=""
    if command -v blkid >/dev/null 2>&1; then
      t=$(blkid -o value -s TYPE "$p" 2>/dev/null || true)
    elif command -v busybox >/dev/null 2>&1; then
      t=$(busybox blkid "$p" 2>/dev/null | sed -n 's/.*TYPE="\([^"]*\)".*/\1/p')
    fi
    if [ -n "$t" ]; then
      HAS_FS="$HAS_FS $p($t)"
    fi
  done
  [ -z "$HAS_FS" ] || fail "磁盘 $DISK 上已有分区/文件系统：$HAS_FS（很可能是旧系统或存有数据），默认拒绝清盘；确实要清空重装，请把 profile 里的 ALLOW_REINSTALL 改为 1 后重新构建镜像。"
fi

# 6) 设置自动分区与 GRUB 的目标盘（UEFI / BIOS 由安装器按当前启动方式自动选择）
debconf-set partman-auto/disk "$DISK"
debconf-set grub-installer/bootdev "$DISK"
msg "[guard] 检查通过：目标盘 $DISK（$BOOT_MODE 启动；启动介质 $BOOT_SRC / 所在盘 $BOOT_DISK 已排除；仅此 1 块候选硬盘，继续安装）"

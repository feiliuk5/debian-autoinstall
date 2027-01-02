#!/bin/sh
# 运行时机：partman/early_command —— 分区器启动前、任何写盘动作之前。
# 规则（越简单越不容易出错）：
#   1) 启动方式自动跟随：UEFI 启动就装 UEFI，BIOS(传统) 启动就装 BIOS，不需要配置；
#   2) 自动排除「正在运行安装器的启动介质」所在的整块盘（U 盘刻录的安装盘 / 光驱都不算目标盘）；
#   3) 排除启动盘后，剩下的硬盘必须恰好 1 块才继续（主板硬盘、USB 硬盘都算候选）。
# 任一条件不满足：不写盘、不自动关机；用安装器的对话框把原因显示在屏幕上并一直停住，由用户自己关机。
# 校验通过后才设置 partman-auto/disk 与 grub-installer/bootdev。

GUARD_LOG=/var/log/autoinstall-guard.log
STOP_FILE=/tmp/autoinstall-stop.txt
HERE=$(dirname "$0")

msg() {
  echo "$*" >>"$GUARD_LOG" 2>/dev/null || true
  echo "$*" >/dev/tty1 2>/dev/null || true
  echo "$*" >/dev/console 2>/dev/null || true
}

# $1 = 英文原因。屏幕提示一律英文：文本安装器（newt）的控制台字体没有中文字形，中文会变成乱码。
fail() {
  echo "[guard] 已中止安装：$1" >>"$GUARD_LOG" 2>/dev/null || true
  {
    echo "Installation stopped before writing to any disk."
    echo
    printf '%s\n' "$1"
  } > "$STOP_FILE"
  # 弹出原因对话框并停住；正常不返回，万一返回也绝不继续往下写盘
  sh "$HERE/stop-screen.sh" "$STOP_FILE" "Installation stopped"
  while :; do sleep 3600; done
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
[ -n "$BOOT_SRC" ] || fail "Cannot determine which block device holds the installation medium (no /cdrom mount found in /proc/mounts). To avoid writing to the wrong disk, installation stopped."

BOOT_DISK=""
SRC_BASE=$(basename "$BOOT_SRC")
if [ -f "/sys/class/block/$SRC_BASE/partition" ]; then
  # 分区（如 /dev/sdb1、/dev/nvme0n1p1）→ 取它所在的整盘
  BOOT_DISK=$(basename "$(dirname "$(readlink -f "/sys/class/block/$SRC_BASE" 2>/dev/null || true)")" 2>/dev/null || true)
else
  # 整盘设备（如 /dev/sr0、/dev/sdb）本身就是启动介质
  BOOT_DISK="$SRC_BASE"
fi
[ -n "$BOOT_DISK" ] || fail "Cannot determine the whole disk that holds the installation medium (source device: $BOOT_SRC). To avoid writing to the wrong disk, installation stopped."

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
  fail "No installable hard disk was found besides the boot medium (disk $BOOT_DISK). Connect the disk you want to install Debian on (an internal disk or a USB disk), then boot the installer again."
fi
if [ "$#" -ne 1 ]; then
  LIST=""
  for d in $DISKS; do
    LIST="$LIST
- $d (about $(size_mb "$d") MB)"
  done
  fail "Found $# candidate disks, but exactly 1 is required. The disk holding the boot medium ($BOOT_DISK) was excluded automatically. Candidates:$LIST

Keep only the disk you want to install Debian on (unplug the others), then boot the installer again."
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
  if [ -n "$HAS_FS" ]; then
    fail "Disk $DISK already contains partitions/filesystems:$HAS_FS
This looks like an existing system or a disk with data, so the installer refuses to erase it by default.

To erase this disk and reinstall anyway: set ALLOW_REINSTALL=1 in profiles/base/profile.env (or tick 'Allow overwrite/reinstall' in the plugin), rebuild the ISO, then boot it again."
  fi
fi

# 6) 设置自动分区与 GRUB 的目标盘（UEFI / BIOS 由安装器按当前启动方式自动选择）
debconf-set partman-auto/disk "$DISK"
debconf-set grub-installer/bootdev "$DISK"
msg "[guard] 检查通过：目标盘 $DISK（$BOOT_MODE 启动；启动介质 $BOOT_SRC / 所在盘 $BOOT_DISK 已排除；仅此 1 块候选硬盘，继续安装）"

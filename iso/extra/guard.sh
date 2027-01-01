#!/bin/sh
# 运行时机：partman/early_command —— 分区器启动前、任何写盘动作之前。
# 校验通过后才会设置 partman-auto/disk 与 grub-installer/bootdev；
# 任一条件不满足：打印原因、等 30 秒、强制关机，不碰磁盘。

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

. /cdrom/extra/flags 2>/dev/null || true
ALLOW_REINSTALL=${ALLOW_REINSTALL:-0}

# 1) 必须 UEFI 模式启动
[ -d /sys/firmware/efi ] || fail "当前不是 UEFI 模式启动（没有 /sys/firmware/efi）。请从固件启动菜单选择 U 盘的 UEFI 启动项。"

# 2) 找出所有非 USB 的内置磁盘，必须恰好 1 块
DISKS=""
for d in $(list-devices disk 2>/dev/null); do
  base=$(basename "$d")
  link=$(readlink -f "/sys/block/$base" 2>/dev/null || true)
  case "$link" in
    *usb*) continue ;;
  esac
  DISKS="$DISKS $d"
done
set -- $DISKS
[ "$#" -ge 1 ] || fail "没有找到任何内置磁盘。"
[ "$#" -eq 1 ] || fail "内置磁盘数量为 $#（需要恰好 1 块），实际为：$DISKS"

DISK="$1"

# 3) 盘上已有 vfat 分区（通常是旧系统的 EFI 分区）→ 默认拒绝，防误清旧系统
if [ "$ALLOW_REINSTALL" != "1" ]; then
  HAS_VFAT=0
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
    if [ "$t" = "vfat" ]; then
      HAS_VFAT=1
    fi
  done
  [ "$HAS_VFAT" = "0" ] || fail "磁盘 $DISK 上存在 vfat 分区（很可能是旧系统/旧硬盘的 EFI 分区），默认拒绝清盘；确实要清空重装，请把 profile 里的 ALLOW_REINSTALL 改为 1 后重新构建镜像。"
fi

# 4) 设置自动分区与 GRUB 的目标盘
debconf-set partman-auto/disk "$DISK"
debconf-set grub-installer/bootdev "$DISK"
msg "[guard] 检查通过：目标盘 $DISK（UEFI 模式，唯一内置盘，继续安装）"

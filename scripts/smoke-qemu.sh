#!/usr/bin/env bash
# QEMU 冒烟测试：模拟一台单盘、无网络的机器，把 ISO 当光驱插着，全程无人值守，等待安装器自己关机；
# 然后把虚拟磁盘挂起来逐项校验装出来的系统。默认用 OVMF 固件走 UEFI，可用 SMOKE_FIRMWARE=bios 测传统 BIOS 引导。
#
# 用法: bash scripts/smoke-qemu.sh <iso>        （或 ISO=/path/to.iso bash scripts/smoke-qemu.sh）
# 环境变量:
#   SMOKE_WORK             工作目录（默认 ./work-smoke）
#   SMOKE_FIRMWARE         uefi（默认，OVMF）| bios（SeaBIOS 传统引导）
#   SMOKE_TIMEOUT_MINUTES  最长等待分钟数（默认 60）
#   SMOKE_MEM / SMOKE_CPUS / SMOKE_DISK_GB  虚拟机规格（默认 3072 / 4 / 20）
# 依赖: qemu-system-x86_64 qemu-img socat kpartx xorriso blkid od pnmtopng(可选)
set -uo pipefail

ISO="${1:-${ISO:-}}"
[ -n "$ISO" ] && [ -f "$ISO" ] || { echo "用法: $0 <iso>"; exit 2; }
ISO="$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")"

WORK="${SMOKE_WORK:-$PWD/work-smoke}"
TIMEOUT_MIN="${SMOKE_TIMEOUT_MINUTES:-60}"
MEM="${SMOKE_MEM:-3072}"
CPUS="${SMOKE_CPUS:-4}"
DISK_GB="${SMOKE_DISK_GB:-20}"

rm -rf "$WORK"
mkdir -p "$WORK/screens" "$WORK/mnt"
SUMMARY="$WORK/summary.txt"
: > "$SUMMARY"
say() { echo "$*" | tee -a "$SUMMARY"; }

for t in qemu-system-x86_64 qemu-img socat kpartx xorriso blkid; do
  command -v "$t" >/dev/null 2>&1 || { echo "缺少依赖: $t"; exit 2; }
done

# ---------- 0) 从 ISO 里读出这台镜像的 flags 与包清单，用于决定校验项 ----------
say "[smoke] ISO: $ISO ($(du -m "$ISO" | cut -f1) MB)"
xorriso -osirrox on -indev "$ISO" -extract /extra "$WORK/iso-meta" >/dev/null 2>&1 \
  || { echo "无法从 ISO 提取 /extra"; exit 1; }
. "$WORK/iso-meta/flags"
HOSTNAME_EXPECT="${HOSTNAME:-debian}"
USERNAME_EXPECT="${USERNAME:-debian}"
say "[smoke] profile=${PROFILE:-?} debian=${DEBIAN_RELEASE:-?}(${SUITE:-?}) hostname=${HOSTNAME_EXPECT} user=${USERNAME_EXPECT} tailscale=${TAILSCALE:-0} headscale=${HEADSCALE:-0} frp=${FRP:-0} keep_pool=${KEEP_POOL:-0}"

# ---------- 1) 固件与加速方式 ----------
FIRMWARE="${SMOKE_FIRMWARE:-uefi}"
case "$FIRMWARE" in
  uefi|bios) ;;
  *) echo "SMOKE_FIRMWARE 只能是 uefi 或 bios（当前：$FIRMWARE）"; exit 2 ;;
esac
say "[smoke] 启动方式: $FIRMWARE（$([ "$FIRMWARE" = uefi ] && echo OVMF/UEFI || echo SeaBIOS/BIOS)）"

BIOS=""; CODE=""; VARS=""
if [ "$FIRMWARE" = "uefi" ]; then
  for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/ovmf/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.fd; do
    [ -f "$c" ] || continue
    v="${c/CODE/VARS}"
    if [ -f "$v" ]; then CODE="$c"; VARS="$v"; break; fi
  done
  if [ -z "$CODE" ]; then
    for b in /usr/share/ovmf/OVMF.fd /usr/share/OVMF/OVMF.fd /usr/share/OVMF/OVMF_CODE.fd; do
      [ -f "$b" ] && { BIOS="$b"; break; }
    done
  fi
  [ -n "$CODE$BIOS" ] || { echo "找不到 OVMF 固件（apt install ovmf）"; exit 2; }
fi

if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then ACCEL="kvm"; ACCEL_OPTS=(-accel kvm); else ACCEL="tcg"; ACCEL_OPTS=(-accel tcg,thread=multi); fi
say "[smoke] 加速方式: $ACCEL；固件: $([ "$FIRMWARE" = uefi ] && echo "${CODE:-$BIOS}" || echo SeaBIOS)"

QARGS=(-name autoinstall-smoke -machine q35 "${ACCEL_OPTS[@]}" -cpu max -smp "$CPUS" -m "$MEM"
  -rtc base=utc
  -drive "file=$WORK/disk.img,if=virtio,format=raw,cache=unsafe"
  -cdrom "$ISO" -boot order=d,menu=off \
  -netdev user,id=smokenet -device virtio-net-pci,netdev=smokenet
  -display none -vga std -no-reboot
  -device virtio-rng-pci
  -monitor "unix:$WORK/monitor.sock,server,nowait"
  -serial "file:$WORK/serial.log"
  -D "$WORK/qemu-debug.log")
if [ "$FIRMWARE" = "uefi" ]; then
  if [ -n "$BIOS" ]; then
    QARGS+=(-bios "$BIOS")
  else
    cp "$VARS" "$WORK/OVMF_VARS.fd"
    QARGS+=(-drive "if=pflash,format=raw,readonly=on,file=$CODE" -drive "if=pflash,format=raw,file=$WORK/OVMF_VARS.fd")
  fi
fi
qemu-img create -q -f raw "$WORK/disk.img" "${DISK_GB}G"

MON="$WORK/monitor.sock"
shot() { # $1=名字（不带后缀）
  printf 'screendump %s\n' "$WORK/screens/$1.ppm" | timeout 5 socat - "UNIX-CONNECT:$MON" >/dev/null 2>&1 || true
}

# ---------- 2) 启动并等待安装器自动关机 ----------
START=$(date +%s)
DEADLINE=$((START + TIMEOUT_MIN * 60))
say "[smoke] $(date -u +%T) 启动 QEMU（${CPUS} vCPU / ${MEM} MB / 磁盘 ${DISK_GB}G / 无网络 / 光驱=ISO / 虚拟网卡=用户态DHCP）"
qemu-system-x86_64 "${QARGS[@]}" >"$WORK/qemu.log" 2>&1 &
QPID=$!
trap 'kill "$QPID" 2>/dev/null' EXIT

TIMED_OUT=0; IDX=0
while kill -0 "$QPID" 2>/dev/null; do
  now=$(date +%s)
  if [ "$now" -ge "$DEADLINE" ]; then
    TIMED_OUT=1; IDX=$((IDX + 1)); shot "timeout"
    break
  fi
  sleep 15
  kill -0 "$QPID" 2>/dev/null || break
  IDX=$((IDX + 1))
  shot "$(printf '%03d' "$IDX")"
  # 只保留最近 10 张截图
  ls -1 "$WORK/screens"/*.ppm 2>/dev/null | sort | head -n -10 | xargs -r rm -f
done
[ "$TIMED_OUT" = 1 ] && kill "$QPID" 2>/dev/null
wait "$QPID"; QRC=$?
trap - EXIT
END=$(date +%s); DUR=$((END - START))
say "[smoke] QEMU 退出：rc=$QRC，用时 $((DUR / 60))m$((DUR % 60))s，超时=$TIMED_OUT"

to_png() {
  command -v pnmtopng >/dev/null 2>&1 || return 0
  for f in "$WORK/screens"/*.ppm; do
    [ -f "$f" ] || continue
    pnmtopng "$f" > "${f%.ppm}.png" 2>/dev/null && rm -f "$f"
  done
}

if [ "$TIMED_OUT" = 1 ]; then
  to_png
  say "[FAIL] 超时 ${TIMEOUT_MIN} 分钟后安装器仍未关机（卡在某个交互问题或安装失败），最后 10 屏截图已转 PNG。"
  say "---- qemu.log 尾部 ----"; tail -n 15 "$WORK/qemu.log" | tee -a "$SUMMARY"
  exit 1
fi
if [ "$QRC" -ne 0 ]; then
  to_png
  say "[FAIL] QEMU 异常退出（rc=$QRC）。"
  tail -n 15 "$WORK/qemu.log" | tee -a "$SUMMARY"
  exit 1
fi

# ---------- 3) 挂载装好的磁盘做断言 ----------
PASS=0; FAIL=0; FAILED=""
ok()   { PASS=$((PASS + 1)); say "[PASS] $*"; }
bad()  { FAIL=$((FAIL + 1)); FAILED="$FAILED\n  - $*"; say "[FAIL] $*"; }
chk()  { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
sg()   { sudo grep "$@"; }

MAPS="$(sudo kpartx -asv "$WORK/disk.img" 2>/dev/null | awk '{print $3}')"
[ -n "$MAPS" ] || { say "[FAIL] 无法解析虚拟磁盘分区（kpartx 无输出）"; exit 1; }
cleanup_mounts() {
  sudo umount "$WORK/mnt/esp" >/dev/null 2>&1 || true
  sudo umount "$WORK/mnt/root" >/dev/null 2>&1 || true
  sudo kpartx -d "$WORK/disk.img" >/dev/null 2>&1 || true
}
trap cleanup_mounts EXIT

ESP_DEV=""; ROOT_DEV=""; ROOT_FS=""
for m in $MAPS; do
  dev="/dev/mapper/$m"
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -b "$dev" ] && break; sleep 1; done
  t="$(sudo blkid -o value -s TYPE "$dev" 2>/dev/null || true)"
  say "[smoke] 分区 $m 文件系统=${t:-未知}"
  case "$t" in
    vfat) [ -z "$ESP_DEV" ] && ESP_DEV="$dev" ;;
    ext4) [ -z "$ROOT_DEV" ] && ROOT_DEV="$dev" && ROOT_FS="$t" ;;
  esac
done
if [ -z "$ROOT_DEV" ]; then
  say "[FAIL] 磁盘上没有 ext4 根分区（安装器可能根本没分区/没写完）"
  to_png; exit 1
fi
mkdir -p "$WORK/mnt/root" "$WORK/mnt/esp"
sudo mount -o ro,noload "$ROOT_DEV" "$WORK/mnt/root" || { say "[FAIL] 无法挂载根分区"; exit 1; }
[ -n "$ESP_DEV" ] && sudo mount -o ro "$ESP_DEV" "$WORK/mnt/esp" 2>/dev/null

R="$WORK/mnt/root"
E="$WORK/mnt/esp"
STATUS="$R/var/lib/dpkg/status"

say "[smoke] ---- 开始校验装好的系统 ----"
chk "根文件系统为 ext4" test "$ROOT_FS" = "ext4"
if [ "$FIRMWARE" = "uefi" ]; then
  chk "存在 ESP（vfat）分区（UEFI 模式）" test -n "$ESP_DEV"
else
  chk "BIOS 模式不创建 ESP（无 vfat 分区）" test -z "$ESP_DEV"
fi
chk "目标系统已完整安装（/etc/debian_version）" test -s "$R/etc/debian_version"
chk "grub.cfg 已生成" test -s "$R/boot/grub/grub.cfg"
chk "主机名 = $HOSTNAME_EXPECT" sudo grep -qx "$HOSTNAME_EXPECT" "$R/etc/hostname"
chk "用户 $USERNAME_EXPECT 已创建（/etc/passwd）" sudo grep -q "^$USERNAME_EXPECT:" "$R/etc/passwd"
chk "用户 $USERNAME_EXPECT 有密码哈希（/etc/shadow）" sudo sh -c "awk -F: '\$1==\"$USERNAME_EXPECT\"{print \$2}' '$R/etc/shadow' | grep -qE '^\\\$[0-9a-z]+\\\$'"
chk "用户 $USERNAME_EXPECT 属于 sudo 组" sudo sh -c "grep -qE '^sudo:.*[:,]$USERNAME_EXPECT([,:]|\$)' '$R/etc/group'"
chk "root 已锁定（passwd 第二字段为 !/*）" sudo sh -c "awk -F: '\$1==\"root\"{print \$2}' '$R/etc/shadow' | grep -qE '^[!*]'"
chk "locale 已配置 LANG=${LOCALE:-zh_CN.UTF-8}" sudo grep -q "LANG=${LOCALE:-zh_CN.UTF-8}" "$R/etc/default/locale"
chk "已生成 locale 归档" test -s "$R/usr/lib/locale/locale-archive"

chk "有线网卡已写成 DHCP 自适应（/etc/network/interfaces）" sudo sh -c "grep -q 'allow-hotplug' '$R/etc/network/interfaces' && grep -q 'inet dhcp' '$R/etc/network/interfaces'"
chk "loopback 已配置（iface lo inet loopback）" sudo grep -q 'iface lo inet loopback' "$R/etc/network/interfaces"
chk "网络源已写入 debian.sources（清华）" sudo grep -q "${CN_MIRROR_DEBIAN:-mirrors.tuna.tsinghua.edu.cn}" "$R/etc/apt/sources.list.d/debian.sources"
chk "离线临时源 offline.list 已清理" test ! -e "$R/etc/apt/sources.list.d/offline.list"
if [ "${KEEP_POOL:-0}" = "1" ]; then
  chk "离线池已保留在 /opt/autoinstall/pool" test -d "$R/opt/autoinstall/pool"
else
  chk "/opt/autoinstall 已清理" test ! -e "$R/opt/autoinstall"
fi

chk "sshd 服务已 enable" test -L "$R/etc/systemd/system/multi-user.target.wants/ssh.service"
chk "fail2ban 服务已 enable" test -L "$R/etc/systemd/system/multi-user.target.wants/fail2ban.service"

if [ "${FRP:-0}" = "1" ]; then
  chk "frpc 二进制已安装（/usr/local/bin/frpc）" test -x "$R/usr/local/bin/frpc"
  chk "frps 二进制已安装（/usr/local/bin/frps）" test -x "$R/usr/local/bin/frps"
  chk "frpc 二进制大小正常（>10MB）" sudo sh -c "[ \$(stat -c%s '$R/usr/local/bin/frpc' 2>/dev/null || echo 0) -gt 10000000 ]"
fi
if [ "${TAILSCALE:-0}" = "1" ]; then
  chk "tailscale 已安装（dpkg status）" sudo grep -qx "Package: tailscale" "$STATUS"
  chk "tailscale 源 keyring 已放入" test -s "$R/usr/share/keyrings/tailscale-archive-keyring.gpg"
  chk "tailscale.sources 已写入" test -f "$R/etc/apt/sources.list.d/tailscale.sources"
fi
if [ "${HEADSCALE:-0}" = "1" ]; then
  chk "headscale 已安装（dpkg status）" sudo grep -qx "Package: headscale" "$STATUS"
fi

chk "overlay: /etc/frp/frpc.toml.example 已落地" test -f "$R/etc/frp/frpc.toml.example"
chk "overlay: /etc/fail2ban/jail.local 已落地" test -f "$R/etc/fail2ban/jail.local"
chk "overlay: /etc/issue 已落地" test -f "$R/etc/issue"
if [ "$FIRMWARE" = "uefi" ]; then
  chk "fstab 同时含 vfat(ESP) 与 ext4 根" sudo sh -c "grep -q 'vfat' '$R/etc/fstab' && grep -q 'ext4' '$R/etc/fstab'"
  chk "ESP 内有 shimx64.efi" sudo sh -c "find '$E/EFI' -iname 'shimx64.efi*' 2>/dev/null | grep -q ."
  chk "ESP 内有 grubx64.efi" sudo sh -c "find '$E/EFI' -iname 'grubx64.efi' 2>/dev/null | grep -q ."
  chk "ESP 内有 Debian 启动目录 EFI/debian" test -d "$E/EFI/debian"
else
  chk "fstab 仅 ext4 根（BIOS 模式无 vfat）" sudo sh -c "grep -q 'ext4' '$R/etc/fstab' && ! grep -q 'vfat' '$R/etc/fstab'"
  chk "grub-pc 已安装（BIOS 引导加载器）" sudo grep -qx "Package: grub-pc" "$STATUS"
  chk "grub-efi-amd64 未安装（BIOS 模式）" sudo sh -c "! grep -qx 'Package: grub-efi-amd64' '$STATUS'"
  chk "target 有 grub i386-pc 模块" test -d "$R/boot/grub/i386-pc"
  chk "磁盘带 MBR 引导签名（0x55AA）" test "$(od -An -tx1 -j 510 -N 2 "$WORK/disk.img" 2>/dev/null | tr -d ' \n')" = "55aa"
fi

# 包清单里每一个包都必须真的装上
MISSING=""
TOTAL=0
while IFS= read -r pkg; do
  case "$pkg" in ''|'#'*) continue ;; esac
  pkg="$(echo "$pkg" | sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  [ -n "$pkg" ] || continue
  TOTAL=$((TOTAL + 1))
  sudo grep -qx "Package: $pkg" "$STATUS" || MISSING="$MISSING $pkg"
done < "$WORK/iso-meta/chroot-packages"
if [ -z "$MISSING" ]; then ok "包清单全部已安装（共 $TOTAL 个）"; else bad "包清单缺失:$MISSING"; fi
for core in openssh-server locales sudo curl git vim fail2ban; do
  chk "核心包已安装: $core" sudo grep -qx "Package: $core" "$STATUS"
done

say "[smoke] 校验结果：PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -ne 0 ]; then
  to_png
  say "[FAIL] 以下校验未通过：$(printf "$FAILED")"
  say "（截图见 $WORK/screens/*.png，如需人工看清最后一屏）"
  exit 1
fi
rm -rf "$WORK/screens"
say "[OK] 冒烟测试全部通过：无人值守安装 → 自动关机 → 磁盘内容校验一致"
exit 0

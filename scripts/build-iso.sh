#!/usr/bin/env bash
# 注入 preseed/extra，修改 GRUB 菜单（自动模式 + 文本安装器 + 默认项），重建 md5sum.txt，重打包 ISO
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
. config/build.env
. build/extra/flags

ISO_NAME="${ISO_NAME:?缺少 ISO_NAME}"
ISO_SHA256="${ISO_SHA256:-unknown}"
ISO_PATH="${ISO_PATH:-${ISO_CACHE_DIR:-$HOME/iso-cache}/$ISO_NAME}"
[ -f "$ISO_PATH" ] || { echo "ISO 不存在: $ISO_PATH"; exit 1; }

WORK="$ROOT/work"
DIST="$ROOT/dist"
rm -rf "$WORK" "$DIST"
mkdir -p "$WORK/iso-in" "$WORK/iso-mod" "$DIST"

# 1) 解包原盘
echo "[iso] 解包 $ISO_PATH"
if ! xorriso -osirrox on -indev "$ISO_PATH" -extract / "$WORK/iso-in" > "$WORK/xorriso-extract.log" 2>&1; then
  tail -n 20 "$WORK/xorriso-extract.log"; exit 1
fi
chmod -R u+rwX "$WORK/iso-in"

# 2) 注入
cp "$ROOT/build/preseed.cfg" "$WORK/iso-in/preseed.cfg"
cp -a "$ROOT/build/extra" "$WORK/iso-in/extra"

# 3) 修改 GRUB 配置（UEFI 走 boot/grub）；BIOS 的 isolinux 在 3.4 单独处理
PARAMS="auto=true priority=critical preseed/file=/cdrom/preseed.cfg locale=en_US.UTF-8 keymap=us"
PATCHED_LIST="$WORK/patched.txt"; : > "$PATCHED_LIST"
LIST="$( (cd "$WORK/iso-in" && { find boot/grub -type f -name '*.cfg' 2>/dev/null || true; grep -rl 'install.amd/vmlinuz' boot 2>/dev/null || true; } | sort -u) )"
[ -n "$LIST" ] || { echo "未在 ISO 中找到任何 GRUB 配置，无法打补丁"; exit 1; }

while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  f="$WORK/iso-in/$rel"
  # 3.1 图形安装器入口统一换成文本安装器（若文本 initrd 存在）
  if [ -f "$WORK/iso-in/install.amd/initrd.gz" ]; then
    sed -i 's#/install.amd/gtk/initrd\.gz#/install.amd/initrd.gz#g' "$f"
  fi
  # 3.2 菜单超时与默认项
  if grep -q '^set timeout=' "$f"; then sed -i 's/^set timeout=.*/set timeout=2/' "$f"; else sed -i '1i set timeout=2' "$f"; fi
  if grep -q '^set default=' "$f"; then sed -i 's/^set default=.*/set default=0/' "$f"; else sed -i '1i set default=0' "$f"; fi
  # 3.3 内核命令行加上自动安装参数（放在 --- 之前，避免污染已安装系统的内核参数）
  awk -v p="$PARAMS" '
    /^[[:space:]]*linux[[:space:]]/ && index($0, "/install.amd/vmlinuz") > 0 {
      if (index($0, " ---") > 0) sub(/ ---/, " " p " ---"); else $0 = $0 " " p
    }
    { print }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  echo "$rel" >> "$PATCHED_LIST"
done <<< "$LIST"

if [ -f "$WORK/iso-in/install.amd/initrd.gz" ]; then echo "[iso] 文本安装器 /install.amd/initrd.gz 存在，GTK 菜单项已改写为文本模式"; else echo "[iso] 警告：未找到 /install.amd/initrd.gz，保留原 initrd；安装器菜单可能仍是图形版"; fi

if ! grep -rq 'preseed/file=/cdrom/preseed.cfg' "$WORK/iso-in/boot"; then
  echo "GRUB 配置补丁未生效（没找到 /install.amd/vmlinuz 的 linux 行），终止"; exit 1
fi

# 3.4) BIOS 引导（isolinux）：Debian netinst 的 BIOS 菜单默认停在图形安装并等待用户选择，
#      这里直接改写成"无菜单、直接进无人值守文本安装"，与 UEFI 的 GRUB 补丁效果一致。
#      Debian 12/13 的 BIOS 配置都在 ISO 根目录 /isolinux/（也兼容 boot/isolinux/）。
ISOLINUX_DIR=""
for cand in isolinux boot/isolinux; do
  if [ -f "$WORK/iso-in/$cand/isolinux.cfg" ]; then ISOLINUX_DIR="$cand"; break; fi
done
if [ -n "$ISOLINUX_DIR" ]; then
  if [ ! -f "$WORK/iso-in/install.amd/initrd.gz" ]; then
    echo "未找到文本安装器 /install.amd/initrd.gz，无法生成 BIOS 自动安装配置，终止"; exit 1
  fi
  cat > "$WORK/iso-in/$ISOLINUX_DIR/isolinux.cfg" <<EOF
# 由 debian-autoinstall 生成：BIOS 引导直接进入无人值守文本安装（不再显示菜单）
path
prompt 0
timeout 0
default auto
label auto
  kernel /install.amd/vmlinuz
  append $PARAMS vga=788 initrd=/install.amd/initrd.gz --- quiet
EOF
  grep -q 'preseed/file=/cdrom/preseed.cfg' "$WORK/iso-in/$ISOLINUX_DIR/isolinux.cfg" || { echo "BIOS 引导配置生成失败"; exit 1; }
  echo "$ISOLINUX_DIR/isolinux.cfg" >> "$PATCHED_LIST"
  echo "[iso] BIOS 引导配置已改写：/$ISOLINUX_DIR/isolinux.cfg -> 直接自动安装"
else
  echo "警告：ISO 里没找到 isolinux.cfg，输出 ISO 将无法从 BIOS 启动（UEFI 不受影响）"
fi

echo "[iso] 已打补丁的引导配置："; cat "$PATCHED_LIST"

# 4) 重建 md5sum.txt（排除它自己）
echo "[iso] 计算 md5sum.txt"
( cd "$WORK/iso-in" && find . -type f ! -name md5sum.txt -print0 | xargs -0 md5sum ) > "$WORK/iso-in/md5sum.txt"

# 5) 重打包：以原盘为底座 replay 引导布局，再用 -map 覆盖/追加修改过的文件
#    注意不能用 xorriso -update_r 同步目录树：它会把原盘里源树没有的文件全部删掉（含 efi.img/install.amd）
OUT="$DIST/$(basename "${ISO_PATH%.iso}")-autoinstall-${PROFILE}-r${RUN_NUMBER:-local}.iso"
echo "[iso] 重打包 -> $OUT"
MAP_ARGS=(-indev "$ISO_PATH" -outdev "$OUT" -boot_image any replay -overwrite on
  -map "$ROOT/build/preseed.cfg" /preseed.cfg
  -map "$ROOT/build/extra" /extra
  -map "$WORK/iso-in/md5sum.txt" /md5sum.txt)
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  MAP_ARGS+=(-map "$WORK/iso-in/$rel" "/$rel")
done < "$PATCHED_LIST"
if ! xorriso "${MAP_ARGS[@]}" > "$WORK/xorriso-repack.log" 2>&1; then
  tail -n 30 "$WORK/xorriso-repack.log"; exit 1
fi
echo "[iso] xorriso 新增/覆盖条目数: $(grep -c 'Added' "$WORK/xorriso-repack.log" || true)"
tail -n 4 "$WORK/xorriso-repack.log"

# 6.1) 校验产物里真的带上了注入内容与 UEFI 引导（从产物 ISO 里提取回来检查）
POOL_DEBS=$(ls "$ROOT/build/extra/pool"/*.deb | wc -l)
ISO_DEBS=$(xorriso -osirrox on -indev "$OUT" -find /extra/pool -name '*.deb' 2>/dev/null | wc -l)
[ "$ISO_DEBS" -eq "$POOL_DEBS" ] || { echo "产物校验失败：ISO 内 .deb 数 $ISO_DEBS != 离线池 $POOL_DEBS"; exit 1; }
VERIFY="$WORK/verify"; rm -rf "$VERIFY"; mkdir -p "$VERIFY"
if ! xorriso -osirrox on -indev "$OUT" -extract /preseed.cfg "$VERIFY/preseed.cfg" >/dev/null 2>&1; then
  echo "产物校验失败：无法从 ISO 提取 /preseed.cfg"; exit 1
fi
grep -q 'partman/early_command' "$VERIFY/preseed.cfg" || { echo "产物校验失败：ISO 内 preseed.cfg 内容不对"; exit 1; }
grep -q 'preseed/late_command string sh /cdrom/extra/late.sh' "$VERIFY/preseed.cfg" || { echo "产物校验失败：preseed.cfg 的 late_command 未指向 /cdrom/extra/late.sh"; exit 1; }
for f in guard.sh late.sh post.sh stop-screen.sh; do
  [ -f "$ROOT/build/extra/$f" ] || { echo "产物校验失败：build/extra 缺少 $f"; exit 1; }
done
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  mkdir -p "$VERIFY/$(dirname "$rel")"
  if ! xorriso -osirrox on -indev "$OUT" -extract "/$rel" "$VERIFY/$rel" >/dev/null 2>&1; then
    echo "产物校验失败：无法从 ISO 提取 /$rel"; exit 1
  fi
done < "$PATCHED_LIST"
grep -rq 'preseed/file=/cdrom/preseed.cfg' "$VERIFY" || { echo "产物校验失败：ISO 内引导配置未带自动安装参数"; exit 1; }
ELTORITO="$(xorriso -indev "$OUT" -report_el_torito plain 2>/dev/null || true)"
printf '%s\n' "$ELTORITO" | grep -qi 'efi' || { echo "产物校验失败：输出 ISO 缺少 UEFI 引导条目"; exit 1; }
printf '%s\n' "$ELTORITO" | grep -qi 'bios' || { echo "产物校验失败：输出 ISO 缺少 BIOS(El Torito) 引导条目"; exit 1; }
echo "[iso] 产物自检通过：preseed/extra/池(${ISO_DEBS} debs)/GRUB(UEFI)/isolinux(BIOS)/双引导均在位"

# 7) 校验文件与 BUILDINFO
( cd "$DIST" && sha256sum "$(basename "$OUT")" > "$(basename "$OUT").sha256" )
SIZE_MB=$(du -m "$OUT" | cut -f1)
{
  echo "profile: ${PROFILE}"
  echo "profile_desc: ${PROFILE_DESC:-}"
  echo "built_at: $(date -u +%FT%TZ)"
  echo "commit: ${GITHUB_SHA:-local}"
  echo "base_iso: ${ISO_NAME} (sha256: ${ISO_SHA256})"
  echo "iso: $(basename "$OUT")  (${SIZE_MB} MB)"
  echo "packages (${PACKAGES_COUNT:-$(wc -l < build/extra/chroot-packages)}):"
  sed 's/^/  - /' build/extra/chroot-packages
  echo "thirdparty:"
  if [ -f build/thirdparty-versions.txt ]; then sed 's/^/  - /' build/thirdparty-versions.txt; fi
  echo "config:"
  echo "  debian_release: ${DEBIAN_RELEASE:-13}"
  echo "  debian_suite: ${SUITE:-}"
  echo "  boot_mode: auto"
  echo "  disk_rule: exclude-boot-medium+single-candidate"
  echo "  hostname: ${HOSTNAME:-}"
  echo "  username: ${USERNAME:-}"
  echo "  locale: ${LOCALE:-}"
  echo "  timezone: ${TIMEZONE:-}"
  echo "  frp: ${FRP:-0}"
  echo "  tailscale: ${TAILSCALE:-0}"
  echo "  headscale: ${HEADSCALE:-0}"
  echo "  keep_pool: ${KEEP_POOL:-0}"
  echo "  allow_reinstall: ${ALLOW_REINSTALL:-0}"
  echo "  sudo_nopasswd: ${SUDO_NOPASSWD:-0}"
  echo "  extra_packages: ${EXTRA_PACKAGES:-}"
} > "$DIST/BUILDINFO.txt"

echo "[iso] 完成："
ls -lh "$DIST"
cat "$DIST/BUILDINFO.txt"

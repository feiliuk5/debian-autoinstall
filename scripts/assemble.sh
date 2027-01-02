#!/usr/bin/env bash
# 把 profile + 配置组装成 build/ 目录：渲染 preseed、生成 flags 和包清单、拷贝 overlay
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PROFILE="${PROFILE:-base}"
EXTRA_PACKAGES="${EXTRA_PACKAGES:-}"

[ -f "profiles/$PROFILE/profile.env" ] || { echo "profile 不存在: profiles/$PROFILE/profile.env"; exit 1; }

set -a
. config/build.env
. "profiles/$PROFILE/profile.env"
set +a

# profile.env 里的 DEBIAN_RELEASE（12 / 13）决定 suite（bookworm / trixie），再算一次
resolve_debian_suite || exit 1

: "${TAILSCALE:=0}"
: "${HEADSCALE:=0}"
: "${FRP:=0}"
: "${KEEP_POOL:=0}"
: "${ALLOW_REINSTALL:=0}"
: "${SUDO_NOPASSWD:=0}"
: "${USER_FULLNAME:=$USERNAME}"
EXTRA_PACKAGES="${EXTRA_PACKAGES//,/ }"
EXTRA_PACKAGES="${EXTRA_PACKAGES//;/ }"
EXTRA_PACKAGES="${EXTRA_PACKAGES//，/ }"
EXTRA_PACKAGES="${EXTRA_PACKAGES//；/ }"

# 清洗追加安装包，避免在 workflow 输入框里重复填写自带软件把构建搞崩：
# - frp / tailscale / headscale 由 profile 开关提供（包里来自第三方源/GitHub，Debian 镜像里没有），
#   task-ssh-server / task-standard 由脚本自动处理；填进追加列表会让 build-pool 去 Debian 镜像
#   找不存在的包 -> 整个构建失败。这里直接忽略并打印提示。
# - 只接受 Debian 包名字符（小写字母、数字、+ - .），其余非法内容忽略。
# - 重复填写已在清单里的普通包（如 fail2ban / curl）没关系，后面会去重。
EXTRA_RAW="$EXTRA_PACKAGES"
EXTRA_PACKAGES=""
for p in $EXTRA_RAW; do
  lp="$(printf '%s' "$p" | tr 'A-Z' 'a-z')"
  case "$lp" in
    frp|tailscale|headscale|task-ssh-server|task-standard)
      echo "assemble: 忽略追加包 '$p'（这是自带配置：frp/tailscale/headscale 请用 profile 开关，任务包由脚本自动加入）"
      continue ;;
  esac
  if ! printf '%s' "$lp" | grep -Eq '^[a-z0-9][a-z0-9+.-]+$'; then
    echo "assemble: 忽略非法包名 '$p'（只支持 Debian 包名，多个用空格或逗号分隔）"
    continue
  fi
  EXTRA_PACKAGES="$EXTRA_PACKAGES $lp"
done
if [ -n "$EXTRA_PACKAGES" ]; then
  EXTRA_PACKAGES="$(printf '%s\n' $EXTRA_PACKAGES | awk 'NF && !seen[$0]++' | paste -sd ' ' -)"
fi

export TIMEZONE USER_FULLNAME USERNAME
export SUITE="$DEBIAN_SUITE"

# 密码哈希（sha512crypt），不把明文写进 preseed
USER_PASSWORD_HASH="$(openssl passwd -6 "$USER_PASSWORD")"
export USER_PASSWORD_HASH

BUILD="$ROOT/build"
rm -rf "$BUILD"
mkdir -p "$BUILD/extra/pool" "$BUILD/extra/thirdparty" "$BUILD/extra/overlay"

# 1) 渲染 preseed
envsubst '$TIMEZONE $USER_FULLNAME $USERNAME $USER_PASSWORD_HASH $HOSTNAME $SUITE' \
  < preseed/preseed.cfg.tmpl > "$BUILD/preseed.cfg"
if grep -q '\${' "$BUILD/preseed.cfg"; then
  echo "preseed 里仍有未渲染的占位符："
  grep -n '\${' "$BUILD/preseed.cfg"
  exit 1
fi

# 2) 基础 extra 文件
cp iso/extra/guard.sh iso/extra/post.sh iso/extra/late.sh iso/extra/stop-screen.sh "$BUILD/extra/"
cp -a "profiles/$PROFILE/overlay/." "$BUILD/extra/overlay/"

# 2.5) 可选：sudo 免密（flags 传开关，post.sh 装机时写 sudoers.d）
if [ "$SUDO_NOPASSWD" = "1" ]; then
  echo "assemble: sudo 免密已启用（用户 $USERNAME）"
else
  SUDO_NOPASSWD=0
fi

# 3) 运行时 flags（guard.sh / post.sh 会 source）
{
  echo "PROFILE=$PROFILE"
  echo "PROFILE_DESC=\"${PROFILE_DESC:-}\""
  echo "DEBIAN_RELEASE=$DEBIAN_RELEASE"
  echo "SUITE=$DEBIAN_SUITE"
  echo "HOSTNAME=$HOSTNAME"
  echo "USERNAME=$USERNAME"
  echo "TIMEZONE=$TIMEZONE"
  echo "LOCALE=$LOCALE"
  echo "EXTRA_PACKAGES=\"$EXTRA_PACKAGES\""
  echo "KEEP_POOL=$KEEP_POOL"
  echo "ALLOW_REINSTALL=$ALLOW_REINSTALL"
  echo "TAILSCALE=$TAILSCALE"
  echo "HEADSCALE=$HEADSCALE"
  echo "FRP=$FRP"
  echo "SUDO_NOPASSWD=$SUDO_NOPASSWD"
  echo "CN_MIRROR_DEBIAN=$CN_MIRROR_DEBIAN"
  echo "CN_MIRROR_SECURITY=$CN_MIRROR_SECURITY"
} > "$BUILD/extra/flags"

# 4) 包清单
list_pkgs() { sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$@" | grep -v '^$'; }

{
  list_pkgs "profiles/$PROFILE/packages.list"
  echo "$EXTRA_PACKAGES" | tr ' ' '\n'
} | grep -v '^$' | awk '!seen[$0]++' > "$BUILD/extra/packages.list"

# 需要从 Debian 镜像下载进池的包
{
  echo task-ssh-server
  cat "$BUILD/extra/packages.list"
} | awk '!seen[$0]++' > "$BUILD/pool-apt-packages"

# 目标系统最终要安装的全部包（含第三方，由 post.sh / 校验脚本使用）
{
  cat "$BUILD/pool-apt-packages"
  if [ "$TAILSCALE" = "1" ]; then echo tailscale; fi
  if [ "$HEADSCALE" = "1" ]; then echo headscale; fi
} | awk '!seen[$0]++' > "$BUILD/extra/chroot-packages"
cp "$BUILD/extra/chroot-packages" "$BUILD/chroot-packages"

echo "assemble ok: profile=$PROFILE debian=${DEBIAN_RELEASE}(${DEBIAN_SUITE}) mirror-pkgs=$(wc -l < "$BUILD/pool-apt-packages") chroot-pkgs=$(wc -l < "$BUILD/chroot-packages")"

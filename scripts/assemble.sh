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

: "${TAILSCALE:=0}"
: "${HEADSCALE:=0}"
: "${FRP:=0}"
: "${KEEP_POOL:=0}"
: "${ALLOW_REINSTALL:=0}"
: "${ROOT_SSH_PUBKEY:=}"
: "${USER_FULLNAME:=$USERNAME}"
EXTRA_PACKAGES="$(echo "$EXTRA_PACKAGES" | tr ',' ' ')"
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
cp iso/extra/guard.sh iso/extra/post.sh "$BUILD/extra/"
cp -a "profiles/$PROFILE/overlay/." "$BUILD/extra/overlay/"

# 2.5) 可选：root SSH 公钥免密。公钥写到单独文件（避免 flags 里转义问题），flags 只记开关
ROOT_SSH_KEYLOGIN=0
ROOT_SSH_PUBKEY_TRIM="$(printf '%s' "$ROOT_SSH_PUBKEY" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
if [ -n "$ROOT_SSH_PUBKEY_TRIM" ]; then
  case "$ROOT_SSH_PUBKEY_TRIM" in
    ssh-ed25519\ *|ssh-rsa\ *|ecdsa-sha2-nistp256\ *|ecdsa-sha2-nistp384\ *|ecdsa-sha2-nistp521\ *|sk-ssh-ed25519@openssh.com\ *|sk-ecdsa-sha2-nistp256@openssh.com\ *)
      ;;
    *)
      echo "ROOT_SSH_PUBKEY 格式不对：应以 ssh-ed25519 / ssh-rsa / ecdsa-sha2-... 开头" >&2
      exit 1
      ;;
  esac
  printf '%s\n' "$ROOT_SSH_PUBKEY_TRIM" > "$BUILD/extra/root_authorized_keys"
  chmod 0644 "$BUILD/extra/root_authorized_keys"
  ROOT_SSH_KEYLOGIN=1
  echo "assemble: root SSH 公钥免密已启用（1 个公钥）"
fi

# 3) 运行时 flags（guard.sh / post.sh 会 source）
{
  echo "PROFILE=$PROFILE"
  echo "PROFILE_DESC=\"${PROFILE_DESC:-}\""
  echo "SUITE=$DEBIAN_SUITE"
  echo "HOSTNAME=$HOSTNAME"
  echo "USERNAME=$USERNAME"
  echo "TIMEZONE=$TIMEZONE"
  echo "LOCALE=$LOCALE"
  echo "KEEP_POOL=$KEEP_POOL"
  echo "ALLOW_REINSTALL=$ALLOW_REINSTALL"
  echo "TAILSCALE=$TAILSCALE"
  echo "HEADSCALE=$HEADSCALE"
  echo "FRP=$FRP"
  echo "ROOT_SSH_KEYLOGIN=$ROOT_SSH_KEYLOGIN"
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

echo "assemble ok: profile=$PROFILE mirror-pkgs=$(wc -l < "$BUILD/pool-apt-packages") chroot-pkgs=$(wc -l < "$BUILD/chroot-packages")"

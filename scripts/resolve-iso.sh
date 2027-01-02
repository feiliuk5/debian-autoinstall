#!/usr/bin/env bash
# 按 profile 里选的 Debian 版本（12 / 13）解析对应的最新 amd64 netinst 文件名、校验和与下载目录
#   13（trixie）：cdimage 的 current 目录
#   12（bookworm）：cdimage 的 archive 目录（按 12.x.y 分目录，取最新的 12.x.y）
# 输出（GITHUB_OUTPUT）：iso-name / iso-sha256 / iso-base-url
set -euo pipefail
PROFILE="${PROFILE:-base}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# 未通过环境变量指定版本时，从 profile.env 读 DEBIAN_RELEASE
if [ -z "${DEBIAN_RELEASE:-}" ] && [ -f "profiles/$PROFILE/profile.env" ]; then
  set -a
  . "profiles/$PROFILE/profile.env"
  set +a
fi

. config/build.env
resolve_debian_suite || exit 1

case "$DEBIAN_SUITE" in
  trixie)
    BASE_URL="$ISO_BASE_URL"
    ;;
  bookworm)
    # 归档目录形如 .../archive/12.15.0/amd64/iso-cd/；从目录列表取最新的 12.x.y（排除 broken / NEVER-RELEASED）
    VER="$(curl -fsSL --retry 3 "$ISO_ARCHIVE_URL/" \
      | grep -oE 'href="12\.[0-9]+\.[0-9]+/"' \
      | sed -e 's/^href="//' -e 's#/"$##' \
      | sort -V | tail -1)"
    [ -n "$VER" ] || { echo "未在归档目录 $ISO_ARCHIVE_URL 找到 Debian 12.x.y 镜像"; exit 1; }
    BASE_URL="$ISO_ARCHIVE_URL/$VER/amd64/iso-cd"
    ;;
esac

SHA256SUMS="$(curl -fsSL --retry 3 "$BASE_URL/SHA256SUMS")"
LINE="$(printf '%s\n' "$SHA256SUMS" | grep -E "^[0-9a-f]{64}  debian-${DEBIAN_RELEASE}\.[0-9]+\.[0-9]+-amd64-netinst\.iso$" | sort -k2,2 -V | tail -1)"
[ -n "$LINE" ] || { echo "未在 $BASE_URL/SHA256SUMS 中找到 debian-${DEBIAN_RELEASE}.x-amd64-netinst.iso"; exit 1; }
SHA="${LINE%% *}"
NAME="${LINE##* }"
echo "iso-name=$NAME" >> "$GITHUB_OUTPUT"
echo "iso-sha256=$SHA" >> "$GITHUB_OUTPUT"
echo "iso-base-url=$BASE_URL" >> "$GITHUB_OUTPUT"
echo "resolved: Debian $DEBIAN_RELEASE ($DEBIAN_SUITE)  $NAME  sha256=$SHA"
echo "base: $BASE_URL"

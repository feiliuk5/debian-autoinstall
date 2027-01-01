#!/usr/bin/env bash
# 下载第三方软件到 build/extra：
#   tailscale -> pool/ 里的 .deb + thirdparty/tailscale 的 keyring
#   headscale -> pool/ 里的 .deb
#   frp       -> thirdparty/frp/{frpc,frps}（上游只有 tar.gz）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

POOL="$ROOT/build/extra/pool"
TP="$ROOT/build/extra/thirdparty"
VERFILE="$ROOT/build/thirdparty-versions.txt"
: > "$VERFILE"

. "$ROOT/build/extra/flags"

api() {
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    curl -fsSL -H "Accept: application/vnd.github+json" -H "Authorization: Bearer ${GITHUB_TOKEN}" "$1"
  else
    curl -fsSL -H "Accept: application/vnd.github+json" "$1"
  fi
}
asset_url() { # $1=json  $2=python 表达式（变量 d 为 release 对象）
  echo "$1" | python3 -c "import sys,json; d=json.load(sys.stdin); print([a['browser_download_url'] for a in d['assets'] if $2][0])"
}

# ---------- tailscale ----------
if [ "$TAILSCALE" = "1" ]; then
  echo "[3p] tailscale ..."
  curl -fsSL "https://pkgs.tailscale.com/stable/debian/dists/${SUITE}/main/binary-amd64/Packages" -o /tmp/ts-Packages
  TS_PICK=$(awk -v RS="" 'BEGIN{FS="\n"} {v="";f="";a=""; for(i=1;i<=NF;i++){ if($i ~ /^Version: /) v=substr($i,10); if($i ~ /^Filename: /) f=substr($i,11); if($i ~ /^Architecture: /) a=substr($i,15) } if ((a=="amd64"||a=="all") && v!="" && f!="") print v, f}' /tmp/ts-Packages | sort -V | tail -1)
  TS_VER="${TS_PICK%% *}"
  TS_FILE="${TS_PICK##* }"
  [ -n "$TS_VER" ] && [ -n "$TS_FILE" ] || { echo "无法解析 tailscale 包索引"; exit 1; }
  curl -fsSL "https://pkgs.tailscale.com/stable/debian/${TS_FILE}" -o "$POOL/$(basename "$TS_FILE")"
  mkdir -p "$TP/tailscale"
  curl -fsSL "https://pkgs.tailscale.com/stable/debian/${SUITE}.noarmor.gpg" -o "$TP/tailscale/tailscale-archive-keyring.gpg"
  echo "tailscale $TS_VER" >> "$VERFILE"
fi

# ---------- headscale ----------
if [ "$HEADSCALE" = "1" ]; then
  echo "[3p] headscale ..."
  HS_JSON=$(api "https://api.github.com/repos/juanfont/headscale/releases/latest")
  HS_VER=$(echo "$HS_JSON" | python3 -c "import sys,json; print(json.load(sys.stdin)['tag_name'])")
  HS_URL=$(asset_url "$HS_JSON" "a['name'].endswith('linux_amd64.deb')")
  HS_DEB="$POOL/$(basename "$HS_URL")"
  curl -fsSL "$HS_URL" -o "$HS_DEB"
  # 包名以 deb 控制信息为准；若不是 headscale 自动修正 chroot-packages
  PKGNAME=$(dpkg-deb -f "$HS_DEB" Package)
  if [ "$PKGNAME" != "headscale" ]; then
    echo "[3p] headscale deb 包名为 $PKGNAME，调整 chroot-packages"
    sed -i "s/^headscale$/${PKGNAME}/" build/extra/chroot-packages build/chroot-packages
  fi
  echo "headscale $HS_VER ($PKGNAME)" >> "$VERFILE"
fi

# ---------- frp ----------
if [ "$FRP" = "1" ]; then
  echo "[3p] frp ..."
  FRP_JSON=$(api "https://api.github.com/repos/fatedier/frp/releases/latest")
  FRP_VER=$(echo "$FRP_JSON" | python3 -c "import sys,json; print(json.load(sys.stdin)['tag_name'])")
  FRP_URL=$(asset_url "$FRP_JSON" "a['name'].startswith('frp_') and a['name'].endswith('_linux_amd64.tar.gz')")
  rm -rf /tmp/frp.tgz /tmp/frp-x && mkdir -p /tmp/frp-x
  curl -fsSL "$FRP_URL" -o /tmp/frp.tgz
  tar -xzf /tmp/frp.tgz -C /tmp/frp-x
  mkdir -p "$TP/frp"
  install -m 0755 /tmp/frp-x/frp_*/frpc "$TP/frp/frpc"
  install -m 0755 /tmp/frp-x/frp_*/frps "$TP/frp/frps"
  echo "frp $FRP_VER" >> "$VERFILE"
fi

echo "[3p] versions:"; cat "$VERFILE"
echo "[3p] pool now: $(ls -1 "$POOL"/*.deb | wc -l) debs, $(du -sm "$POOL" | cut -f1) MB"

#!/usr/bin/env bash
# 从 Debian 官方 SHA256SUMS 里解析出当前最新的 amd64 netinst 文件名与校验和
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
. config/build.env

SHA256SUMS="$(curl -fsSL --retry 3 "$ISO_BASE_URL/SHA256SUMS")"
LINE="$(printf '%s\n' "$SHA256SUMS" | grep -E '^[0-9a-f]{64}  debian-13\.[0-9]+\.[0-9]+-amd64-netinst\.iso$' | sort -k2,2 -V | tail -1)"
[ -n "$LINE" ] || { echo "未在 SHA256SUMS 中找到 debian-13.x-amd64-netinst.iso"; exit 1; }
SHA="${LINE%% *}"
NAME="${LINE##* }"
echo "iso-name=$NAME" >> "$GITHUB_OUTPUT"
echo "iso-sha256=$SHA" >> "$GITHUB_OUTPUT"
echo "resolved: $NAME  sha256=$SHA"

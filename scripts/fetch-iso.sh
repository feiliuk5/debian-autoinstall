#!/usr/bin/env bash
# 下载并校验 netinst ISO 到缓存目录（已存在且校验通过则跳过）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
. config/build.env

NAME="$1"
SHA="$2"
DIR="${ISO_CACHE_DIR:-$HOME/iso-cache}"
mkdir -p "$DIR"
OUT="$DIR/$NAME"

if [ -f "$OUT" ] && echo "$SHA  $OUT" | sha256sum -c - >/dev/null 2>&1; then
  echo "缓存命中：$OUT"
else
  echo "下载 $NAME ..."
  curl -fL --retry 3 --retry-delay 5 -o "$OUT.part" "$ISO_BASE_URL/$NAME"
  mv "$OUT.part" "$OUT"
  echo "$SHA  $OUT" | sha256sum -c -
fi
echo "iso: $OUT ($(du -m "$OUT" | cut -f1) MB)"

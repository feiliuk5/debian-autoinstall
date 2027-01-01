#!/usr/bin/env bash
# 把 dist/ 下的产物发布为 GitHub Release
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PROFILE="${PROFILE:-base}"
if [ "${GITHUB_REF_TYPE:-}" = "tag" ] && [ -n "${GITHUB_REF_NAME:-}" ]; then
  TAG="$GITHUB_REF_NAME"
else
  TAG="auto-${PROFILE}-$(date -u +%Y%m%d)-r${GITHUB_RUN_NUMBER:-0}"
fi
REPO="${GITHUB_REPOSITORY:?缺少 GITHUB_REPOSITORY}"
NOTES="$(cat dist/BUILDINFO.txt)"

if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  gh release upload "$TAG" dist/*.iso dist/*.sha256 dist/BUILDINFO.txt --repo "$REPO" --clobber
else
  gh release create "$TAG" dist/*.iso dist/*.sha256 dist/BUILDINFO.txt --repo "$REPO" \
    --title "Debian autoinstall ${PROFILE} ${TAG}" --notes "$NOTES"
fi
echo "released: https://github.com/${REPO}/releases/tag/${TAG}"

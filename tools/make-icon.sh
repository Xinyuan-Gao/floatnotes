#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/Resources/AppIcon-source.png"
OUT="$ROOT/Resources/AppIcon.icns"
BUILD="$(mktemp -d "${TMPDIR:-/tmp}/floatnotes-icon.XXXXXX")"
trap 'rm -rf "$BUILD"' EXIT

echo "▸ 从原图生成图标各尺寸"
swift "$ROOT/tools/IconGenerator.swift" "$SOURCE" "$BUILD"

echo "▸ 打包 .icns"
iconutil -c icns "$BUILD/AppIcon.iconset" -o "$BUILD/AppIcon.icns"
mv "$BUILD/AppIcon.icns" "$OUT"

echo "✅ 图标已生成：$OUT"

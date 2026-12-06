#!/usr/bin/env bash
set -e

cd "$(dirname "$0")"

uv sync --locked --dev

echo "Building optimized Linux binary..."
uv run --locked pyinstaller \
  --noconsole \
  --onefile \
  --name "obs-titler" \
  --exclude-module PySide6.QtWebEngineCore \
  --exclude-module PySide6.QtPdf \
  --exclude-module PySide6.QtQuick3D \
  --collect-data spellchecker \
  --add-data "main.qml:." \
  main.py

echo ""
echo "Done! Binary is located at: dist/obs-titler"

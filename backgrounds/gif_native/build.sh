#!/usr/bin/env bash
# Build the Goose.Gif QML plugin: Goose/Gif/libgoosegifplugin.so.
# Reproducible and safe while a wallpaper runs (see ../native/qt-plugin.sh).
# Install it into the goose-desktop repo with `python3 ../install.py --only native`.
set -euo pipefail

cd -- "$(dirname -- "$0")"
source ../native/qt-plugin.sh
require_tools
make_workdir

"$MOC" -fSharedGifFrame.h SharedGifFrame.h -o "$WORK/moc_SharedGifFrame.cpp"
"$MOC" SharedGifPlugin.cpp -o "$WORK/SharedGifPlugin.moc"

compile_plugin "$WORK/libgoosegifplugin.so" \
    SharedGifFrame.cpp SharedGifPlugin.cpp "$WORK/moc_SharedGifFrame.cpp"
install_library "$WORK/libgoosegifplugin.so" "${GOOSE_PLUGIN_OUT:-.}/Goose/Gif/libgoosegifplugin.so"

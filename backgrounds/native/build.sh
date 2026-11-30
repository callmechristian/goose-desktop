#!/usr/bin/env bash
# Build the Goose.Ascii QML plugin: Goose/Ascii/libgooseasciiplugin.so.
# Reproducible and safe while a wallpaper runs (see qt-plugin.sh). Install it
# into the goose-desktop repo with `python3 ../install.py --only native`.
set -euo pipefail

cd -- "$(dirname -- "$0")"
source ./qt-plugin.sh
require_tools
make_workdir

mkdir -p "$WORK/build"
"$QSB" -b --glsl '100 es,120,150,330,440' --hlsl 50 --msl 12 atlas.vert -o "$WORK/build/atlas.vert.qsb"
"$QSB" --glsl '100 es,120,150,330,440' --hlsl 50 --msl 12 atlas.frag -o "$WORK/build/atlas.frag.qsb"
# The resource names stay :/goose/ascii/build/atlas.{vert,frag}.qsb.
cp shaders.qrc "$WORK/shaders.qrc"
"$RCC" -name ascii_shaders "$WORK/shaders.qrc" -o "$WORK/qrc_shaders.cpp"
"$MOC" -fAsciiNativeGrid.h AsciiNativeGrid.h -o "$WORK/moc_AsciiNativeGrid.cpp"
"$MOC" AsciiGridPlugin.cpp -o "$WORK/AsciiGridPlugin.moc"

compile_plugin "$WORK/libgooseasciiplugin.so" \
    AsciiNativeGrid.cpp AsciiGridPlugin.cpp "$WORK/moc_AsciiNativeGrid.cpp" "$WORK/qrc_shaders.cpp"
install_library "$WORK/libgooseasciiplugin.so" "${GOOSE_PLUGIN_OUT:-.}/Goose/Ascii/libgooseasciiplugin.so"

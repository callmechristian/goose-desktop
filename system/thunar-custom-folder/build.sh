#!/usr/bin/env bash
set -euo pipefail

# Apply the GoOSe explorer customizations to the installed 4.20.10 release.
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source_url=https://archive.xfce.org/src/xfce/thunar/4.20/thunar-4.20.10.tar.bz2
source_sha256=a5a32b51028dc821155e44cdec025fe70398bae193c619ae6ba8b1babf6f49f1
# Optional overrides, for building a scratch copy without touching the live binary or the network:
#   THUNAR_TARGET   where to install the binary (default: the live path the ~/.local/bin/thunar wrapper runs)
#   THUNAR_TARBALL  a local thunar-4.20.10.tar.bz2 to use instead of downloading (same sha256 check applies)
target=${THUNAR_TARGET:-/home/xhr1s/.local/opt/thunar-custom-icon/4.20.10/thunar}
tarball=${THUNAR_TARBALL:-}

case "$(pacman -Q thunar)" in
  'thunar 4.20.10-1') ;;
  *) echo 'Installed Thunar is not 4.20.10-1; refusing to build against a different package.' >&2; exit 1 ;;
esac

build_dir=$(mktemp -d -t goose-thunar-icon.XXXXXXXX)
trap 'rm -rf -- "$build_dir"' EXIT
if [[ -n $tarball ]]; then
  [[ -f $tarball ]] || { echo "THUNAR_TARBALL is not a file: $tarball" >&2; exit 1; }
  cp -- "$tarball" "$build_dir/thunar-4.20.10.tar.bz2"
else
  curl -fsSL --retry 3 "$source_url" -o "$build_dir/thunar-4.20.10.tar.bz2"
fi
printf '%s  %s\n' "$source_sha256" "$build_dir/thunar-4.20.10.tar.bz2" | sha256sum --check --status
tar -xjf "$build_dir/thunar-4.20.10.tar.bz2" -C "$build_dir"
patch -d "$build_dir/thunar-4.20.10" -p1 < "$script_dir/thunar-4.20.10-custom-icon-read.patch"
patch -d "$build_dir/thunar-4.20.10" -p1 < "$script_dir/thunar-4.20.10-extension-accent.patch"
patch -d "$build_dir/thunar-4.20.10" -p1 < "$script_dir/thunar-4.20.10-progress-dialog-css-name.patch"
patch -d "$build_dir/thunar-4.20.10" -p1 < "$script_dir/thunar-4.20.10-destructive-confirm.patch"
mkdir "$build_dir/build"
(
  cd "$build_dir/build"
  ../thunar-4.20.10/configure --prefix=/usr --enable-introspection=no --disable-gtk-doc
  make -j4 -C thunarx libthunarx-3.la
  make -j4 -C thunar thunar
)
install -Dm755 "$build_dir/build/thunar/.libs/thunar" "$target"
printf 'Installed %s\n' "$target"

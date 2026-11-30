# shellcheck shell=bash
# Shared by native/build.sh and gif_native/build.sh (sourced, not run).
#
# Reproducible: a fixed locale, time zone and resource timestamp, and build
# paths mapped out of debug info, so the same sources and toolchain give a
# byte-identical library (check: build twice, compare `sha256sum`).
# Debuggable: frame pointers and line tables, so a crash report can walk
# through and name plugin frames. Hardened: hidden visibility (no PLT calls
# inside the plugin), full RELRO, fortify and libstdc++ assertions.
# Safe to run while a wallpaper is running: see install_library.
#
# For checks only: GOOSE_PLUGIN_SANITIZE=address,undefined adds sanitizers and
# GOOSE_PLUGIN_OUT=DIR puts the result under DIR/Goose/... instead of here
# (native/stress/run.py --asan uses both; never install such a build).

export LC_ALL=C TZ=UTC
# rcc embeds each resource's modification time unless one of these is set.
export SOURCE_DATE_EPOCH=315532800 QT_RCC_SOURCE_DATE_OVERRIDE=315532800

QT6_LIBEXEC=/usr/lib/qt6
MOC=$QT6_LIBEXEC/moc
RCC=$QT6_LIBEXEC/rcc          # not /usr/bin/rcc: that one is Qt 5's (qt5-base)
QSB=$QT6_LIBEXEC/bin/qsb
CXX=${CXX:-g++}

require_tools() {
    local tool
    for tool in "$MOC" "$RCC" "$QSB"; do
        [[ -x $tool ]] || { printf 'missing Qt 6 tool: %s\n' "$tool" >&2; exit 1; }
    done
    command -v "$CXX" >/dev/null || { printf 'missing compiler: %s\n' "$CXX" >&2; exit 1; }
    pkg-config --exists Qt6Quick Qt6Qml || { echo 'missing Qt 6 Quick/QML development files (pkg-config)' >&2; exit 1; }
}

# A private build directory, removed on exit. Sets WORK.
make_workdir() {
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/goose-qml-plugin.XXXXXXXX")
    trap 'rm -rf -- "$WORK"' EXIT
}

# compile_plugin OUTPUT SOURCE... : one shared library from SOURCEs (paths
# relative to the current directory or inside $WORK). Run moc with -f<header>
# so generated files include the header by its bare name (found through -I.),
# not by a path relative to $WORK that would put this checkout's location
# into the library.
compile_plugin() {
    local output=$1; shift
    local -a qt_flags qt_libraries
    read -r -a qt_flags < <(pkg-config --cflags Qt6Quick Qt6Qml)
    read -r -a qt_libraries < <(pkg-config --libs Qt6Quick Qt6Qml)
    "$CXX" -std=c++17 -O2 -fPIC -shared -Wall -Wextra \
        -g1 -fno-omit-frame-pointer -mno-omit-leaf-frame-pointer \
        -fvisibility=hidden -fvisibility-inlines-hidden \
        -D_FORTIFY_SOURCE=3 -D_GLIBCXX_ASSERTIONS -fstack-protector-strong -fstack-clash-protection \
        -frandom-seed=goose-qml-plugin \
        -ffile-prefix-map="$WORK"=build -ffile-prefix-map="$PWD"=. \
        -I. -I"$WORK" "${qt_flags[@]}" \
        ${GOOSE_PLUGIN_SANITIZE:+-fsanitize="$GOOSE_PLUGIN_SANITIZE" -fno-sanitize-recover=all} \
        "$@" \
        -Wl,-O1 -Wl,--as-needed -Wl,--no-undefined -Wl,-z,relro,-z,now -Wl,-z,noexecstack \
        -o "$output" "${qt_libraries[@]}"
}

# install_library BUILT TARGET : put BUILT at TARGET by rename(2), only when it
# changed. Never write over TARGET: a running Quickshell maps it, and an
# in-place rewrite (cp, shutil.copy, an editor) drops the process's relocated
# pages, so its next call into the plugin jumps to a link-time address and the
# process segfaults. A rename leaves the running process its old inode.
install_library() {
    local built=$1 target=$2 staged
    mkdir -p -- "$(dirname -- "$target")"
    if [[ -f $target ]] && cmp -s -- "$built" "$target"; then
        printf 'unchanged %s (sha256 %s)\n' "$target" "$(sha256sum -- "$target" | cut -c1-16)"
        return
    fi
    staged=$(dirname -- "$target")/.$(basename -- "$target").$$
    install -m 0755 -- "$built" "$staged"
    mv -f -T -- "$staged" "$target"
    printf 'built %s (sha256 %s)\n' "$target" "$(sha256sum -- "$target" | cut -c1-16)"
}

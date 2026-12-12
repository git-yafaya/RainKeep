#!/bin/sh
# 从官方发布包构建 BT 引擎；stdout 只返回打包所需的产物目录。
set -eu
cd "$(dirname "$0")/.."
version=1.37.0
sha256=60a420ad7085eb616cb6e2bdf0a7206d68ff3d37fb5a956dc44242eb2f79b66b
cache="$PWD/.build/aria2"
name="aria2-$version.tar.xz"
url="https://github.com/aria2/aria2/releases/download/release-$version/$name"
output="$cache/$version-arm64-macos14"
bootstrap_patch="$PWD/scripts/aria2-dht-bootstrap.patch"
webseed_patch="$PWD/scripts/aria2-webseed-failover.patch"
handshake_patch="$PWD/scripts/aria2-peer-handshake.patch"
source_record=$(
    printf '%s\n' 'https://github.com/aria2/aria2' "$url" ''
    cat "$bootstrap_patch" "$webseed_patch" "$handshake_patch"
)
mkdir -p "$cache"

# 同一缓存的下载控制文件和最终产物只允许一个构建进程写入。
if ! /usr/bin/shlock -p "$$" -f "$cache/build.lock"; then
    echo "已有 aria2 构建正在运行：$cache" >&2
    exit 1
fi
work=
trap 'if [ -n "$work" ]; then rm -rf "$work"; fi; rm -f "$cache/build.lock"' EXIT
trap 'exit 1' HUP INT TERM
cd "$cache"

archive="$name"
if [ ! -f "$archive" ]; then
    archive="$name.part"
    if command -v aria2c >/dev/null 2>&1; then
        aria2c --no-conf --no-netrc -x 16 -s 16 -c --auto-file-renaming=false -o "$archive" "$url" >&2
    else
        curl -q -fL --retry 2 -o "$archive" "$url" >&2
    fi
fi
if ! printf '%s  %s\n' "$sha256" "$archive" | /usr/bin/shasum -a 256 -c - >&2; then
    echo "aria2 源码包 SHA-256 校验失败，已丢弃本次文件。" >&2
    rm -f "$archive" "$archive.aria2"
    exit 1
fi
if [ "$archive" != "$name" ]; then
    mv "$archive" "$name"
    rm -f "$archive.aria2"
fi

if [ -x "$output/aria2c" ] && [ -s "$output/COPYING" ] && printf '%s\n' "$source_record" | cmp -s - "$output/SOURCES.txt"; then
    echo "使用已编译的 aria2 ${version}（arm64，macOS 14.0）。" >&2
else
    work=$(mktemp -d "$cache/build.XXXXXX")
    mkdir "$work/out" "$work/tmp"
    export TMPDIR="$work/tmp"
    # 只让 configure 探测 Xcode 和 macOS SDK，避免接入构建机的第三方库。
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    unset CPPFLAGS LIBS CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH ZLIB_CFLAGS ZLIB_LIBS
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
    SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
    CC=$(xcrun --find clang)
    CXX=$(xcrun --find clang++)
    export SDKROOT CC CXX MACOSX_DEPLOYMENT_TARGET=14.0
    export CFLAGS="-O2 -arch arm64" CXXFLAGS="-O2 -arch arm64" LDFLAGS="-arch arm64"
    tar -xf "$name" -C "$work"
    cd "$work/aria2-$version"
    patch -p1 < "$bootstrap_patch" >&2
    patch -p1 < "$webseed_patch" >&2
    patch -p1 < "$handshake_patch" >&2
    ./configure --with-appletls --enable-bittorrent --without-openssl --without-gnutls \
        --without-libgmp --without-libnettle --without-libgcrypt --without-libssh2 \
        --without-sqlite3 --without-libcares --without-libxml2 --without-libexpat \
        --disable-nls --disable-dependency-tracking >&2
    make -j "$(getconf _NPROCESSORS_ONLN)" >&2

    links=$(otool -L src/aria2c)
    printf '%s\n' "$links" | awk 'NR > 1 && $1 !~ /^\/(usr\/lib|System)\// {print "aria2 链接了非系统库：" $1; exit 1}' >&2
    install -m 755 src/aria2c "$work/out/aria2c"
    cp COPYING "$work/out/COPYING"
    printf '%s\n' "$source_record" > "$work/out/SOURCES.txt"
    "$work/out/aria2c" --no-conf --version >&2
    # 整目录发布；中断或编译失败只会留下临时文件，不会命中下次缓存。
    if [ -d "$output" ]; then rm -rf "$output"; fi
    mv "$work/out" "$output"
fi
printf '%s\n' "$output"

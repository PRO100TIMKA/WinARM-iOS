#!/usr/bin/env bash
# WinARM: Cross-compile minimal QEMU 10.0.12 (aarch64-softmmu + TCG + iOS 26 TXM brk #0x69)
# and EDK2 ARM64 UEFI firmware for iphoneos arm64.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PATCHES_DIR="$REPO_ROOT/native-patches"
OUT_ROOT="${OUT_ROOT:-$REPO_ROOT/ios-app/Sysroot}"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/build-ios-arm64}"
IOS_MIN_VER="${IOS_MIN_VER:-16.0}"
ARCH="arm64"
SDK="iphoneos"
CHOST="aarch64-apple-darwin"
UTM_COMMIT="3d4b8d8cb1ce93a8b1a9610695c12487685f0c15"
UTM_PATCH_BASE="https://raw.githubusercontent.com/utmapp/UTM/${UTM_COMMIT}/patches"

# Pinned upstream sources (matching UTM v5.0.9-2 verified iOS toolchain)
FFI_SRC="https://github.com/libffi/libffi/releases/download/v3.5.0/libffi-3.5.0.tar.gz"
ICONV_SRC="https://ftp.gnu.org/gnu/libiconv/libiconv-1.16.tar.gz"
GETTEXT_SRC="https://ftp.gnu.org/gnu/gettext/gettext-0.22.5.tar.gz"
GLIB_SRC="https://download.gnome.org/sources/glib/2.83/glib-2.83.0.tar.xz"
PIXMAN_SRC="https://www.cairographics.org/releases/pixman-0.38.0.tar.gz"
ZSTD_SRC="https://github.com/facebook/zstd/releases/download/v1.5.2/zstd-1.5.2.tar.gz"
SLIRP_SRC="https://github.com/utmapp/libslirp/releases/download/v4.9.1-release-mirror/libslirp-v4.9.1.tar.gz"
LIBUCONTEXT_REPO="https://github.com/utmapp/libucontext.git"
LIBUCONTEXT_COMMIT="9b1d8f01a6e99166f9808c79966abe10786de8b6"
QEMU_SRC="https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz"

NCPU="$(sysctl -n hw.ncpu 2>/dev/null || echo 3)"
SDKROOT="$(xcrun --sdk "$SDK" --show-sdk-path)"
MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
PREFIX="$WORK_DIR/prefix"

mkdir -p "$WORK_DIR/src" "$WORK_DIR/patches" "$PREFIX/include" "$PREFIX/lib" "$OUT_ROOT/lib" "$OUT_ROOT/firmware"

# Copy IOKit & libkern/OSTypes.h from macOS SDK (stripped from iphoneos SDK, required by QEMU)
copy_private_headers() {
  if [[ -f "$PREFIX/include/IOKit/IOKitLib.h" ]]; then
    return
  fi
  echo "[sysroot] Copying IOKit/OSTypes headers from macOS SDK..."
  cp -r "$MACOS_SDK/System/Library/Frameworks/IOKit.framework/Headers" "$PREFIX/include/IOKit"
  rm -f "$PREFIX/include/IOKit/storage/IOMedia.h"
  find "$PREFIX/include/IOKit" -type f -exec env LC_ALL=C sed -i '' \
    -e 's/#if KERNEL_USER32/#if 0/g' \
    -e 's/#if !KERNEL_USER32/#if 1/g' \
    -e 's/#if KERNEL/#if 0/g' \
    -e 's/#if !KERNEL/#if 1/g' \
    -e 's/__UNAVAILABLE_PUBLIC_IOS;/;/g' {} +
  mkdir -p "$PREFIX/include/libkern"
  cp "$MACOS_SDK/usr/include/libkern/OSTypes.h" "$PREFIX/include/libkern/OSTypes.h"
}

fetch_patch() {
  local name="$1"
  local dst="$WORK_DIR/patches/$name"
  if [[ ! -f "$dst" ]]; then
    curl -fsSL --retry 4 --retry-delay 5 -o "$dst" "$UTM_PATCH_BASE/$name"
  fi
}

download_extract() {
  local url="$1"
  local patch_name="${2:-}"
  local file
  file="$(basename "$url")"
  local name="${file%.tar.*}"
  local tarball="$WORK_DIR/src/$file"
  local dir="$WORK_DIR/$name"

  if [[ ! -f "$tarball" ]]; then
    echo "[fetch] $file"
    curl -fSL --retry 4 --retry-delay 5 -o "$tarball" "$url"
  fi
  rm -rf "$dir"
  echo "[unpack] $name"
  tar -xf "$tarball" -C "$WORK_DIR"
  if [[ -n "$patch_name" ]]; then
    fetch_patch "$patch_name"
    echo "[patch] $patch_name -> $name"
    patch -d "$dir" -p1 < "$WORK_DIR/patches/$patch_name"
  fi
  echo "$dir" >&3
}

# Tooling setup
BISON_PREFIX="$(brew --prefix bison 2>/dev/null || true)"
if [[ -n "$BISON_PREFIX" && -d "$BISON_PREFIX/bin" ]]; then
  export PATH="$BISON_PREFIX/bin:$PATH"
fi

CC_BIN="$(xcrun --sdk "$SDK" --find clang)"
CXX_BIN="$(xcrun --sdk "$SDK" --find clang++)"
LD_BIN="$(xcrun --sdk "$SDK" --find ld)"
AR_BIN="$(xcrun --sdk "$SDK" --find ar)"
NM_BIN="$(xcrun --sdk "$SDK" --find nm)"
RANLIB_BIN="$(xcrun --sdk "$SDK" --find ranlib)"
STRIP_BIN="$(xcrun --sdk "$SDK" --find strip)"
PKGCFG_BIN="$(command -v pkg-config)"

TARGET_TRIPLE="-target ${ARCH}-apple-ios${IOS_MIN_VER}"
COMMON_CFLAGS="-arch $ARCH -isysroot $SDKROOT $TARGET_TRIPLE -I$PREFIX/include -O2 -Wno-error=implicit-function-declaration -Wno-error=int-conversion"
COMMON_LDFLAGS="-arch $ARCH -isysroot $SDKROOT $TARGET_TRIPLE -L$PREFIX/lib"

export CC="$CC_BIN $TARGET_TRIPLE"
export CXX="$CXX_BIN $TARGET_TRIPLE"
export OBJC="$CC_BIN $TARGET_TRIPLE"
export CPP="$CC_BIN -E"
export LD="$LD_BIN"
export AR="$AR_BIN"
export NM="$NM_BIN"
export RANLIB="$RANLIB_BIN"
export STRIP="$STRIP_BIN"
export CFLAGS="$COMMON_CFLAGS"
export CPPFLAGS="$COMMON_CFLAGS"
export CXXFLAGS="$COMMON_CFLAGS"
export OBJCFLAGS="$COMMON_CFLAGS"
export LDFLAGS="$COMMON_LDFLAGS"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig:$PREFIX/share/pkgconfig"
export PKG_CONFIG_PATH=""
export ac_cv_func_pipe2=no
export ac_cv_func_dup3=no

meson_quote() {
  local out=""
  local tok
  for tok in $1; do
    out+="'$tok',"
  done
  echo "${out%,}"
}

write_meson_cross() {
  local cross_file="$1"
  local system_name="$2"
  cat > "$cross_file" <<EOF
[properties]
needs_exe_wrapper = true
has_function_pipe2 = false
has_function_dup3 = false

[built-in options]
c_args = [$(meson_quote "$COMMON_CFLAGS")]
cpp_args = [$(meson_quote "$COMMON_CFLAGS")]
objc_args = [$(meson_quote "$COMMON_CFLAGS")]
objcpp_args = [$(meson_quote "$COMMON_CFLAGS")]
c_link_args = [$(meson_quote "$COMMON_LDFLAGS")]
cpp_link_args = [$(meson_quote "$COMMON_LDFLAGS")]
objc_link_args = [$(meson_quote "$COMMON_LDFLAGS")]
objcpp_link_args = [$(meson_quote "$COMMON_LDFLAGS")]

[binaries]
c = ['$CC_BIN']
cpp = ['$CXX_BIN']
objc = ['$CC_BIN']
objcpp = ['$CC_BIN']
ar = ['$AR_BIN']
nm = ['$NM_BIN']
ranlib = ['$RANLIB_BIN']
strip = ['$STRIP_BIN', '-x']
pkgconfig = ['$PKGCFG_BIN']
python = ['$(command -v python3)']
glib-mkenums = ['$(command -v glib-mkenums)']
glib-compile-resources = ['$(command -v glib-compile-resources)']

[host_machine]
system = '$system_name'
EOF
  if [[ "$system_name" == "darwin" ]]; then
    cat >> "$cross_file" <<EOF
kernel = 'xnu'
subsystem = 'ios'
EOF
  fi
  cat >> "$cross_file" <<EOF
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
EOF
}

copy_private_headers

CROSS_IOS="$WORK_DIR/meson-ios.cross"
CROSS_DARWIN="$WORK_DIR/meson-darwin.cross"
write_meson_cross "$CROSS_IOS" "ios"
write_meson_cross "$CROSS_DARWIN" "darwin"

exec 3>/dev/null

# 1. libffi (static)
if [[ ! -f "$PREFIX/lib/libffi.a" ]]; then
  DIR="$(download_extract "$FFI_SRC" "" 3>&1 >/dev/stderr)"
  (cd "$DIR" && ./configure --prefix="$PREFIX" --host="$CHOST" --enable-static --disable-shared --disable-docs && make -j"$NCPU" && make install)
fi

# 2. libiconv (shared so libintl links cleanly against it on iOS)
if [[ ! -f "$PREFIX/lib/libiconv.dylib" ]]; then
  DIR="$(download_extract "$ICONV_SRC" "" 3>&1 >/dev/stderr)"
  (cd "$DIR" && ./configure --prefix="$PREFIX" --host="$CHOST" --enable-shared --disable-static && make -j"$NCPU" && make install)
fi

# 3. gettext-runtime / libintl ONLY (skips 8-min gettext-tools; shared links CoreFoundation + iconv)
if [[ ! -f "$PREFIX/lib/libintl.dylib" ]]; then
  DIR="$(download_extract "$GETTEXT_SRC" "" 3>&1 >/dev/stderr)"
  (cd "$DIR/gettext-runtime" && \
    gl_cv_onwards_func_strchrnul=future \
    LDFLAGS="$COMMON_LDFLAGS -Wl,-framework,CoreFoundation" \
    ./configure --prefix="$PREFIX" --host="$CHOST" \
      --with-libiconv-prefix="$PREFIX" \
      --with-included-gettext \
      --disable-java --disable-csharp --disable-libasprintf --disable-openmp \
      --enable-shared --disable-static && \
    make -j"$NCPU" && \
    make install)
fi

# 4. glib 2.83 (shared for QEMU module/GLib init)
if [[ ! -f "$PREFIX/lib/pkgconfig/glib-2.0.pc" ]]; then
  DIR="$(download_extract "$GLIB_SRC" "glib-2.83.0.patch" 3>&1 >/dev/stderr)"
  meson setup "$DIR/_build" "$DIR" --prefix="$PREFIX" --buildtype=release \
    --cross-file "$CROSS_IOS" --default-library=shared \
    -Dtests=false -Ddtrace=disabled -Dintrospection=disabled -Dman-pages=disabled
  meson compile -C "$DIR/_build" -j "$NCPU"
  meson install -C "$DIR/_build"
fi

# 5. pixman 0.38 (static)
if [[ ! -f "$PREFIX/lib/pkgconfig/pixman-1.pc" ]]; then
  DIR="$(download_extract "$PIXMAN_SRC" "pixman-0.38.0.patch" 3>&1 >/dev/stderr)"
  (cd "$DIR" && ./configure --prefix="$PREFIX" --host="$CHOST" --enable-static --disable-shared \
    --disable-arm-iwmmxt --disable-arm-simd --disable-arm-neon && make -j"$NCPU" && make install)
fi

# 6. zstd 1.5.2 (static)
if [[ ! -f "$PREFIX/lib/pkgconfig/libzstd.pc" ]]; then
  DIR="$(download_extract "$ZSTD_SRC" "" 3>&1 >/dev/stderr)"
  meson setup "$DIR/_build" "$DIR/build/meson" --prefix="$PREFIX" --buildtype=release \
    --cross-file "$CROSS_IOS" --default-library=static -Dbin_programs=false -Dbin_tests=false
  meson compile -C "$DIR/_build" -j "$NCPU"
  meson install -C "$DIR/_build"
fi

# 7. libslirp v4.9.1 (static, NAT internet)
if [[ ! -f "$PREFIX/lib/pkgconfig/slirp.pc" ]]; then
  DIR="$(download_extract "$SLIRP_SRC" "libslirp-v4.9.1.patch" 3>&1 >/dev/stderr)"
  meson setup "$DIR/_build" "$DIR" --prefix="$PREFIX" --buildtype=release \
    --cross-file "$CROSS_DARWIN" --default-library=static
  meson compile -C "$DIR/_build" -j "$NCPU"
  meson install -C "$DIR/_build"
fi

# 8. libucontext (static, iOS arm64 coroutines)
if [[ ! -f "$PREFIX/lib/libucontext.a" ]]; then
  UC_DIR="$WORK_DIR/libucontext"
  if [[ ! -d "$UC_DIR" ]]; then
    git clone --filter=tree:0 "$LIBUCONTEXT_REPO" "$UC_DIR"
  fi
  git -C "$UC_DIR" checkout "$LIBUCONTEXT_COMMIT"
  rm -rf "$UC_DIR/_build"
  meson setup "$UC_DIR/_build" "$UC_DIR" --prefix="$PREFIX" --buildtype=release \
    --cross-file "$CROSS_IOS" -Ddefault_library=static -Dfreestanding=true
  meson compile -C "$UC_DIR/_build" -j "$NCPU"
  meson install -C "$UC_DIR/_build"
fi

# 9. QEMU 10.0.12 (utmapp/qemu with iOS 26 TXM brk #0x69 splitwx JIT)
QEMU_DIR="$WORK_DIR/qemu-10.0.12-utm"
if [[ ! -f "$PREFIX/lib/libqemu-aarch64-softmmu.dylib" ]]; then
  if [[ ! -f "$WORK_DIR/src/qemu-10.0.12-utm.tar.xz" ]]; then
    curl -fSL --retry 4 --retry-delay 5 -o "$WORK_DIR/src/qemu-10.0.12-utm.tar.xz" "$QEMU_SRC"
  fi
  rm -rf "$QEMU_DIR"
  echo "[unpack] qemu-10.0.12-utm"
  tar -xf "$WORK_DIR/src/qemu-10.0.12-utm.tar.xz" -C "$WORK_DIR"
  # Handle tarballs that unpack as qemu-10.0.12 instead of qemu-10.0.12-utm
  if [[ ! -d "$QEMU_DIR" ]]; then
    ALT_DIR="$(find "$WORK_DIR" -maxdepth 1 -type d -name 'qemu-*' | head -n 1)"
    test -n "$ALT_DIR"
    QEMU_DIR="$ALT_DIR"
  fi
  fetch_patch "qemu-10.0.12-utm.patch"
  echo "[patch] qemu-10.0.12-utm.patch"
  patch -d "$QEMU_DIR" -p1 < "$WORK_DIR/patches/qemu-10.0.12-utm.patch"
  echo "[patch] Applying WinARM Display/Input/Audio bridge"
  python3 "$PATCHES_DIR/apply_winarm_patch.py" "$QEMU_DIR" "$PATCHES_DIR"

  # Ensure qemu configure uses macOS/iOS host tools cleanly
  export MESON="$(command -v meson)"
  mkdir -p "$QEMU_DIR/_build"
  (
    cd "$QEMU_DIR/_build"
    ../configure \
      --prefix="$PREFIX" \
      --cross-prefix="" \
      --cpu=aarch64 \
      --target-list=aarch64-softmmu \
      --enable-shared-lib \
      --enable-tcg \
      --enable-slirp \
      --enable-zstd \
      --enable-ucontext \
      --with-coroutine=libucontext \
      --disable-hvf \
      --disable-cocoa \
      --disable-sdl \
      --disable-gtk \
      --disable-vnc \
      --disable-spice \
      --disable-coreaudio \
      --disable-opengl \
      --disable-virglrenderer \
      --disable-slirp-smbd \
      --disable-guest-agent \
      --disable-docs \
      --disable-werror \
      --disable-debug-info \
      --disable-tools \
      --extra-cflags="$COMMON_CFLAGS" \
      --extra-ldflags="$COMMON_LDFLAGS" \
      --cc="$CC_BIN $TARGET_TRIPLE" \
      --cxx="$CXX_BIN $TARGET_TRIPLE" \
      --objcc="$CC_BIN $TARGET_TRIPLE"

    # Build only the target shared library (fast & minimal)
    ninja -j"$NCPU" libqemu-aarch64-softmmu.dylib || ninja -j"$NCPU" qemu-aarch64-softmmu
    QEMU_DYLIB="$(find . -maxdepth 2 -name 'libqemu-aarch64-softmmu*.dylib' | head -n 1)"
    test -n "$QEMU_DYLIB"
    cp -f "$QEMU_DYLIB" "$PREFIX/lib/libqemu-aarch64-softmmu.dylib"
  )
fi

# Also handle alternate QEMU directory name when restoring prefix from cache
if [[ ! -d "$QEMU_DIR/pc-bios" ]]; then
  ALT_DIR="$(find "$WORK_DIR" -maxdepth 1 -type d -name 'qemu-*' | head -n 1 || true)"
  if [[ -n "$ALT_DIR" ]]; then
    QEMU_DIR="$ALT_DIR"
  fi
fi

# Copy EDK2 ARM64 UEFI firmware (decompressed from pc-bios, or fast-fetch from GitHub if prefix was cached)
echo "[firmware] Extracting EDK2 ARM64 UEFI images..."
if [[ -f "$QEMU_DIR/pc-bios/edk2-aarch64-code.fd.bz2" ]]; then
  bunzip2 -c "$QEMU_DIR/pc-bios/edk2-aarch64-code.fd.bz2" > "$OUT_ROOT/firmware/edk2-aarch64-code.fd"
  bunzip2 -c "$QEMU_DIR/pc-bios/edk2-arm-vars.fd.bz2" > "$OUT_ROOT/firmware/edk2-arm-vars.fd"
  if [[ -f "$QEMU_DIR/pc-bios/edk2-aarch64-secure-code.fd.bz2" ]]; then
    bunzip2 -c "$QEMU_DIR/pc-bios/edk2-aarch64-secure-code.fd.bz2" > "$OUT_ROOT/firmware/edk2-aarch64-secure-code.fd"
    bunzip2 -c "$QEMU_DIR/pc-bios/edk2-arm-secure-vars.fd.bz2" > "$OUT_ROOT/firmware/edk2-arm-secure-vars.fd"
  fi
  if [[ -f "$QEMU_DIR/pc-bios/efi-virtio.rom" ]]; then
    cp -f "$QEMU_DIR/pc-bios/efi-virtio.rom" "$OUT_ROOT/firmware/"
  fi
elif [[ ! -f "$OUT_ROOT/firmware/edk2-aarch64-code.fd" ]]; then
  echo "[firmware] Prefix restored from cache; fetching EDK2 firmware directly (~2 MB)..."
  RAW_BIOS="https://raw.githubusercontent.com/utmapp/qemu/v10.0.12-utm/pc-bios"
  for bz in edk2-aarch64-code.fd.bz2 edk2-arm-vars.fd.bz2 edk2-aarch64-secure-code.fd.bz2 edk2-arm-secure-vars.fd.bz2; do
    curl -fSL --retry 4 --retry-delay 3 "$RAW_BIOS/$bz" | bunzip2 -c > "$OUT_ROOT/firmware/${bz%.bz2}"
  done
  curl -fSL --retry 4 --retry-delay 3 -o "$OUT_ROOT/firmware/efi-virtio.rom" "$RAW_BIOS/efi-virtio.rom" || true
fi

# Package dynamic libraries + recursively resolve and rewrite install names to @rpath/<name>
echo "[stage] Staging dynamic libraries into $OUT_ROOT/lib..."
rm -rf "$OUT_ROOT/lib" && mkdir -p "$OUT_ROOT/lib"
cp -f "$PREFIX/lib/libqemu-aarch64-softmmu.dylib" "$OUT_ROOT/lib/"

resolve_deps() {
  local changed=1
  while [[ $changed -eq 1 ]]; do
    changed=0
    for f in "$OUT_ROOT/lib/"*.dylib; do
      local base
      base="$(basename "$f")"
      install_name_tool -id "@rpath/$base" "$f" || true
      while IFS= read -r dep; do
        [[ -z "$dep" ]] && continue
        case "$dep" in
          /usr/lib/*|/System/*) continue ;;
        esac
        local dep_base
        dep_base="$(basename "$dep")"
        if [[ "$dep_base" == "$base" ]]; then
          continue
        fi
        if [[ -f "$PREFIX/lib/$dep_base" ]]; then
          if [[ ! -f "$OUT_ROOT/lib/$dep_base" ]]; then
            cp -fL "$PREFIX/lib/$dep_base" "$OUT_ROOT/lib/$dep_base"
            chmod 644 "$OUT_ROOT/lib/$dep_base"
            changed=1
          fi
          if [[ "$dep" != "@rpath/$dep_base" ]]; then
            install_name_tool -change "$dep" "@rpath/$dep_base" "$f" || true
          fi
        fi
      done < <(otool -L "$f" | tail -n +2 | awk '{print $1}')
    done
  done
}

resolve_deps

echo "[done] Staged files & runtime linkage:"
ls -lh "$OUT_ROOT/lib/" "$OUT_ROOT/firmware/"
for f in "$OUT_ROOT/lib/"*.dylib; do
  echo "--- otool -L $(basename "$f") ---"
  otool -L "$f"
done

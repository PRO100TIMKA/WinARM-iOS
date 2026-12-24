#!/usr/bin/env bash
# WinARM: Cross-compile QEMU 10.0.12 (aarch64-softmmu + TCG + iOS 26 TXM brk #0x69)
# with full Metal 3D acceleration stack for iphoneos arm64:
#   - ANGLE (Metal backend: libEGL.dylib, libGLESv2.dylib, libANGLE*)
#   - libepoxy (EGL + GLES dispatch)
#   - Vulkan-Loader (libvulkan.1.dylib) + MoltenVK (MoltenVK.framework + MoltenVK_icd.json)
#   - LLVM 15.0.7 (IR-only, no codegen backends) + DXMT (libdxmt-native.dylib: D3D11/DXGI -> Metal)
#   - virglrenderer (Venus + Neptune + VirGL, render-server-mode=thread)
#   - EDK2 ARM64 UEFI firmware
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

# Build toggles (allow fast incremental CI stages)
ENABLE_3D="${ENABLE_3D:-1}"
ENABLE_DXMT="${ENABLE_DXMT:-1}"
# TCG_MODE: tcti (UTM SE ARM64 threaded SIMD interpreter, NO JIT, fastest without StikDebug)
#         | tci  (classic QEMU bytecode interpreter, NO JIT)
#         | jit  (native TCG JIT, requires StikDebug/TXM on iOS 26)
TCG_MODE="${TCG_MODE:-tcti}"
# Legacy fallback if caller sets ENABLE_TCI=1/0 without TCG_MODE
if [[ "${TCG_MODE}" == "tcti" && "${ENABLE_TCI:-}" == "0" ]]; then
  TCG_MODE="jit"
elif [[ "${ENABLE_TCI:-}" == "1" && "${TCG_MODE}" == "jit" ]]; then
  TCG_MODE="tci"
fi
# Optional stage filter: all | deps | llvm15 | dxmt | qemu_stage
STAGE="${STAGE:-all}"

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

# Pinned 3D stack sources (UTM v5.0.9-2 verified commits)
WEBKIT_REPO="https://github.com/utmapp/WebKit.git"
WEBKIT_COMMIT="ed78ab6e1a37f4f11583a0bd038f22ec91f3ff10"
EPOXY_REPO="https://github.com/utmapp/libepoxy.git"
EPOXY_COMMIT="bf98587477fe68d07b93319ece7b40a7d0e2eabe"
VULKAN_LOADER_REPO="https://github.com/osy/Vulkan-Loader.git"
VULKAN_LOADER_COMMIT="6df86907be582927507637f3f6003ea58bc34517"
MOLTENVK_REPO="https://github.com/utmapp/MoltenVK.git"
MOLTENVK_COMMIT="b5680e33d7dca891667adea0b4c35ffe905d1a66"
VIRGLRENDERER_REPO="https://github.com/utmapp/virglrenderer.git"
VIRGLRENDERER_COMMIT="dd0652b13e589c4c124ea79123a3adcd85173f4f"
LLVM15_SRC="https://github.com/llvm/llvm-project/releases/download/llvmorg-15.0.7/llvm-project-15.0.7.src.tar.xz"
DXMT_REPO="https://github.com/utmapp/dxmt.git"
DXMT_COMMIT="1fe2e752c98207518a99c9322482f63ebb9f0232"

NCPU="$(sysctl -n hw.ncpu 2>/dev/null || echo 3)"
SDKROOT="$(xcrun --sdk "$SDK" --show-sdk-path)"
MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
PREFIX="$WORK_DIR/prefix"

mkdir -p "$WORK_DIR/src" "$WORK_DIR/patches" \
  "$PREFIX/include" "$PREFIX/lib" "$PREFIX/Frameworks" "$PREFIX/share/vulkan/icd.d" \
  "$OUT_ROOT/lib" "$OUT_ROOT/Frameworks" "$OUT_ROOT/vulkan/icd.d" "$OUT_ROOT/firmware"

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

clone_checkout() {
  local repo="$1"
  local commit="$2"
  local dst="$3"
  local sparse="${4:-}"
  if [[ ! -d "$dst/.git" ]]; then
    rm -rf "$dst"
    if [[ -n "$sparse" ]]; then
      git clone --filter=blob:none --no-checkout "$repo" "$dst"
      git -C "$dst" sparse-checkout init --cone
      # shellcheck disable=SC2086
      git -C "$dst" sparse-checkout set $sparse
    else
      git clone --filter=tree:0 "$repo" "$dst"
    fi
  fi
  git -C "$dst" fetch --depth=1 origin "$commit" || true
  git -C "$dst" checkout --force "$commit"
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
COMMON_CFLAGS="-arch $ARCH -isysroot $SDKROOT $TARGET_TRIPLE -I$PREFIX/include -F$PREFIX/Frameworks -O2 -Wno-error=implicit-function-declaration -Wno-error=int-conversion"
COMMON_LDFLAGS="-arch $ARCH -isysroot $SDKROOT $TARGET_TRIPLE -L$PREFIX/lib -F$PREFIX/Frameworks"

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

write_cmake_toolchain() {
  local toolchain="$1"
  cat > "$toolchain" <<EOF
cmake_minimum_required(VERSION 3.24)
set(CMAKE_SYSTEM_NAME iOS)
set(CMAKE_OSX_SYSROOT iphoneos CACHE STRING "" FORCE)
set(CMAKE_SYSTEM_PROCESSOR "$ARCH")
set(CMAKE_OSX_ARCHITECTURES "$ARCH" CACHE STRING "" FORCE)
set(CMAKE_OSX_DEPLOYMENT_TARGET "$IOS_MIN_VER")
set(CMAKE_MACOSX_BUNDLE OFF CACHE BOOL "")
set(CMAKE_C_COMPILER "$CC_BIN")
set(CMAKE_CXX_COMPILER "$CXX_BIN")
set(CMAKE_OBJC_COMPILER "$CC_BIN")
set(CMAKE_ASM_COMPILER "$CC_BIN")
set(CMAKE_AR "$AR_BIN")
set(CMAKE_NM "$NM_BIN")
set(CMAKE_RANLIB "$RANLIB_BIN")
set(CMAKE_STRIP "$STRIP_BIN")
set(CMAKE_C_FLAGS "$COMMON_CFLAGS" CACHE STRING "" FORCE)
set(CMAKE_CXX_FLAGS "$COMMON_CFLAGS" CACHE STRING "" FORCE)
set(CMAKE_ASM_FLAGS "$COMMON_CFLAGS" CACHE STRING "" FORCE)
set(CMAKE_EXE_LINKER_FLAGS "$COMMON_LDFLAGS" CACHE STRING "" FORCE)
set(CMAKE_SHARED_LINKER_FLAGS "$COMMON_LDFLAGS" CACHE STRING "" FORCE)
set(CMAKE_FIND_ROOT_PATH "$PREFIX;$SDKROOT")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF
}

cmake_clean_env() {
  env -u CC -u CPP -u CXX -u OBJC -u LD -u AR -u NM -u RANLIB -u STRIP \
      -u CFLAGS -u CPPFLAGS -u CXXFLAGS -u OBJCFLAGS -u LDFLAGS \
      cmake "$@"
}

copy_private_headers

CROSS_IOS="$WORK_DIR/meson-ios.cross"
CROSS_DARWIN="$WORK_DIR/meson-darwin.cross"
CMAKE_TC="$WORK_DIR/ios-arm64.cmake"
write_meson_cross "$CROSS_IOS" "ios"
write_meson_cross "$CROSS_DARWIN" "darwin"
write_cmake_toolchain "$CMAKE_TC"

exec 3>/dev/null

# =============================================================================
# Phase A: Base QEMU runtime dependencies (cached in winarm-deps-prefix-ios-arm64-v1)
# =============================================================================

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

# 3. gettext-runtime / libintl ONLY (shared links CoreFoundation + iconv)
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

# 4. glib 2.83 (shared)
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
  clone_checkout "$LIBUCONTEXT_REPO" "$LIBUCONTEXT_COMMIT" "$UC_DIR"
  rm -rf "$UC_DIR/_build"
  meson setup "$UC_DIR/_build" "$UC_DIR" --prefix="$PREFIX" --buildtype=release \
    --cross-file "$CROSS_IOS" -Ddefault_library=static -Dfreestanding=true
  meson compile -C "$UC_DIR/_build" -j "$NCPU"
  meson install -C "$UC_DIR/_build"
fi

# =============================================================================
# Phase B: Metal 3D Stack (ANGLE + libepoxy + Vulkan-Loader + MoltenVK + DXMT + virglrenderer)
# =============================================================================

QEMU_GL_FLAGS=(--disable-opengl --disable-virglrenderer)

if [[ "$ENABLE_3D" == "1" ]]; then
  # B1. ANGLE (Metal backend -> libEGL.dylib, libGLESv2.dylib, headers)
  if [[ ! -f "$PREFIX/lib/libEGL.dylib" || ! -f "$PREFIX/include/EGL/egl.h" ]]; then
    echo "[3D] Building ANGLE (Metal backend) for iOS arm64..."
    WK_DIR="$WORK_DIR/WebKit"
    clone_checkout "$WEBKIT_REPO" "$WEBKIT_COMMIT" "$WK_DIR" "Source/ThirdParty/ANGLE Configurations Tools/ccache"
    (
      cd "$WK_DIR/Source/ThirdParty/ANGLE"
      rm -rf ANGLE.xcarchive
      env -i PATH="$PATH" HOME="$HOME" LANG=en_US.UTF-8 \
        xcodebuild archive \
          -archivePath "ANGLE" \
          -scheme "ANGLE" \
          -sdk "$SDK" \
          -arch "$ARCH" \
          -configuration Release \
          WEBCORE_LIBRARY_DIR="/usr/local/lib" \
          NORMAL_UMBRELLA_FRAMEWORKS_DIR="" \
          CODE_SIGNING_ALLOWED=NO \
          GCC_TREAT_WARNINGS_AS_ERRORS=NO \
          IPHONEOS_DEPLOYMENT_TARGET="$IOS_MIN_VER"
      rsync -a "ANGLE.xcarchive/Products/usr/local/lib/" "$PREFIX/lib/"
      rsync -a "include/" "$PREFIX/include/"
    )
    # Create minimal pkg-config files if missing
    mkdir -p "$PREFIX/lib/pkgconfig"
    if [[ ! -f "$PREFIX/lib/pkgconfig/egl.pc" ]]; then
      cat > "$PREFIX/lib/pkgconfig/egl.pc" <<EOF
prefix=$PREFIX
libdir=\${prefix}/lib
includedir=\${prefix}/include
Name: egl
Description: ANGLE EGL (Metal)
Version: 1.5
Libs: -L\${libdir} -lEGL
Cflags: -I\${includedir}
EOF
    fi
    if [[ ! -f "$PREFIX/lib/pkgconfig/glesv2.pc" ]]; then
      cat > "$PREFIX/lib/pkgconfig/glesv2.pc" <<EOF
prefix=$PREFIX
libdir=\${prefix}/lib
includedir=\${prefix}/include
Name: glesv2
Description: ANGLE GLESv2 (Metal)
Version: 3.0
Libs: -L\${libdir} -lGLESv2
Cflags: -I\${includedir}
EOF
    fi
  fi

  # B2. libepoxy (EGL + GLES dispatch, no GLX)
  if [[ ! -f "$PREFIX/lib/pkgconfig/epoxy.pc" ]]; then
    echo "[3D] Building libepoxy for iOS arm64..."
    EP_DIR="$WORK_DIR/libepoxy"
    clone_checkout "$EPOXY_REPO" "$EPOXY_COMMIT" "$EP_DIR"
    rm -rf "$EP_DIR/_build"
    meson setup "$EP_DIR/_build" "$EP_DIR" --prefix="$PREFIX" --buildtype=release \
      --cross-file "$CROSS_IOS" -Dtests=false -Dglx=no -Degl=yes
    meson compile -C "$EP_DIR/_build" -j "$NCPU"
    meson install -C "$EP_DIR/_build"
  fi

  # B3. Vulkan-Loader (libvulkan.1.dylib)
  if [[ ! -f "$PREFIX/lib/libvulkan.1.dylib" ]]; then
    echo "[3D] Building Vulkan-Loader for iOS arm64..."
    VL_DIR="$WORK_DIR/Vulkan-Loader"
    clone_checkout "$VULKAN_LOADER_REPO" "$VULKAN_LOADER_COMMIT" "$VL_DIR"
    rm -rf "$VL_DIR/_build"
    cmake_clean_env -S "$VL_DIR" -B "$VL_DIR/_build" \
      -DCMAKE_INSTALL_PREFIX="$PREFIX" \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TC" \
      -DUPDATE_DEPS=ON \
      -DBUILD_TESTS=OFF
    cmake_clean_env --build "$VL_DIR/_build" --parallel "$NCPU"
    cmake_clean_env --install "$VL_DIR/_build"
    # Replace symlink with real binary for @rpath bundling
    if [[ -L "$PREFIX/lib/libvulkan.1.dylib" ]]; then
      TARGET_VK="$(readlink "$PREFIX/lib/libvulkan.1.dylib")"
      cp -f "$PREFIX/lib/$TARGET_VK" "$PREFIX/lib/libvulkan.1.dylib.tmp"
      mv -f "$PREFIX/lib/libvulkan.1.dylib.tmp" "$PREFIX/lib/libvulkan.1.dylib"
    fi
  fi

  # B4. MoltenVK (Vulkan -> Metal dynamic framework + ICD JSON)
  if [[ ! -d "$PREFIX/Frameworks/MoltenVK.framework" ]]; then
    echo "[3D] Building MoltenVK.framework for iOS arm64..."
    MVK_DIR="$WORK_DIR/MoltenVK"
    clone_checkout "$MOLTENVK_REPO" "$MOLTENVK_COMMIT" "$MVK_DIR"
    (
      cd "$MVK_DIR"
      env -i PATH="$PATH" HOME="$HOME" LANG=en_US.UTF-8 ./fetchDependencies --ios -v
      env -i PATH="$PATH" HOME="$HOME" LANG=en_US.UTF-8 make ios
      rm -rf "$PREFIX/Frameworks/MoltenVK.framework"
      find "Package/Release/MoltenVK/dynamic/MoltenVK.xcframework" -name "MoltenVK.framework" -path "*ios-arm64/*" \
        -exec cp -a {} "$PREFIX/Frameworks/" \;
      if [[ ! -d "$PREFIX/Frameworks/MoltenVK.framework" ]]; then
        find "Package/Release/MoltenVK/dynamic/MoltenVK.xcframework" -name "MoltenVK.framework" | head -n 1 | xargs -I{} cp -a {} "$PREFIX/Frameworks/"
      fi
      cp -f "MoltenVK/icd/MoltenVK_icd.json" "$PREFIX/share/vulkan/icd.d/MoltenVK_icd.json"
      # Point ICD to WinARM.app/Frameworks/MoltenVK.framework/MoltenVK (relative to vulkan/icd.d/)
      env LC_ALL=C sed -i '' -E \
        's|("library_path"[[:space:]]*:[[:space:]]*")[^"]*(")|\1../../Frameworks/MoltenVK.framework/MoltenVK\2|' \
        "$PREFIX/share/vulkan/icd.d/MoltenVK_icd.json"
    )
  fi

  # B5. virglrenderer (Venus + Neptune + VirGL, render-server-mode=thread for iOS sandbox)
  if [[ ! -f "$PREFIX/lib/pkgconfig/virglrenderer.pc" ]]; then
    echo "[3D] Building virglrenderer (venus=true, neptune=true, thread mode) for iOS arm64..."
    VR_DIR="$WORK_DIR/virglrenderer"
    clone_checkout "$VIRGLRENDERER_REPO" "$VIRGLRENDERER_COMMIT" "$VR_DIR"
    rm -rf "$VR_DIR/_build"
    meson setup "$VR_DIR/_build" "$VR_DIR" --prefix="$PREFIX" --buildtype=release \
      --cross-file "$CROSS_DARWIN" \
      -Dtests=false \
      -Dcheck-gl-errors=false \
      -Dvenus=true \
      -Dneptune=true \
      -Dvulkan-dload=false \
      -Drender-server-mode=thread \
      -Dvtest=false
    meson compile -C "$VR_DIR/_build" -j "$NCPU"
    meson install -C "$VR_DIR/_build"
  fi

  # B6. Optional DXMT (Neptune D3D11/D3D10/DXGI -> Metal native iOS backend)
  if [[ "$ENABLE_DXMT" == "1" ]]; then
    if [[ "$STAGE" == "all" || "$STAGE" == "llvm15" ]]; then
      if [[ ! -f "$PREFIX/lib/libLLVMCore.a" ]]; then
        echo "[3D] Building LLVM 15.0.7 (IR-only, Ninja, trimmed) for DXMT..."
        LLVM_DIR="$(download_extract "$LLVM15_SRC" "llvm-project-15.0.7.src.patch" 3>&1 >/dev/stderr)"
        rm -rf "$LLVM_DIR/_build"
        cmake_clean_env -G Ninja -S "$LLVM_DIR/llvm" -B "$LLVM_DIR/_build" \
          -DCMAKE_INSTALL_PREFIX="$PREFIX" \
          -DCMAKE_BUILD_TYPE=Release \
          -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TC" \
          -DLLVM_ENABLE_ZSTD=OFF \
          -DLLVM_ENABLE_ZLIB=OFF \
          -DLLVM_ENABLE_LIBXML2=OFF \
          -DLLVM_ENABLE_LIBEDIT=OFF \
          -DLLVM_ENABLE_TERMINFO=OFF \
          -DLLVM_ENABLE_BINDINGS=OFF \
          -DLLVM_ENABLE_OCAMLDOC=OFF \
          -DLLVM_TARGETS_TO_BUILD="" \
          -DLLVM_BUILD_TOOLS=OFF \
          -DLLVM_BUILD_UTILS=OFF \
          -DLLVM_INCLUDE_UTILS=OFF \
          -DLLVM_INCLUDE_TESTS=OFF \
          -DLLVM_INCLUDE_EXAMPLES=OFF \
          -DLLVM_INCLUDE_BENCHMARKS=OFF \
          -DLLVM_INCLUDE_DOCS=OFF \
          -DLLVM_ENABLE_ASSERTIONS=OFF \
          -DLLVM_VERSION_PRINTER_SHOW_HOST_TARGET_INFO=OFF
        cmake_clean_env --build "$LLVM_DIR/_build" --parallel "$NCPU"
        cmake_clean_env --install "$LLVM_DIR/_build"
      fi
    fi

    if [[ "$STAGE" == "all" || "$STAGE" == "dxmt" ]]; then
      if [[ ! -f "$PREFIX/lib/libdxmt-native.dylib" ]]; then
        echo "[3D] Building DXMT (libdxmt-native.dylib: D3D11 -> Metal) for iOS arm64..."
        DXMT_DIR="$WORK_DIR/dxmt"
        clone_checkout "$DXMT_REPO" "$DXMT_COMMIT" "$DXMT_DIR"
        git -C "$DXMT_DIR" submodule update --init --recursive --depth=1 || git -C "$DXMT_DIR" submodule update --init --recursive
        rm -rf "$DXMT_DIR/_build"
        meson setup "$DXMT_DIR/_build" "$DXMT_DIR" --prefix="$PREFIX" --buildtype=release \
          --cross-file "$CROSS_DARWIN" \
          -Dnative_llvm_path="$PREFIX"
        meson compile -C "$DXMT_DIR/_build" -j "$NCPU"
        meson install -C "$DXMT_DIR/_build"
      fi
    fi
  fi

  QEMU_GL_FLAGS=(--enable-opengl --enable-virglrenderer)
fi

if [[ "$STAGE" == "deps" || "$STAGE" == "llvm15" || "$STAGE" == "dxmt" ]]; then
  echo "[stage=$STAGE] Completed cleanly."
  exit 0
fi

# =============================================================================
# Phase C: QEMU 10.0.12 (utmapp/qemu with iOS 26 TXM brk #0x69 + WinARM 2D/3D bridge)
# =============================================================================
QEMU_TCG_FLAGS=(--enable-tcg)
QEMU_EXTRA_CFLAGS="$COMMON_CFLAGS"
QEMU_EXTRA_LDFLAGS="$COMMON_LDFLAGS"
if [[ "$TCG_MODE" == "tcti" ]]; then
  echo "[TCG] Building QEMU in NO-JIT AArch64 TCTI threaded SIMD interpreter mode (UTM SE engine)"
  QEMU_TCG_FLAGS+=(--enable-tcg-threaded-interpreter)
  QEMU_EXTRA_CFLAGS="$COMMON_CFLAGS -Wno-unused-command-line-argument"
  QEMU_EXTRA_LDFLAGS="$COMMON_LDFLAGS -Wl,-no_deduplicate -Wl,-random_uuid -Wl,-no_compact_unwind"
elif [[ "$TCG_MODE" == "tci" ]]; then
  echo "[TCG] Building QEMU in NO-JIT classic TCI interpreter mode (--enable-tcg-interpreter)"
  QEMU_TCG_FLAGS+=(--enable-tcg-interpreter)
else
  echo "[TCG] Building QEMU in native JIT TCG mode (requires StikDebug/JIT on iOS)"
fi

QEMU_DIR="$WORK_DIR/qemu-10.0.12-utm"
QEMU_MARKER="$PREFIX/lib/.winarm_qemu_3d_${ENABLE_3D}_tcg_${TCG_MODE}_syms6"
if [[ ! -f "$PREFIX/lib/libqemu-aarch64-softmmu.dylib" || ! -f "$QEMU_MARKER" ]]; then
  if [[ ! -f "$WORK_DIR/src/qemu-10.0.12-utm.tar.xz" ]]; then
    curl -fSL --retry 4 --retry-delay 5 -o "$WORK_DIR/src/qemu-10.0.12-utm.tar.xz" "$QEMU_SRC"
  fi
  rm -rf "$QEMU_DIR"
  echo "[unpack] qemu-10.0.12-utm"
  tar -xf "$WORK_DIR/src/qemu-10.0.12-utm.tar.xz" -C "$WORK_DIR"
  if [[ ! -d "$QEMU_DIR" ]]; then
    ALT_DIR="$(find "$WORK_DIR" -maxdepth 1 -type d -name 'qemu-*' | head -n 1)"
    test -n "$ALT_DIR"
    QEMU_DIR="$ALT_DIR"
  fi
  fetch_patch "qemu-10.0.12-utm.patch"
  echo "[patch] qemu-10.0.12-utm.patch"
  patch -d "$QEMU_DIR" -p1 < "$WORK_DIR/patches/qemu-10.0.12-utm.patch"
  echo "[patch] Applying WinARM 2D+3D Metal/ANGLE Display/Input/Audio bridge"
  python3 "$PATCHES_DIR/apply_winarm_patch.py" "$QEMU_DIR" "$PATCHES_DIR"
  if [[ -f "$QEMU_DIR/tcg/aarch64-tcti/tcti-gadget-gen.py" ]]; then
    chmod +x "$QEMU_DIR/tcg/aarch64-tcti/tcti-gadget-gen.py"
  fi

  export MESON="$(command -v meson)"
  rm -rf "$QEMU_DIR/_build"
  mkdir -p "$QEMU_DIR/_build"
  (
    cd "$QEMU_DIR/_build"
    ../configure \
      --prefix="$PREFIX" \
      --cross-prefix="" \
      --cpu=aarch64 \
      --target-list=aarch64-softmmu \
      --enable-shared-lib \
      "${QEMU_TCG_FLAGS[@]}" \
      --enable-slirp \
      --enable-zstd \
      --enable-ucontext \
      --with-coroutine=libucontext \
      "${QEMU_GL_FLAGS[@]}" \
      --disable-hvf \
      --disable-cocoa \
      --disable-sdl \
      --disable-gtk \
      --disable-vnc \
      --disable-spice \
      --disable-coreaudio \
      --disable-slirp-smbd \
      --disable-guest-agent \
      --disable-docs \
      --disable-werror \
      --disable-debug-info \
      --disable-tools \
      --extra-cflags="$QEMU_EXTRA_CFLAGS" \
      --extra-ldflags="$QEMU_EXTRA_LDFLAGS" \
      --cc="$CC_BIN $TARGET_TRIPLE" \
      --cxx="$CXX_BIN $TARGET_TRIPLE" \
      --objcc="$CC_BIN $TARGET_TRIPLE"

    ninja -j"$NCPU" libqemu-aarch64-softmmu.dylib || ninja -j"$NCPU" qemu-aarch64-softmmu
    QEMU_DYLIB="$(find . -maxdepth 2 -name 'libqemu-aarch64-softmmu*.dylib' | head -n 1)"
    test -n "$QEMU_DYLIB"
    echo "[diag] Found built QEMU dylib: $QEMU_DYLIB"
    echo "[diag] TCG config flags in config-host.h:"
    grep -E "CONFIG_TCG_INTERPRETER|CONFIG_TCG_THREADED_INTERPRETER" config-host.h 2>&1 || true
    if [[ "$TCG_MODE" == "tcti" ]]; then
      grep -Eq "^#define CONFIG_TCG_THREADED_INTERPRETER([[:space:]]|$)" config-host.h || { echo "ERROR: CONFIG_TCG_THREADED_INTERPRETER was NOT enabled!" >&2; exit 1; }
      echo "[diag] Confirmed: CONFIG_TCG_THREADED_INTERPRETER is defined (NO-JIT AArch64 TCTI build)!"
    elif [[ "$TCG_MODE" == "tci" ]]; then
      grep -Eq "^#define CONFIG_TCG_INTERPRETER([[:space:]]|$)" config-host.h || { echo "ERROR: CONFIG_TCG_INTERPRETER was NOT enabled!" >&2; exit 1; }
      echo "[diag] Confirmed: CONFIG_TCG_INTERPRETER is defined (NO-JIT TCI build)!"
    fi
    echo "[diag] Generated system/qemu-ld64.symbols:"
    cat system/qemu-ld64.symbols 2>&1 || true
    echo "[diag] winarm/qemu symbols in RAW $QEMU_DYLIB (before strip):"
    nm -gU "$QEMU_DYLIB" | grep -E 'winarm|qemu_init|qemu_main_loop|qemu_cleanup' || true
    cp -f "$QEMU_DYLIB" "$PREFIX/lib/libqemu-aarch64-softmmu.dylib"
  )
  rm -f "$PREFIX/lib/.winarm_qemu_3d_"*
  touch "$QEMU_MARKER"
fi

# Handle alternate QEMU dir name when restored from cache
if [[ ! -d "$QEMU_DIR/pc-bios" ]]; then
  ALT_DIR="$(find "$WORK_DIR" -maxdepth 1 -type d -name 'qemu-*' | head -n 1 || true)"
  if [[ -n "$ALT_DIR" ]]; then
    QEMU_DIR="$ALT_DIR"
  fi
fi

# Copy EDK2 ARM64 UEFI firmware
echo "[firmware] Extracting EDK2 ARM64 UEFI images..."
if [[ -f "$QEMU_DIR/pc-bios/edk2-aarch64-code.fd.bz2" ]]; then
  bunzip2 -c "$QEMU_DIR/pc-bios/edk2-aarch64-code.fd.bz2" > "$OUT_ROOT/firmware/edk2-aarch64-code.fd"
  bunzip2 -c "$QEMU_DIR/pc-bios/edk2-arm-vars.fd.bz2" > "$OUT_ROOT/firmware/edk2-arm-vars.fd"
  if [[ -f "$QEMU_DIR/pc-bios/efi-virtio.rom" ]]; then
    cp -f "$QEMU_DIR/pc-bios/efi-virtio.rom" "$OUT_ROOT/firmware/"
  fi
elif [[ ! -f "$OUT_ROOT/firmware/edk2-aarch64-code.fd" ]]; then
  RAW_BIOS="https://raw.githubusercontent.com/utmapp/qemu/v10.0.12-utm/pc-bios"
  for bz in edk2-aarch64-code.fd.bz2 edk2-arm-vars.fd.bz2; do
    curl -fSL --retry 4 --retry-delay 3 "$RAW_BIOS/$bz" | bunzip2 -c > "$OUT_ROOT/firmware/${bz%.bz2}"
  done
  curl -fSL --retry 4 --retry-delay 3 -o "$OUT_ROOT/firmware/efi-virtio.rom" "$RAW_BIOS/efi-virtio.rom" || true
fi

# =============================================================================
# Phase D: Stage dynamic libraries, frameworks, Vulkan ICDs & rewrite @rpath
# =============================================================================
echo "[stage] Staging dynamic libraries & frameworks into $OUT_ROOT..."
rm -rf "$OUT_ROOT/lib" "$OUT_ROOT/Frameworks" "$OUT_ROOT/vulkan/icd.d"
mkdir -p "$OUT_ROOT/lib" "$OUT_ROOT/Frameworks" "$OUT_ROOT/vulkan/icd.d"

cp -f "$PREFIX/lib/libqemu-aarch64-softmmu.dylib" "$OUT_ROOT/lib/"

# Stage dlopen'd / runtime-loaded 3D components explicitly
if [[ "$ENABLE_3D" == "1" ]]; then
  for extra in libEGL.dylib libGLESv2.dylib libANGLE-shared.dylib libepoxy.0.dylib libvulkan.1.dylib libvirglrenderer.1.dylib libdxmt-native.dylib; do
    if [[ -f "$PREFIX/lib/$extra" ]]; then
      cp -fL "$PREFIX/lib/$extra" "$OUT_ROOT/lib/$extra"
    fi
  done
  if [[ -d "$PREFIX/Frameworks/MoltenVK.framework" ]]; then
    cp -a "$PREFIX/Frameworks/MoltenVK.framework" "$OUT_ROOT/Frameworks/"
  fi
  if [[ -f "$PREFIX/share/vulkan/icd.d/MoltenVK_icd.json" ]]; then
    cp -f "$PREFIX/share/vulkan/icd.d/MoltenVK_icd.json" "$OUT_ROOT/vulkan/icd.d/"
  fi
fi

resolve_deps() {
  local changed=1
  while [[ $changed -eq 1 ]]; do
    changed=0
    for f in "$OUT_ROOT/lib/"*.dylib; do
      [[ -f "$f" ]] || continue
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
        # Check Frameworks (e.g., MoltenVK.framework/MoltenVK)
        if [[ -d "$PREFIX/Frameworks/${dep_base}.framework" ]]; then
          if [[ ! -d "$OUT_ROOT/Frameworks/${dep_base}.framework" ]]; then
            cp -a "$PREFIX/Frameworks/${dep_base}.framework" "$OUT_ROOT/Frameworks/"
          fi
          if [[ "$dep" != "@rpath/${dep_base}.framework/${dep_base}" ]]; then
            install_name_tool -change "$dep" "@rpath/${dep_base}.framework/${dep_base}" "$f" || true
          fi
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

# Ensure MoltenVK.framework binary has @rpath install name
if [[ -f "$OUT_ROOT/Frameworks/MoltenVK.framework/MoltenVK" ]]; then
  install_name_tool -id "@rpath/MoltenVK.framework/MoltenVK" "$OUT_ROOT/Frameworks/MoltenVK.framework/MoltenVK" || true
fi

# Strip local symbols (keeps exported symbols intact) on auxiliary libs;
# verify libqemu-aarch64-softmmu.dylib keeps _winarm_set_callbacks!
for f in "$OUT_ROOT/lib/"*.dylib; do
  [[ -f "$f" ]] && "$STRIP_BIN" -x "$f" || true
done
echo "[diag] winarm symbols in FINAL stripped libqemu-aarch64-softmmu.dylib:"
nm -gU "$OUT_ROOT/lib/libqemu-aarch64-softmmu.dylib" | grep -E 'winarm|qemu_init' || true

echo "[done] Staged 3D sysroot contents & linkage:"
ls -lh "$OUT_ROOT/lib/" "$OUT_ROOT/Frameworks/" "$OUT_ROOT/vulkan/icd.d/" "$OUT_ROOT/firmware/"
for f in "$OUT_ROOT/lib/"*.dylib; do
  echo "--- otool -L $(basename "$f") ---"
  otool -L "$f"
done

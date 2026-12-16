#!/usr/bin/env bash
# scripts/build_kernel.sh — Hanya kernel 6.6, auto-detect Kleaf / build.sh / Make
set -euo pipefail

ENABLE_NOMOUNT=${ENABLE_NOMOUNT:-false}
ENABLE_NET_OPTS=${ENABLE_NET_OPTS:-false}
BASE_VER="6.6"

echo "=== Initializing Execution Engine (Kernel 6.6 only) ==="

# Deteksi root kernel
if [ -d "kernel_workspace/common" ]; then
    KERNEL_ROOT="kernel_workspace/common"
    IS_COMMON_TREE=true
else
    KERNEL_ROOT="kernel_workspace"
    IS_COMMON_TREE=false
fi

mkdir -p out out/dist

BUILD_TIMESTAMP="$(LC_ALL=C date -u -d "@${OFFICIAL_DATE}" '+%a %b %e %H:%M:%S UTC %Y')"
echo ">>> Target Build Timestamp: ${BUILD_TIMESTAMP}"
echo ">>> Target Release Suffix : -g${OFFICIAL_HASH}"

cd "${KERNEL_ROOT}"

# 1. Stamping versi & timestamp untuk 6.6
if [ -f "build/kernel/kleaf/impl/stamp.bzl" ]; then
    sed -i "s/stable_scmversion_cmd = _get_status_at_path.*/stable_scmversion_cmd = \"echo -g${OFFICIAL_HASH}\"/g" build/kernel/kleaf/impl/stamp.bzl
    sed -i "s/-maybe-dirty//g" build/kernel/kleaf/impl/stamp.bzl
    echo "  -> Patched stamp.bzl untuk 6.6"
fi

if [ -f "init/Makefile" ] && grep -q "^build-timestamp =" init/Makefile; then
    sed -i "s|^build-timestamp = .*|build-timestamp = ${BUILD_TIMESTAMP}|g" init/Makefile
elif [ -f "scripts/mkcompile_h" ]; then
    sed -i "s|TIMESTAMP=\$KBUILD_BUILD_TIMESTAMP|TIMESTAMP=\"${BUILD_TIMESTAMP}\"|g" scripts/mkcompile_h
    sed -i "s|TIMESTAMP=\`date\`|TIMESTAMP=\"${BUILD_TIMESTAMP}\"|g" scripts/mkcompile_h
fi

# 2. Tentukan metode build
BUILT=false

# Opsi A: Kleaf (jika ada common/ dan tools/bazel)
if [ "$IS_COMMON_TREE" = "true" ] && [ -f "tools/bazel" ]; then
    echo ">>> Metode build: Kleaf/Bazel (common tree)"
    cd ..
    tools/bazel run --config=stamp --notrim \
      --action_env=SOURCE_DATE_EPOCH="$OFFICIAL_DATE" \
      --action_env=KBUILD_BUILD_TIMESTAMP="$BUILD_TIMESTAMP" \
      --action_env=STABLE_BUILD_VERSION="-g$OFFICIAL_HASH" \
      --action_env=KLEAF_KERNEL_BUILD_VERSION="-g$OFFICIAL_HASH" \
      --action_env=KLEAF_SKIP_ABI_CHECKS=true \
      --action_env=KLEAF_USER=android-build \
      //common:kernel_aarch64_dist -- --destdir=out/dist
    BUILT=true
fi

# Opsi B: build/build.sh (legacy/hermetic)
if [ "$BUILT" = "false" ] && [ -f "../build/build.sh" ]; then
    echo ">>> Metode build: build/build.sh"
    export DIST_DIR="$(pwd)/out/dist"
    export KERNEL_DIR="."
    export BUILD_CONFIG="build.config.gki.aarch64"
    export SOURCE_DATE_EPOCH="$OFFICIAL_DATE"
    export KBUILD_BUILD_TIMESTAMP="$BUILD_TIMESTAMP"
    export EXTRA_LINUX_VERSION="-g${OFFICIAL_HASH}"
    bash ../build/build.sh
    BUILT=true
elif [ "$BUILT" = "false" ] && [ -f "build/build.sh" ]; then
    echo ">>> Metode build: build/build.sh (root)"
    export DIST_DIR="$(pwd)/out/dist"
    export SOURCE_DATE_EPOCH="$OFFICIAL_DATE"
    export KBUILD_BUILD_TIMESTAMP="$BUILD_TIMESTAMP"
    export EXTRA_LINUX_VERSION="-g${OFFICIAL_HASH}"
    bash build/build.sh
    BUILT=true
fi

# Opsi C: Direct Make (single-tree HyperOS / custom kernel)
if [ "$BUILT" = "false" ]; then
    echo ">>> Metode build: Direct Make (single-tree)"
    export ARCH=arm64
    export SUBARCH=arm64
    export CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
    export KBUILD_BUILD_TIMESTAMP="$BUILD_TIMESTAMP"
    export KBUILD_BUILD_USER="android-build"
    export KBUILD_BUILD_HOST="github-actions"
    export LOCALVERSION="-g${OFFICIAL_HASH}"

    DEFCONFIG=""
    for c in arch/arm64/configs/gki_defconfig arch/arm64/configs/rodin_defconfig; do
        [ -f "$c" ] && DEFCONFIG="$c" && break
    done
    [ -z "$DEFCONFIG" ] && { echo "[-] Defconfig tidak ditemukan"; exit 1; }

    make O=out ARCH=arm64 "$(basename "$DEFCONFIG")"
    make O=out ARCH=arm64 -j$(nproc) Image
    cp -f out/arch/arm64/boot/Image out/dist/Image
    BUILT=true
fi

# 3. Ambil hasil Image
IMAGE_PATH="$(find out/dist -type f -name 'Image' -print -quit || true)"
[ -z "$IMAGE_PATH" ] && IMAGE_PATH="$(find out -type f -path '*/arch/arm64/boot/Image' -print -quit || true)"

if [ -z "${IMAGE_PATH}" ] || [ ! -f "${IMAGE_PATH}" ]; then
    echo "[-] Tidak ada Image yang dihasilkan!" >&2
    exit 1
fi

echo ">>> Image dipilih: ${IMAGE_PATH}"
cp -f "${IMAGE_PATH}" out/Image

echo ">>> Mengekstrak versi runtime kernel..."
KERNEL_VERSION_STRING=$(strings out/Image | grep -E "Linux version [0-9]" | head -n 1 || true)
[ -n "$KERNEL_VERSION_STRING" ] && echo "    $KERNEL_VERSION_STRING"

# 4. Validasi Kconfig
if [ "$ENABLE_NOMOUNT" = "true" ] || [ "$ENABLE_NET_OPTS" = "true" ]; then
    echo "::group::Custom Kconfig Integration Report"
    CONFIG_SRC=""
    [ -f "out/dist/config.gz" ] && CONFIG_SRC="out/dist/config.gz"
    [ -z "$CONFIG_SRC" ] && [ -f "out/.config" ] && CONFIG_SRC="out/.config"
    [ -z "$CONFIG_SRC" ] && [ -f ".config" ] && CONFIG_SRC=".config"
    if [ -n "$CONFIG_SRC" ]; then
        echo ">>> Sumber config: $CONFIG_SRC"
        for CFG in CONFIG_NOMOUNT CONFIG_TCP_CONG_BBR CONFIG_TCP_CONG_CAKE CONFIG_TCP_FASTOPEN; do
            if [[ "$CONFIG_SRC" == *.gz ]]; then
                VAL=$(zgrep -E "^${CFG}=" "$CONFIG_SRC" | cut -d'=' -f2 || true)
            else
                VAL=$(grep -E "^${CFG}=" "$CONFIG_SRC" | cut -d'=' -f2 || true)
            fi
            [ "$VAL" = "y" ] && printf "  [ PASS ] %-30s = y\n" "$CFG" || printf "  [ DROP ] %-30s = MISSING\n" "$CFG"
        done
    fi
    echo "::endgroup::"
fi

cd ..
echo ">>> Build selesai"

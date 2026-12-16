#!/usr/bin/env bash
# scripts/build_kernel.sh — RODIN-Kernel 6.6 build (auto-detect build method + error log lengkap)
set -euo pipefail

ENABLE_NOMOUNT=${ENABLE_NOMOUNT:-false}
ENABLE_NET_OPTS=${ENABLE_NET_OPTS:-false}
BASE_VER="6.6"

echo "=== Initializing Build Engine (Kernel 6.6 only) ==="

if [ -d "kernel_workspace/common" ] && [ -f "kernel_workspace/common/Makefile" ]; then
    KERNEL_ROOT="kernel_workspace/common"
    IS_COMMON=true
else
    KERNEL_ROOT="kernel_workspace"
    IS_COMMON=false
fi

mkdir -p out out/dist

BUILD_TIMESTAMP="$(LC_ALL=C date -u -d "@${OFFICIAL_DATE}" '+%a %b %e %H:%M:%S UTC %Y')"
echo ">>> Target Build Timestamp: ${BUILD_TIMESTAMP}"
echo ">>> Target Release Suffix : -g${OFFICIAL_HASH}"

cd "${KERNEL_ROOT}"

echo ">>> Hard-stamping release suffix and timestamp..."

if [ -f "init/Makefile" ] && grep -q "^build-timestamp =" init/Makefile 2>/dev/null; then
    sed -i "s|^build-timestamp = .*|build-timestamp = ${BUILD_TIMESTAMP}|g" init/Makefile
    echo "  -> Patched init/Makefile"
elif [ -f "scripts/mkcompile_h" ]; then
    sed -i "s|TIMESTAMP=\$KBUILD_BUILD_TIMESTAMP|TIMESTAMP=\"${BUILD_TIMESTAMP}\"|g" scripts/mkcompile_h 2>/dev/null || true
    sed -i "s|TIMESTAMP=\`date\`|TIMESTAMP=\"${BUILD_TIMESTAMP}\"|g" scripts/mkcompile_h 2>/dev/null || true
    echo "  -> Patched scripts/mkcompile_h"
fi

if [ -f "scripts/setlocalversion" ]; then
    sed -i 's/echo "\$res"/res="${res%%-g*}"; res="${res%-maybe-dirty}"; res="${res%-dirty}"; echo "${res}-g'"${OFFICIAL_HASH}"'"/g' scripts/setlocalversion 2>/dev/null || true
    echo "  -> Patched scripts/setlocalversion"
fi

cd ..

BUILT=false

# Method 1: build/build.sh jika ada
if [ -f "kernel_workspace/build/build.sh" ]; then
    echo ">>> Method 1: build/build.sh"
    cd kernel_workspace
    export DIST_DIR="$(pwd)/out/dist"
    export SOURCE_DATE_EPOCH="$OFFICIAL_DATE"
    export KBUILD_BUILD_TIMESTAMP="$BUILD_TIMESTAMP"
    export EXTRA_LINUX_VERSION="-g${OFFICIAL_HASH}"
    if [ "$IS_COMMON" = "true" ]; then
        export KERNEL_DIR="common"
    else
        export KERNEL_DIR="."
    fi
    BUILD_CONFIG=""
    for cfg in build.config.gki.aarch64 build.config.gki build.config.rodin build.config.hyperos; do
        [ -f "$cfg" ] && BUILD_CONFIG="$cfg" && break
    done
    [ -z "$BUILD_CONFIG" ] && { echo "[-] No build.config.* found"; exit 1; }
    export BUILD_CONFIG
    bash build/build.sh
    BUILT=true
    cd ..
fi

# Method 2: Kleaf/Bazel
if [ "$BUILT" = "false" ] && [ -f "kernel_workspace/tools/bazel" ]; then
    echo ">>> Method 2: Kleaf/Bazel"
    cd kernel_workspace
    TARGET="//common:kernel_aarch64_dist"
    [ "$IS_COMMON" = "false" ] && TARGET="//:kernel_aarch64_dist"
    tools/bazel run --config=stamp \
      --notrim \
      --action_env=SOURCE_DATE_EPOCH="$OFFICIAL_DATE" \
      --action_env=KBUILD_BUILD_TIMESTAMP="$BUILD_TIMESTAMP" \
      --action_env=STABLE_BUILD_VERSION="-g$OFFICIAL_HASH" \
      --action_env=KLEAF_KERNEL_BUILD_VERSION="-g$OFFICIAL_HASH" \
      --action_env=KLEAF_SKIP_ABI_CHECKS=true \
      --action_env=KLEAF_USER=android-build \
      "$TARGET" -- --destdir=out/dist
    BUILT=true
    cd ..
fi

# Method 3: Direct Make (LLVM=1)
if [ "$BUILT" = "false" ]; then
    echo ">>> Method 3: Direct make (LLVM=1)"
    cd "${KERNEL_ROOT}"

    export ARCH=arm64
    export SUBARCH=arm64
    export LLVM=1
    export LLVM_IAS=1
    export CC=clang
    export LD=ld.lld
    export AR=llvm-ar
    export NM=llvm-nm
    export OBJCOPY=llvm-objcopy
    export OBJDUMP=llvm-objdump
    export STRIP=llvm-strip
    export READELF=llvm-readelf
    export HOSTCC=clang
    export HOSTCXX=clang++
    export HOSTLD=ld.lld
    export HOSTAR=llvm-ar
    export CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
    export KBUILD_BUILD_TIMESTAMP="$BUILD_TIMESTAMP"
    export KBUILD_BUILD_USER="android-build"
    export KBUILD_BUILD_HOST="github-actions"
    export LOCALVERSION="-g${OFFICIAL_HASH}"
    export KCFLAGS="-Wno-error"

    DEFCONFIG=""
    if [ -f /tmp/selected_defconfig.txt ]; then
        DEFCONFIG=$(cat /tmp/selected_defconfig.txt)
    fi
    if [ -z "$DEFCONFIG" ] || [ ! -f "$DEFCONFIG" ]; then
        while IFS= read -r candidate; do
            [ -n "$candidate" ] && DEFCONFIG="$candidate" && break
        done < <(find arch/arm64/configs -maxdepth 3 -type f \( \
            -name '*rodin*defconfig*' -o \
            -name '*hyperos*defconfig*' -o \
            -name 'vendor/*defconfig*' -o \
            -name '*xiaomi*defconfig*' -o \
            -name 'gki_defconfig' -o \
            -name '*gki*defconfig*' \
            \) 2>/dev/null | sort)
    fi
    if [ -z "$DEFCONFIG" ] || [ ! -f "$DEFCONFIG" ]; then
        DEFCONFIG=$(find arch/arm64/configs -maxdepth 2 -name '*defconfig' 2>/dev/null | head -n 1 || true)
    fi
    if [ -z "$DEFCONFIG" ] || [ ! -f "$DEFCONFIG" ]; then
        echo "[-] No defconfig found for direct make"
        exit 1
    fi
    echo "  Using defconfig: $DEFCONFIG"

    rm -rf out
    mkdir -p out

    LOG_FILE="$(pwd)/../out/build.log"

    echo ">>> Running make defconfig..."
    make O=out ARCH=arm64 "$(basename "$DEFCONFIG")" 2>&1 | tee "$LOG_FILE"

    echo ">>> Running olddefconfig..."
    make O=out ARCH=arm64 olddefconfig 2>&1 | tee -a "$LOG_FILE"

    echo ">>> Compiling Image..."
    if ! make O=out ARCH=arm64 -j"$(nproc)" Image 2>&1 | tee -a "$LOG_FILE"; then
        echo ""
        echo "======================================================"
        echo "  BUILD FAILED — ACTUAL ERROR LINES (TAIL)            "
        echo "======================================================"
        grep -nE "error:|fatal error:|ld\.lld:|clang: error|Error [0-9]|No rule to make|undefined symbol|BTF|pahole" "$LOG_FILE" | tail -n 60 || true
        echo "======================================================"
        echo "Full log saved at: $LOG_FILE"
        exit 1
    fi

    mkdir -p out/dist
    cp -f out/arch/arm64/boot/Image out/dist/Image
    cp -f out/arch/arm64/boot/Image.gz out/dist/Image.gz 2>/dev/null || true

    BUILT=true
    cd ..
fi

IMAGE_PATH="$(find kernel_workspace/out/dist -type f -name 'Image' -print -quit 2>/dev/null || true)"
[ -z "$IMAGE_PATH" ] && IMAGE_PATH="$(find kernel_workspace/out -type f -path '*arch/arm64/boot/Image' -print -quit 2>/dev/null || true)"
[ -z "$IMAGE_PATH" ] && IMAGE_PATH="$(find kernel_workspace -type f -name 'Image' -print -quit 2>/dev/null || true)"

if [ -z "${IMAGE_PATH}" ] || [ ! -f "${IMAGE_PATH}" ]; then
    echo "[-] No compiled Image produced!" >&2
    exit 1
fi

echo ">>> Selected Image: ${IMAGE_PATH}"
cp -f "${IMAGE_PATH}" out/Image

echo ">>> Extracting kernel runtime version..."
KV=$(strings out/Image | grep -E "Linux version [0-9]" | head -n 1 || true)
[ -z "$KV" ] && KV=$(strings out/Image | grep -i "Linux version" | head -n 1 || true)
[ -n "$KV" ] && echo "    $KV" || echo "    [!] Could not read banner"

if [ "$ENABLE_NOMOUNT" = "true" ] || [ "$ENABLE_NET_OPTS" = "true" ]; then
    echo "::group::Custom Kconfig Validation Report"
    CONFIG_SRC=""
    for c in kernel_workspace/out/dist/config.gz kernel_workspace/out/.config kernel_workspace/.config; do
        [ -f "$c" ] && CONFIG_SRC="$c" && break
    done

    if [ -n "$CONFIG_SRC" ]; then
        echo ">>> Source: $CONFIG_SRC"
        echo "----------------------------------------------"
        for CFG in CONFIG_KSU CONFIG_KSU_SUSFS CONFIG_KSU_SUSFS_SUS_PATH CONFIG_NOMOUNT \
                   CONFIG_TCP_CONG_BBR CONFIG_TCP_CONG_CAKE CONFIG_TCP_FASTOPEN; do
            if [[ "$CONFIG_SRC" == *.gz ]]; then
                VAL=$(zgrep -E "^${CFG}=" "$CONFIG_SRC" | cut -d'=' -f2 || true)
            else
                VAL=$(grep -E "^${CFG}=" "$CONFIG_SRC" | cut -d'=' -f2 || true)
            fi
            case "$VAL" in
                y) printf "  [ PASS ] %-40s = %s\n" "$CFG" "$VAL" ;;
                m) printf "  [ WARN ] %-40s = %s (Module)\n" "$CFG" "$VAL" ;;
                *) printf "  [ DROP ] %-40s = MISSING\n" "$CFG" ;;
            esac
        done
    else
        echo "[!] WARN: Could not locate compiled kernel config."
    fi
    echo "::endgroup::"
fi

echo ">>> Build execution completed"

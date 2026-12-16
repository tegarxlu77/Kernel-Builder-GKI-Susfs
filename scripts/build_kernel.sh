#!/usr/bin/env bash
# scripts/build_kernel.sh — Hanya untuk kernel 6.6
set -euo pipefail

ENABLE_NOMOUNT=${ENABLE_NOMOUNT:-false}
ENABLE_NET_OPTS=${ENABLE_NET_OPTS:-false}
BASE_VER="6.6"   # Hard-coded, hanya 6.6

echo "=== Initializing Execution Engine (Kernel 6.6 only) ==="

cd kernel_workspace
mkdir -p ../out out/dist

BUILD_TIMESTAMP="$(LC_ALL=C date -u -d "@${OFFICIAL_DATE}" '+%a %b %e %H:%M:%S UTC %Y')"
echo ">>> Target Build Timestamp: ${BUILD_TIMESTAMP}"
echo ">>> Target Release Suffix : -g${OFFICIAL_HASH}"

# 1. Release Suffix — hanya 6.6 (Kleaf path)
if [ -f "build/kernel/kleaf/impl/stamp.bzl" ]; then
    sed -i "s/stable_scmversion_cmd = _get_status_at_path.*/stable_scmversion_cmd = \"echo -g${OFFICIAL_HASH}\"/g" build/kernel/kleaf/impl/stamp.bzl
    sed -i "s/-maybe-dirty//g" build/kernel/kleaf/impl/stamp.bzl
    echo "  -> Patched stamp.bzl scmversion untuk 6.6"
fi

# 2. Build Timestamp — 6.6 menggunakan common/init/Makefile
if [ -f "common/init/Makefile" ] && grep -q "^build-timestamp =" common/init/Makefile; then
    sed -i "s|^build-timestamp = .*|build-timestamp = ${BUILD_TIMESTAMP}|g" common/init/Makefile
    echo "  -> Patched common/init/Makefile:"
    grep -n "build-timestamp =" common/init/Makefile || true
fi

echo ">>> Menandai repo sebagai clean (sanitasi modifikasi source)..."
git -C common ls-files -m | xargs -r git -C common update-index --assume-unchanged

# 3. Build method — 6.6 selalu menggunakan Kleaf/Bazel
if [ -f "tools/bazel" ]; then
    echo ">>> Kleaf/Bazel ecosystem terdeteksi untuk 6.6..."
    tools/bazel run --config=stamp \
      --notrim \
      --action_env=SOURCE_DATE_EPOCH="$OFFICIAL_DATE" \
      --action_env=KBUILD_BUILD_TIMESTAMP="$BUILD_TIMESTAMP" \
      --action_env=STABLE_BUILD_VERSION="-g$OFFICIAL_HASH" \
      --action_env=KLEAF_KERNEL_BUILD_VERSION="-g$OFFICIAL_HASH" \
      --action_env=KLEAF_SKIP_ABI_CHECKS=true \
      --action_env=KLEAF_USER=android-build \
      //common:kernel_aarch64_dist \
      -- \
      --destdir=out/dist
else
    echo "[-] ERROR: tools/bazel tidak ditemukan. Kernel 6.6 memerlukan Kleaf." >&2
    exit 1
fi

IMAGE_PATH="$(find out/dist -type f -name 'Image' -print -quit)"
if [ -z "${IMAGE_PATH}" ] || [ ! -f "${IMAGE_PATH}" ]; then
  echo "[-] Tidak ada Image yang dihasilkan!" >&2
  exit 1
fi

echo ">>> Image yang dipilih: ${IMAGE_PATH}"
cp -f "${IMAGE_PATH}" ../out/Image

echo ">>> Mengekstrak versi runtime kernel..."
KERNEL_VERSION_STRING=$(strings ../out/Image | grep -E "Linux version [0-9]" | head -n 1 || true)
[ -z "$KERNEL_VERSION_STRING" ] && KERNEL_VERSION_STRING=$(strings ../out/Image | grep -i "Linux version" | head -n 1 || true)
[ -n "$KERNEL_VERSION_STRING" ] && echo "    $KERNEL_VERSION_STRING" || echo "    [!] Tidak dapat membaca banner secara langsung."

# --- LAPORAN VALIDASI KCONFIG ---
if [ "$ENABLE_NOMOUNT" = "true" ] || [ "$ENABLE_NET_OPTS" = "true" ]; then
    echo "::group::Custom Kconfig Integration Report"
    FRAGMENT_FILE="../tools/custom_combined.fragment"
    if [ ! -f "$FRAGMENT_FILE" ]; then
        echo "[-] tools/custom.fragment tidak ditemukan. Skipping validation."
    else
        CONFIG_SRC=""
        [ -f "out/dist/config.gz" ] && CONFIG_SRC="out/dist/config.gz"
        [ -z "$CONFIG_SRC" ] && [ -f "out/dist/.config" ] && CONFIG_SRC="out/dist/.config"
        [ -z "$CONFIG_SRC" ] && CONFIG_SRC=$(find out/ -type f \( -name "config.gz" -o -name ".config" \) 2>/dev/null | head -n 1 || true)
        if [ -z "$CONFIG_SRC" ]; then
            echo "[!] WARN: Tidak dapat menemukan config target."
        else
            REQUESTED_CONFIGS=$(grep -E '^CONFIG_' "$FRAGMENT_FILE" | cut -d'=' -f1 || true)
            for CFG in $REQUESTED_CONFIGS; do
                if [[ "$CONFIG_SRC" == *.gz ]]; then
                    VAL=$(zgrep -E "^${CFG}=" "$CONFIG_SRC" | cut -d'=' -f2 || true)
                else
                    VAL=$(grep -E "^${CFG}=" "$CONFIG_SRC" | cut -d'=' -f2 || true)
                fi
                if [ "$VAL" = "y" ]; then
                    printf "  [ PASS ] %-40s = %s\n" "$CFG" "$VAL"
                elif [ "$VAL" = "m" ]; then
                    printf "  [ WARN ] %-40s = %s (Module)\n" "$CFG" "$VAL"
                else
                    printf "  [ DROP ] %-40s = MISSING/OVERRIDDEN\n" "$CFG"
                fi
            done
        fi
    fi
    echo "::endgroup::"
fi

cd ..
echo ">>> Build execution loop completed"

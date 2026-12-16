#!/usr/bin/env bash
# scripts/configure_kconfigs.sh — Auto-detect single-tree / common, khusus 6.6
set -euo pipefail

ENABLE_NOMOUNT=${ENABLE_NOMOUNT:-false}
ENABLE_NET_OPTS=${ENABLE_NET_OPTS:-false}

# Deteksi root kernel secara otomatis
if [ -d "kernel_workspace/common" ]; then
    KERNEL_ROOT="kernel_workspace/common"
else
    KERNEL_ROOT="kernel_workspace"
fi

echo "=== Configuring Kconfigs & ABI Neutralization for Kernel 6.6 ==="
echo ">>> Kernel root terdeteksi: ${KERNEL_ROOT}"

cd "${KERNEL_ROOT}"

# 1. Cari file defconfig utama
DEFCONFIG=""
for candidate in \
    arch/arm64/configs/gki_defconfig \
    arch/arm64/configs/rodin_defconfig \
    arch/arm64/configs/vendor/rodin_defconfig \
    arch/arm64/configs/vendor/gki_defconfig; do
    if [ -f "$candidate" ]; then
        DEFCONFIG="$candidate"
        break
    fi
done

if [ -z "$DEFCONFIG" ]; then
    echo "[-] ERROR: Defconfig tidak ditemukan di arch/arm64/configs/"
    exit 1
fi
echo ">>> Menggunakan defconfig: ${DEFCONFIG}"

# 2. Suntikkan opsi custom ke defconfig
if [ "$ENABLE_NOMOUNT" = "true" ]; then
    echo ">>> Mengaktifkan konfigurasi NoMount..."
    grep -q '^CONFIG_NOMOUNT=' "$DEFCONFIG" || echo "CONFIG_NOMOUNT=y" >> "$DEFCONFIG"
    # Jika NoMount punya opsi tambahan, tambahkan di sini
fi

if [ "$ENABLE_NET_OPTS" = "true" ]; then
    echo ">>> Mengaktifkan optimasi jaringan (BBR, CAKE, FastOpen, ECN)..."
    cat << 'EOF' >> "$DEFCONFIG"
CONFIG_TCP_CONG_BBR=y
CONFIG_TCP_CONG_CAKE=y
CONFIG_NET_SCH_CAKE=y
CONFIG_TCP_FASTOPEN=y
CONFIG_TCP_FASTOPEN_CLIENT=y
CONFIG_TCP_FASTOPEN_SERVER=y
CONFIG_TCP_ECN=y
CONFIG_TCP_ECN_FALLBACK=y
EOF
fi

# 3. Pastikan FinaSU / KernelSU driver aktif (jika diintegrasikan)
if [ -d "drivers/kernelsu" ] || [ -d "KernelSU" ] || [ -d "FinaSU" ]; then
    echo ">>> Mengaktifkan KSU driver di defconfig..."
    grep -q '^CONFIG_KSU=' "$DEFCONFIG" || echo "CONFIG_KSU=y" >> "$DEFCONFIG"
    grep -q '^CONFIG_KSU_SUSFS=' "$DEFCONFIG" || echo "CONFIG_KSU_SUSFS=y" >> "$DEFCONFIG"
fi

# 4. Nonaktifkan ABI checks / trimming jika Kleaf digunakan
if [ -f "build/kernel/kleaf/impl/stamp.bzl" ]; then
    echo ">>> Menonaktifkan ABI check Kleaf..."
    grep -q 'KLEAF_SKIP_ABI_CHECKS' "$DEFCONFIG" || true
fi

echo ">>> Kconfig berhasil dikonfigurasi."
cd - >/dev/null

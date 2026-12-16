#!/usr/bin/env bash
# scripts/configure_kconfigs.sh — RODIN-Kernel 6.6 (auto-detect single-tree / common-tree)
set -euo pipefail

ENABLE_NOMOUNT=${ENABLE_NOMOUNT:-false}
ENABLE_NET_OPTS=${ENABLE_NET_OPTS:-false}
INTEGRATE_FINASU=${INTEGRATE_FINASU:-true}

# === 1. Deteksi root ===
if [ -d "kernel_workspace/common" ] && [ -f "kernel_workspace/common/Makefile" ]; then
    KERNEL_ROOT="kernel_workspace/common"
    IS_COMMON=true
else
    KERNEL_ROOT="kernel_workspace"
    IS_COMMON=false
fi

echo "=== Configuring Kconfigs & ABI Neutralization for Kernel 6.6 ==="
echo ">>> Kernel root: ${KERNEL_ROOT} (IS_COMMON=${IS_COMMON})"

cd "${KERNEL_ROOT}"

# === 2. Kumpulkan fragment ===
FRAGMENT_SRC=""
for f in "../tools/custom_combined.fragment" "../../tools/custom_combined.fragment" \
         "../tools/custom.fragment" "../../tools/custom.fragment"; do
    if [ -f "$f" ]; then
        FRAGMENT_SRC="$f"
        break
    fi
done

TMP_FRAGMENT="$(mktemp)"
trap 'rm -f "$TMP_FRAGMENT"' EXIT

if [ -n "$FRAGMENT_SRC" ]; then
    echo ">>> Using external fragment: ${FRAGMENT_SRC}"
    cp "$FRAGMENT_SRC" "$TMP_FRAGMENT"
else
    echo ">>> No external fragment; creating dynamic one"
    : > "$TMP_FRAGMENT"
fi

# FinaSU + SUSFS
if [ "$INTEGRATE_FINASU" = "true" ]; then
    echo ">>> Appending FinaSU + SUSFS config"
    cat << 'EOF' >> "$TMP_FRAGMENT"
CONFIG_KSU=y
CONFIG_KSU_SUSFS=y
CONFIG_KSU_SUSFS_SUS_PATH=y
CONFIG_KSU_SUSFS_SUS_MOUNT=y
CONFIG_KSU_SUSFS_SUS_KSTAT=y
CONFIG_KSU_SUSFS_SPOOF_UNAME=y
CONFIG_KSU_SUSFS_ENABLE_LOG=y
CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS=y
CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG=y
CONFIG_KSU_SUSFS_OPEN_REDIRECT=y
CONFIG_KSU_SUSFS_SUS_MAP=y
EOF
fi

# NoMount
if [ "$ENABLE_NOMOUNT" = "true" ]; then
    echo ">>> Appending NoMount config"
    echo "CONFIG_NOMOUNT=y" >> "$TMP_FRAGMENT"
fi

# Net opts
if [ "$ENABLE_NET_OPTS" = "true" ]; then
    echo ">>> Appending network optimizations"
    cat << 'EOF' >> "$TMP_FRAGMENT"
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

# === 3. Cari defconfig ===
DEFCONFIG=""
for candidate in \
    arch/arm64/configs/rodin_defconfig \
    arch/arm64/configs/gki_defconfig \
    arch/arm64/configs/hyperos_defconfig \
    arch/arm64/configs/vendor/rodin_defconfig \
    arch/arm64/configs/vendor/gki_defconfig \
    arch/arm64/configs/vendor/hyperos_defconfig; do
    if [ -f "$candidate" ]; then
        DEFCONFIG="$candidate"
        break
    fi
done

if [ -z "$DEFCONFIG" ]; then
    DEFCONFIG=$(find arch/arm64/configs -maxdepth 2 -type f -name '*defconfig' 2>/dev/null | head -n 1 || true)
fi

if [ -z "$DEFCONFIG" ] || [ ! -f "$DEFCONFIG" ]; then
    echo "[-] ERROR: No defconfig found in arch/arm64/configs/"
    exit 1
fi
echo ">>> Using defconfig: ${DEFCONFIG}"

# === 4. Merge fragment into defconfig (replace existing keys) ===
while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ -z "${line// }" ]] && continue
    key="${line%%=*}"
    # Preserve original formatting (do not rewrite config-defined values)
    sed -i "/^${key}=/d" "$DEFCONFIG"
    echo "$line" >> "$DEFCONFIG"
done < "$TMP_FRAGMENT"

# === 5. Pastikan LSM memuat kernelsu ===
if ! grep -q 'kernelsu' "$DEFCONFIG"; then
    if grep -q '^CONFIG_LSM=' "$DEFCONFIG"; then
        sed -i 's/^CONFIG_LSM="\(.*\)"/CONFIG_LSM="\1,kernelsu"/' "$DEFCONFIG"
    else
        echo 'CONFIG_LSM="landlock,lockdown,yama,integrity,selinux,bpf,kernelsu"' >> "$DEFCONFIG"
    fi
    echo ">>> Added kernelsu to CONFIG_LSM"
fi

# Wajib aktif
for req in CONFIG_KALLSYMS CONFIG_KPROBES CONFIG_MODULES; do
    grep -q "^${req}=y" "$DEFCONFIG" || echo "${req}=y" >> "$DEFCONFIG"
done

# === 6. Netralisasi ABI check & trimming ===
echo ">>> Neutralizing ABI checks & trimming for 6.6..."

# build.config.*
for cfg in build.config.gki.aarch64 build.config.gki build.config.rodin build.config.*; do
    [ -f "$cfg" ] || continue
    sed -i 's/^TRIM_NONLISTED_KMI=.*/TRIM_NONLISTED_KMI=n/' "$cfg" 2>/dev/null || true
    sed -i 's/^KMI_SYMBOL_LIST_STRICT_MODE=.*/KMI_SYMBOL_LIST_STRICT_MODE=n/' "$cfg" 2>/dev/null || true
done

# stamp.bzl (Kleaf)
if [ -f "build/kernel/kleaf/impl/stamp.bzl" ]; then
    sed -i "s/stable_scmversion_cmd = _get_status_at_path.*/stable_scmversion_cmd = \"echo -g${OFFICIAL_HASH:-local}\"/g" build/kernel/kleaf/impl/stamp.bzl
    sed -i "s/-maybe-dirty//g" build/kernel/kleaf/impl/stamp.bzl
    echo "  -> Patched stamp.bzl"
fi

# kernel.bzl (Kleaf trim flag)
if [ -f "build/kernel/kleaf/impl/kernel.bzl" ]; then
    sed -i 's/trim_kernel_build=.*/trim_kernel_build = False,/g' build/kernel/kleaf/impl/kernel.bzl 2>/dev/null || true
fi

# === 7. Ringkasan ===
echo ">>> Injected config summary:"
grep -E '^(CONFIG_KSU|CONFIG_NOMOUNT|CONFIG_TCP_CONG_BBR|CONFIG_TCP_CONG_CAKE|CONFIG_LSM)=' "$DEFCONFIG" || true

echo ">>> Kconfig berhasil dikonfigurasi."
cd - >/dev/null

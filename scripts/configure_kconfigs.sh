#!/usr/bin/env bash
# scripts/configure_kconfigs.sh — RODIN-Kernel 6.6 + SUSFS
set -euo pipefail

ENABLE_NOMOUNT=${ENABLE_NOMOUNT:-false}
ENABLE_NET_OPTS=${ENABLE_NET_OPTS:-false}
INTEGRATE_FINASU=${INTEGRATE_FINASU:-true}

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
    : > "$TMP_FRAGMENT"
fi

# === FinaSU + SUSFS configs ===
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

if [ "$ENABLE_NOMOUNT" = "true" ]; then
    echo "CONFIG_NOMOUNT=y" >> "$TMP_FRAGMENT"
fi

if [ "$ENABLE_NET_OPTS" = "true" ]; then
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

# Build stabilizers
cat << 'EOF' >> "$TMP_FRAGMENT"
CONFIG_WERROR=n
CONFIG_MODULE_COMPRESS_NONE=y
CONFIG_DEBUG_INFO_BTF=n
CONFIG_GENDWARFKSYMS=n
EOF

# === Cari defconfig ===
DEFCONFIG=""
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

if [ -z "$DEFCONFIG" ]; then
    for candidate in arch/arm64/configs/rodin_defconfig arch/arm64/configs/gki_defconfig arch/arm64/configs/defconfig; do
        [ -f "$candidate" ] && DEFCONFIG="$candidate" && break
    done
fi
[ -z "$DEFCONFIG" ] && DEFCONFIG=$(find arch/arm64/configs -maxdepth 2 -name '*defconfig' 2>/dev/null | head -n 1 || true)

if [ -z "$DEFCONFIG" ] || [ ! -f "$DEFCONFIG" ]; then
    echo "[-] ERROR: No defconfig found"
    exit 1
fi
echo ">>> Using defconfig: ${DEFCONFIG}"
echo "${DEFCONFIG}" > /tmp/selected_defconfig.txt

# === Merge fragment ===
while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ -z "${line// }" ]] && continue
    key="${line%%=*}"
    sed -i "/^${key}=/d" "$DEFCONFIG"
    echo "$line" >> "$DEFCONFIG"
done < "$TMP_FRAGMENT"

# === LSM ===
if ! grep -q 'kernelsu' "$DEFCONFIG"; then
    if grep -q '^CONFIG_LSM=' "$DEFCONFIG"; then
        sed -i 's/^CONFIG_LSM="\(.*\)"/CONFIG_LSM="\1,kernelsu"/' "$DEFCONFIG"
    else
        echo 'CONFIG_LSM="landlock,lockdown,yama,integrity,selinux,bpf,kernelsu"' >> "$DEFCONFIG"
    fi
fi

for req in CONFIG_KALLSYMS CONFIG_KPROBES CONFIG_MODULES; do
    grep -q "^${req}=y" "$DEFCONFIG" || echo "${req}=y" >> "$DEFCONFIG"
done

# === SUSFS hook fallback ===
if [ "$INTEGRATE_FINASU" = "true" ]; then
    if [ -f "fs/susfs.c" ] && [ -f "fs/Makefile" ] && ! grep -q 'susfs\.o' fs/Makefile; then
        echo 'obj-$(CONFIG_KSU_SUSFS) += susfs.o' >> fs/Makefile
        echo ">>> Added susfs.o to fs/Makefile (fallback)"
    fi
    if ! grep -rqlE '^config KSU_SUSFS[[:space:]]*$' --include='Kconfig*' . 2>/dev/null; then
        if [ -f "fs/Kconfig" ]; then
            cat >> fs/Kconfig <<'KCFG'

config KSU_SUSFS
    bool "KernelSU - SUSFS"
    default n
KCFG
            echo ">>> Added KSU_SUSFS config to fs/Kconfig (fallback)"
        fi
    fi
fi

# === NoMount hook ===
if [ "$ENABLE_NOMOUNT" = "true" ]; then
    if [ -f "fs/Makefile" ] && ! grep -q 'nomount/' fs/Makefile; then
        echo 'obj-$(CONFIG_NOMOUNT) += nomount/' >> fs/Makefile
    fi
    if [ -f "fs/Kconfig" ] && ! grep -q 'fs/nomount/Kconfig' fs/Kconfig; then
        echo 'source "fs/nomount/Kconfig"' >> fs/Kconfig
    fi
fi

# === ABI neutralization ===
for cfg in build.config.gki.aarch64 build.config.gki build.config.rodin build.config.*; do
    [ -f "$cfg" ] || continue
    sed -i 's/^TRIM_NONLISTED_KMI=.*/TRIM_NONLISTED_KMI=n/' "$cfg" 2>/dev/null || true
    sed -i 's/^KMI_SYMBOL_LIST_STRICT_MODE=.*/KMI_SYMBOL_LIST_STRICT_MODE=n/' "$cfg" 2>/dev/null || true
done

if [ -f "build/kernel/kleaf/impl/stamp.bzl" ]; then
    sed -i "s/stable_scmversion_cmd = _get_status_at_path.*/stable_scmversion_cmd = \"echo -g${OFFICIAL_HASH:-local}\"/g" build/kernel/kleaf/impl/stamp.bzl
    sed -i "s/-maybe-dirty//g" build/kernel/kleaf/impl/stamp.bzl
fi

if [ -f "build/kernel/kleaf/impl/kernel.bzl" ]; then
    sed -i 's/trim_kernel_build=.*/trim_kernel_build = False,/g' build/kernel/kleaf/impl/kernel.bzl 2>/dev/null || true
fi

echo ">>> Injected config summary:"
grep -E '^(CONFIG_KSU|CONFIG_KSU_SUSFS|CONFIG_NOMOUNT|CONFIG_TCP_CONG_BBR|CONFIG_LSM|CONFIG_WERROR)=' "$DEFCONFIG" || true

echo ">>> Kconfig berhasil dikonfigurasi."
cd - >/dev/null

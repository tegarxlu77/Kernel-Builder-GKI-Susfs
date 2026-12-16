#!/usr/bin/env bash
# scripts/inject_FinaSU.sh — FinaSU integration for RODIN-Kernel 6.6
set -euo pipefail

FINA_REPO="${FINA_REPO:-https://github.com/LyraVoid/FinaSU.git}"
FINA_BRANCH="${FINA_BRANCH:-master}"
MANAGER_DIR="FinaSU"

cd kernel_workspace

# === 1. Deteksi layout tree ===
if [ -d "common" ] && [ -f "common/Makefile" ]; then
    TREE_DIR="common"
    IS_COMMON=true
    echo ">>> Detected common/ (AOSP GKI) layout"
else
    TREE_DIR="."
    IS_COMMON=false
    echo ">>> Detected single-tree (HyperOS / vendor) layout"
fi

# === 2. Clone FinaSU ===
echo ">>> 1. Cloning FinaSU (${FINA_BRANCH}) from ${FINA_REPO}..."
rm -rf "${MANAGER_DIR}"
if ! git clone -b "${FINA_BRANCH}" --depth=1 "${FINA_REPO}" "${MANAGER_DIR}"; then
    echo "[-] CRITICAL: Failed to clone FinaSU from ${FINA_REPO}"
    exit 1
fi

# === 3. Symlink (hanya untuk common/ layout) ===
if [ "$IS_COMMON" = "true" ]; then
    ln -sfn "../${MANAGER_DIR}" "${TREE_DIR}/${MANAGER_DIR}"
    echo ">>> Symlinked ${TREE_DIR}/${MANAGER_DIR} -> ../${MANAGER_DIR}"
fi

# === 4. Jalankan setup.sh atau fallback manual ===
cd "${TREE_DIR}"
SETUP_OK=false

if [ -f "../${MANAGER_DIR}/kernel/setup.sh" ]; then
    echo ">>> Running FinaSU setup.sh (common-tree)..."
    if bash "../${MANAGER_DIR}/kernel/setup.sh" "${FINA_BRANCH}" 2>&1; then
        SETUP_OK=true
        echo ">>> setup.sh succeeded"
    else
        echo ">>> [!] setup.sh failed, cleaning partial state..."
        rm -rf drivers/kernelsu
        sed -i '/drivers\/kernelsu\/Kconfig/d' drivers/Kconfig 2>/dev/null || true
        sed -i '/kernelsu\//d' drivers/Makefile 2>/dev/null || true
    fi
elif [ -f "${MANAGER_DIR}/kernel/setup.sh" ]; then
    echo ">>> Running FinaSU setup.sh (single-tree)..."
    if bash "${MANAGER_DIR}/kernel/setup.sh" "${FINA_BRANCH}" 2>&1; then
        SETUP_OK=true
        echo ">>> setup.sh succeeded"
    else
        echo ">>> [!] setup.sh failed, cleaning partial state..."
        rm -rf drivers/kernelsu
        sed -i '/drivers\/kernelsu\/Kconfig/d' drivers/Kconfig 2>/dev/null || true
        sed -i '/kernelsu\//d' drivers/Makefile 2>/dev/null || true
    fi
fi

# === 5. Fallback manual integration ===
if [ "$SETUP_OK" = "false" ]; then
    echo ">>> Manual integration: drivers/kernelsu"
    SRC_KERNEL=""
    [ -d "../${MANAGER_DIR}/kernel" ] && SRC_KERNEL="../${MANAGER_DIR}/kernel"
    [ -z "$SRC_KERNEL" ] && [ -d "${MANAGER_DIR}/kernel" ] && SRC_KERNEL="${MANAGER_DIR}/kernel"

    if [ -z "$SRC_KERNEL" ] || [ ! -d "$SRC_KERNEL" ]; then
        echo "[-] Cannot find FinaSU kernel/ directory"
        exit 1
    fi

    mkdir -p drivers
    rm -rf drivers/kernelsu
    cp -a "${SRC_KERNEL}" drivers/kernelsu

    if [ -f "drivers/Kconfig" ] && ! grep -q 'drivers/kernelsu/Kconfig' drivers/Kconfig; then
        echo 'source "drivers/kernelsu/Kconfig"' >> drivers/Kconfig
    fi
    if [ -f "drivers/Makefile" ] && ! grep -q 'kernelsu/' drivers/Makefile; then
        echo 'obj-$(CONFIG_KSU) += kernelsu/' >> drivers/Makefile
    fi
fi

cd ../..

# === 6. Injeksi sandbox vars (AMAN, tanpa cd paksa) ===
echo ">>> Locating FinaSU directory for sandbox injection..."
FINA_REAL_DIR=""
for candidate in "${MANAGER_DIR}" "KernelSU" "../${MANAGER_DIR}" "../KernelSU"; do
    if [ -d "$candidate" ]; then
        FINA_REAL_DIR="$candidate"
        break
    fi
done

if [ -z "$FINA_REAL_DIR" ] && [ -L "drivers/kernelsu" ]; then
    FINA_REAL_DIR=$(readlink -f drivers/kernelsu | xargs dirname 2>/dev/null || true)
fi

if [ -n "$FINA_REAL_DIR" ] && [ -d "$FINA_REAL_DIR" ]; then
    echo ">>> Found FinaSU at: $FINA_REAL_DIR"
    cd "$FINA_REAL_DIR"

    CALCULATED_COUNT=$(git rev-list --count HEAD 2>/dev/null || echo "1")
    CALCULATED_TAG=$(git describe --tags --abbrev=0 2>/dev/null || echo "v1.0.0")
    SHORT_HASH=$(git rev-parse --short=7 HEAD 2>/dev/null || echo "0000000")

    TARGET_BUILD_FILE=""
    [ -f "kernel/Kbuild" ] && TARGET_BUILD_FILE="kernel/Kbuild"
    [ -z "$TARGET_BUILD_FILE" ] && [ -f "kernel/Makefile" ] && TARGET_BUILD_FILE="kernel/Makefile"

    if [ -n "$TARGET_BUILD_FILE" ]; then
        {
            echo "override KSU_GIT_VERSION_VALID := false"
            echo "override KSU_GIT_VERSION := ${CALCULATED_COUNT}"
            echo "override KSU_GIT_TAG := ${CALCULATED_TAG}"
            echo "override KSU_COMMIT_SHA := ${SHORT_HASH}"
            echo "override KSU_GIT_BRANCH := ${FINA_BRANCH}"
            echo "override LOCAL_GIT_EXISTS := 1"
            echo "override KSU_LOCAL_VERSION := ${CALCULATED_COUNT}"
            echo "override KSU_TAG_NAME := ${CALCULATED_TAG}"
            echo "override KSU_BRANCH_NAME := ${FINA_BRANCH}"
            cat "$TARGET_BUILD_FILE"
        } > "${TARGET_BUILD_FILE}.tmp" && mv "${TARGET_BUILD_FILE}.tmp" "$TARGET_BUILD_FILE"
        echo ">>> Sandbox vars injected into ${TARGET_BUILD_FILE}"
    fi

    cd ../..
else
    echo "[!] WARNING: FinaSU directory not found. Skipping sandbox injection."
fi

echo ">>> FinaSU integration complete."

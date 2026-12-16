#!/usr/bin/env bash
# scripts/inject_FinaSU.sh — Integrasi FinaSU untuk kernel 6.6
set -euo pipefail

FINA_REPO="https://github.com/LyraVoid/FinaSU.git"
FINA_BRANCH="${FINA_BRANCH:-master}"   # FinaSU menggunakan branch master
MANAGER_DIR="FinaSU"

cd kernel_workspace

echo ">>> 1. Cloning FinaSU (${FINA_BRANCH}) dari ${FINA_REPO}..."
rm -rf "${MANAGER_DIR}"
git clone -b "${FINA_BRANCH}" --depth=1 "${FINA_REPO}" "${MANAGER_DIR}"

# Tautkan ke dalam tree common (RODIN-Kernel memiliki direktori common/)
if [ -d "common" ]; then
    ln -sfn "../${MANAGER_DIR}" "common/${MANAGER_DIR}"
    cd common
    # Jalankan setup.sh jika ada (FinaSU mengikuti struktur KernelSU)
    if [ -f "${MANAGER_DIR}/kernel/setup.sh" ]; then
        echo ">>> Menjalankan ${MANAGER_DIR}/kernel/setup.sh..."
        bash "${MANAGER_DIR}/kernel/setup.sh" "${FINA_BRANCH}"
    else
        echo "[!] setup.sh tidak ditemukan, melakukan penyalinan manual..."
        cp -r "${MANAGER_DIR}/kernel" "drivers/kernelsu" 2>/dev/null || true
    fi
    cd ..
else
    # Jika tidak ada common/, asumsikan root adalah kernel tree
    ln -sfn "../${MANAGER_DIR}" "${MANAGER_DIR}"
    if [ -f "${MANAGER_DIR}/kernel/setup.sh" ]; then
        bash "${MANAGER_DIR}/kernel/setup.sh" "${FINA_BRANCH}"
    fi
fi

cd "${MANAGER_DIR}"

echo ">>> 2. Menyiapkan identitas Git untuk operasi hotfix..."
git config --global user.email "runner@github.actions"
git config --global user.name "GitHub Actions"

# 3. Verifikasi versi / metadata
CALCULATED_COUNT=$(git rev-list --count HEAD 2>/dev/null || echo "4000")
CALCULATED_TAG=$(git describe --tags --abbrev=0 2>/dev/null || echo "v1.0.0")

echo "  -> Tag   : ${CALCULATED_TAG}"
echo "  -> Count : ${CALCULATED_COUNT}"

# 4. Injeksi variabel sandbox untuk Kleaf (mengikuti pola KernelSU)
SHORT_HASH=$(git rev-parse --short=7 HEAD)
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
        echo "override KSU_COMMIT_SHA := ${SHORT_HASH}"
        cat "$TARGET_BUILD_FILE"
    } > "${TARGET_BUILD_FILE}.tmp" && mv "${TARGET_BUILD_FILE}.tmp" "$TARGET_BUILD_FILE"
    echo ">>> Variabel sandbox diinjeksikan ke ${TARGET_BUILD_FILE}"
fi

# 5. Symlink driver
if [ -d "../common/drivers" ]; then
    rm -rf "../common/drivers/kernelsu"
    ln -sfn "../../${MANAGER_DIR}/kernel" "../common/drivers/kernelsu"
elif [ -d "../drivers" ]; then
    rm -rf "../drivers/kernelsu"
    ln -sfn "../../${MANAGER_DIR}/kernel" "../drivers/kernelsu"
fi

cd ..

echo ">>> FinaSU integration complete (Kernel 6.6)."

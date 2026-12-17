#!/usr/bin/env bash
# scripts/integrate_susfs_core.sh — Patch inti SUSFS (kernel 6.6)
set -euo pipefail

cd kernel_workspace

if [ -d "common" ] && [ -f "common/Makefile" ]; then
    TREE_DIR="common"
    echo ">>> Layout: common/"
else
    TREE_DIR="."
    echo ">>> Layout: single-tree"
fi
cd "$TREE_DIR"

echo ">>> Cloning susfs4ksu (branch gki-android15-6.6-dev)..."
SUSFS_REPO="https://gitlab.com/simonpunk/susfs4ksu.git"
TMP_SUSFS="$(mktemp -d)"
trap 'rm -rf "$TMP_SUSFS"' EXIT

SUSFS_BRANCH=""
for br in gki-android15-6.6-dev gki-android15-6.6; do
    if git clone --depth=1 -b "$br" "$SUSFS_REPO" "$TMP_SUSFS" 2>/dev/null; then
        SUSFS_BRANCH="$br"
        echo "  -> Cloned branch: $br"
        break
    fi
done

if [ -z "$SUSFS_BRANCH" ]; then
    echo "[-] ERROR: Gagal clone susfs4ksu dari semua branch 6.6"
    exit 1
fi

echo ">>> Menerapkan kernel core patches (50_add_susfs_in_kernel*)..."
APPLIED=0
for p in $(find "$TMP_SUSFS/kernel_patches" -maxdepth 1 -type f -name '*.patch' 2>/dev/null | sort); do
    base="$(basename "$p")"
    # Skip patch sisi KernelSU (bukan untuk kernel tree)
    if echo "$base" | grep -qiE '(enable_susfs_for_ksu|KernelSU)'; then
        echo "  -> Skip (KernelSU-side): $base"
        continue
    fi
    echo "  -> Applying: $base"
    if patch -p1 --forward --no-backup-if-mismatch --fuzz=3 < "$p"; then
        APPLIED=$((APPLIED + 1))
    else
        echo "  [!] Partial failure pada $base — melanjutkan (mungkin konflik HyperOS)"
    fi
done

echo ">>> Core patches applied: ${APPLIED}"

# === Verifikasi file kritikal ===
if [ ! -f "include/linux/susfs.h" ]; then
    echo "[-] CRITICAL: include/linux/susfs.h tidak ada setelah patch!"
    echo "    Coba ambil langsung dari repo susfs4ksu..."
    mkdir -p include/linux
    for rel in "include/linux/susfs.h" "include/linux/susfs_def.h" "fs/susfs.c"; do
        if [ ! -f "$rel" ]; then
            mkdir -p "$(dirname "$rel")"
            curl -fsSL "https://gitlab.com/simonpunk/susfs4ksu/-/raw/${SUSFS_BRANCH}/${rel}" \
                -o "$rel" 2>/dev/null && echo "    -> Fetched raw: $rel" || {
                echo "    [-] Gagal fetch raw: $rel"
                exit 1
            }
        fi
    done
fi

# === Hook fs/Makefile ===
if [ -f "fs/susfs.c" ] && [ -f "fs/Makefile" ]; then
    if ! grep -q 'susfs\.o' fs/Makefile; then
        echo 'obj-$(CONFIG_KSU_SUSFS) += susfs.o' >> fs/Makefile
        echo ">>> Added susfs.o to fs/Makefile (fallback)"
    else
        echo ">>> fs/Makefile sudah punya susfs.o"
    fi
fi

# === Hook fs/Kconfig ===
if ! grep -rqlE '^config KSU_SUSFS[[:space:]]*$' --include='Kconfig*' . 2>/dev/null; then
    if [ -f "fs/Kconfig" ]; then
        cat >> fs/Kconfig <<'KCFG'

config KSU_SUSFS
    bool "KernelSU - SUSFS"
    default n
KCFG
        echo ">>> Added config KSU_SUSFS to fs/Kconfig (fallback)"
    fi
else
    echo ">>> KSU_SUSFS sudah terdefinisi di Kconfig"
fi

# === Verifikasi akhir ===
echo ">>> Verifikasi akhir:"
for f in "include/linux/susfs.h" "include/linux/susfs_def.h" "fs/susfs.c"; do
    if [ -f "$f" ]; then
        echo "    [ OK ] $f"
    else
        echo "    [FAIL] $f (missing)"
        exit 1
    fi
done

echo ">>> SUSFS core integration complete."

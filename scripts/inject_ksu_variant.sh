#!/usr/bin/env bash
# scripts/inject_ksu_variant.sh — Hanya mendukung FinaSU (6.6)
set -euo pipefail

cd kernel_workspace
[ -d common ] || [ -d drivers ] || { echo "[-] kernel tree tidak ditemukan" >&2; exit 1; }

VARIANT="${1:-FinaSU}"
if [ "$VARIANT" != "FinaSU" ]; then
    echo "[-] Hanya FinaSU yang didukung dalam konfigurasi ini." >&2
    exit 1
fi

export MANAGER_DIR="FinaSU"

# Delegasi ke skrip FinaSU
INJECTOR_SCRIPT="../scripts/inject_FinaSU.sh"
if [ -f "$INJECTOR_SCRIPT" ]; then
    echo ">>> Mendelegasikan ke ${INJECTOR_SCRIPT}..."
    source "$INJECTOR_SCRIPT"
else
    echo "[-] CRITICAL: ${INJECTOR_SCRIPT} tidak ditemukan!" >&2
    exit 1
fi

echo ">>> ${MANAGER_DIR} architecture locked, sanitized and integrated for kernel 6.6."

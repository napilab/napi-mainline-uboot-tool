#!/bin/bash
# napiwrt-mainline-uboot.sh — prepare OpenWrt sysupgrade image for NAPI-C eMMC boot
#                             with mainline U-Boot 2024.10 wrapped in Rockchip
#                             vendor boot chain (miniloader + trust + uboot)
#
# Why this approach:
#   mainline U-Boot 2024.10 with binman/SPL/BL31 chain on RK3308 cannot
#   re-initialize eMMC in proper U-Boot phase (works in SPL only).
#   Radxa solves this by using Rockchip miniloader for hardware init,
#   then handing off to mainline U-Boot proper. We do the same.
#
# Boot chain (Radxa-style):
#   idbloader.bin = DDR blob + Rockchip miniloader (no SPL!)
#   uboot.img     = mainline u-boot-dtb.bin wrapped by loaderimage
#   trust.bin     = BL31 wrapped by trust_merger
#
# Project layout:
#   napi-mainline-uboot-tool/
#   |-- napiwrt-mainline-uboot.sh
#   |-- blobs/
#   |   |-- u-boot-dtb.bin                              (built with binman OFF)
#   |   |-- rk3308_ddr_589MHz_uart0_m0_v2.07.bin
#   |   |-- rk3308_miniloader_v1.39.bin
#   |   `-- rk3308_bl31_v2.26.elf
#   `-- tools/
#       |-- loaderimage
#       `-- trust_merger
#
# Usage:
#   ./napiwrt-mainline-uboot.sh [--xz] <image.img.gz>
#   ./napiwrt-mainline-uboot.sh [--xz] --dir=<output_dir> <image.img.gz>

if [ -z "$BASH_VERSION" ]; then
    echo "Error: run with bash, not sh"
    exit 1
fi

export PATH="/usr/sbin:/sbin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BLOBS="${SCRIPT_DIR}/blobs"
TOOLS="${SCRIPT_DIR}/tools"

UBOOT_DTB="${BLOBS}/u-boot-dtb.bin"
DDR_BLOB="rk3308_ddr_589MHz_uart0_m0_v2.07.bin"
MINILOADER_BLOB="rk3308_miniloader_v1.39.bin"
BL31_BLOB="rk3308_bl31_v2.26.elf"

DO_XZ=0
IMG=""
IMG_DIR=""

for arg in "$@"; do
    case $arg in
        --xz) DO_XZ=1 ;;
        --dir=*) IMG_DIR="${arg#--dir=}" ;;
        --help|-h)
            echo "Usage: $0 [--xz] [--dir=<path>] <image.img.gz or .img>"
            echo ""
            echo "Creates eMMC version of OpenWrt sysupgrade image with mainline"
            echo "U-Boot 2024.10 in Rockchip vendor boot chain (miniloader+trust+uboot)."
            echo ""
            echo "Options:"
            echo "  --xz         Recompress result with xz (slower, smaller)"
            echo "  --dir=<path> Output directory (default: next to source image)"
            exit 0
            ;;
        *) IMG="$arg" ;;
    esac
done

# --- Checks ---

if [ -z "$IMG" ]; then
    echo "Error: image not specified"
    echo "Usage: $0 [--xz] <image.img.gz or .img>"
    exit 1
fi

if [ ! -f "$IMG" ]; then
    echo "Error: $IMG not found"
    exit 1
fi

if [ ! -f "$UBOOT_DTB" ]; then
    echo "Error: $UBOOT_DTB not found"
    echo ""
    echo "Build mainline U-Boot first (with binman OFF):"
    echo "  cd ~/d400/uboot-mainline-2024"
    echo "  echo '# CONFIG_BINMAN is not set' >> configs/napi-rk3308_defconfig"
    echo "  make napi-rk3308_defconfig && make -j\$(nproc)"
    echo "  cp u-boot-dtb.bin ${UBOOT_DTB}"
    exit 1
fi

MISSING=""
for tool in mkimage sgdisk; do
    command -v $tool &>/dev/null || MISSING="$MISSING $tool"
done
if [ -n "$MISSING" ]; then
    echo "Error: missing tools:$MISSING"
    echo "Install: apt install u-boot-tools gdisk"
    exit 1
fi

for blob in "$DDR_BLOB" "$MINILOADER_BLOB" "$BL31_BLOB"; do
    if [ ! -f "${BLOBS}/${blob}" ]; then
        echo "Error: ${BLOBS}/${blob} not found"
        exit 1
    fi
done

for tool in loaderimage trust_merger; do
    if [ ! -x "${TOOLS}/${tool}" ]; then
        echo "Error: ${TOOLS}/${tool} not found or not executable"
        exit 1
    fi
done

# --- Decompress gzip/xz ---

ORIG_IMG="$IMG"
DECOMP_IMG="$IMG"

if [[ "$IMG" == *.gz ]]; then
    echo "Decompressing $IMG..."
    DECOMP_IMG="${IMG%.gz}"
    gunzip -k -c "$IMG" > "$DECOMP_IMG"
elif [[ "$IMG" == *.xz ]]; then
    echo "Decompressing $IMG..."
    xz -dk "$IMG"
    DECOMP_IMG="${IMG%.xz}"
fi

# --- Output filename ---

TIMESTAMP="$(date +%d%h-%H%M)"
BASENAME="$(basename "$DECOMP_IMG")"
DIRNAME="${IMG_DIR:-$(dirname "$DECOMP_IMG")}"

EMMC_NAME="${BASENAME%.img}_${TIMESTAMP}_emmc-mainline.img"
EMMC_IMG="${DIRNAME}/${EMMC_NAME}"

echo "Copying: $(basename "$DECOMP_IMG") -> $(basename "$EMMC_IMG")"
mkdir -p "$DIRNAME"
cp "$DECOMP_IMG" "$EMMC_IMG"

if [ "$ORIG_IMG" != "$DECOMP_IMG" ]; then
    rm -f "$DECOMP_IMG"
fi

# --- Build U-Boot components ---

TMPDIR=$(mktemp -d)
trap "rm -rf $TMPDIR" EXIT

echo "Building idbloader.bin (DDR blob + Rockchip miniloader)..."
mkimage -n rk3308 -T rksd -d "${BLOBS}/${DDR_BLOB}" "${TMPDIR}/idbloader.bin" >/dev/null
cat "${BLOBS}/${MINILOADER_BLOB}" >> "${TMPDIR}/idbloader.bin"

echo "Building uboot.img (mainline u-boot-dtb.bin via loaderimage)..."
"${TOOLS}/loaderimage" --pack --uboot "${UBOOT_DTB}" "${TMPDIR}/uboot.img" 0x600000 >/dev/null 2>&1

echo "Building trust.bin (BL31 via trust_merger)..."
cat > "${TMPDIR}/trust.ini" << 'TRUSTEOF'
[VERSION]
MAJOR=1
MINOR=0
[BL30_OPTION]
SEC=0
[BL31_OPTION]
SEC=1
PATH=bl31.elf
ADDR=0x10000
[BL32_OPTION]
SEC=0
[BL33_OPTION]
SEC=0
[OUTPUT]
PATH=trust.bin
TRUSTEOF
(cd "${TMPDIR}" && "${TOOLS}/trust_merger" --replace bl31.elf "${BLOBS}/${BL31_BLOB}" trust.ini >/dev/null 2>&1)

for f in idbloader.bin uboot.img trust.bin; do
    if [ ! -f "${TMPDIR}/${f}" ]; then
        echo "Error: failed to build ${f}"
        exit 1
    fi
done

# --- Convert MBR -> GPT ---
# Vendor miniloader expects GPT.
# OpenWrt sysupgrade ships with MBR — convert with sgdisk -g.

dd if=/dev/zero bs=1M count=1 >> "$EMMC_IMG" 2>/dev/null
echo "Converting MBR -> GPT..."
sgdisk -g "$EMMC_IMG" >/dev/null 2>&1
if ! fdisk -l "$EMMC_IMG" 2>/dev/null | grep -qi "gpt"; then
    echo "Warning: GPT conversion failed"
fi

# --- Write boot chain ---

echo "Writing idbloader (sector 64)..."
dd if="${TMPDIR}/idbloader.bin" of="${EMMC_IMG}" seek=64 bs=512 conv=notrunc status=none

echo "Writing uboot.img (sector 16384)..."
dd if="${TMPDIR}/uboot.img" of="${EMMC_IMG}" seek=16384 bs=512 conv=notrunc status=none

echo "Writing trust.bin (sector 24576)..."
dd if="${TMPDIR}/trust.bin" of="${EMMC_IMG}" seek=24576 bs=512 conv=notrunc status=none
sync

# --- Compress ---

if [ "$DO_XZ" = "1" ]; then
    echo "Compressing ${EMMC_IMG} with xz..."
    xz -T0 -v "$EMMC_IMG"
    echo ""
    echo "Done: ${EMMC_IMG}.xz"
else
    echo "Compressing ${EMMC_IMG} with gzip..."
    gzip -f "$EMMC_IMG"
    echo ""
    echo "Done: ${EMMC_IMG}.gz"
fi

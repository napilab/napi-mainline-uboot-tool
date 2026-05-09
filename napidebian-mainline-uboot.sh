#!/bin/bash
# napidebian-mainline-uboot.sh — replace mainline U-Boot in Armbian/Debian image
#                                with a new mainline U-Boot (Rockchip vendor boot chain)
#                                Result is always compressed with xz.
#
# Boot chain (Radxa-style):
#   idbloader.bin = DDR blob + Rockchip miniloader (no SPL!)
#   uboot.img     = mainline u-boot-dtb.bin wrapped by loaderimage
#   trust.bin     = BL31 wrapped by trust_merger
#
# Project layout:
#   napi-mainline-uboot-tool/
#   |-- napidebian-mainline-uboot.sh  (this script)
#   |-- blobs/
#   |   |-- u-boot-dtb.bin
#   |   |-- rk3308_ddr_589MHz_uart0_m0_v2.07.bin
#   |   |-- rk3308_miniloader_v1.39.bin
#   |   `-- rk3308_bl31_v2.26.elf
#   `-- tools/
#       |-- loaderimage
#       `-- trust_merger
#
# System dependencies: mkimage, sgdisk, debugfs
#   apt install u-boot-tools gdisk e2fsprogs
#
# Usage:
#   ./napidebian-mainline-uboot.sh <image.img or .img.xz>
#   ./napidebian-mainline-uboot.sh --dir=<output_dir> <image.img.xz>

if [ -z "$BASH_VERSION" ]; then
    echo "Error: run with bash, not sh"
    echo "Use: ./napidebian-mainline-uboot.sh ... or bash napidebian-mainline-uboot.sh ..."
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

IMG=""
IMG_DIR=""

for arg in "$@"; do
    case $arg in
        --dir=*) IMG_DIR="${arg#--dir=}" ;;
        --help|-h)
            echo "Usage: $0 [--dir=<path>] <image.img or .img.xz>"
            echo ""
            echo "Replaces mainline U-Boot in Armbian/Debian image with a new one."
            echo "Original image is preserved. Result is compressed with xz."
            echo ""
            echo "Options:"
            echo "  --dir=<path> Output directory (default: next to source image)"
            exit 0
            ;;
        *) IMG="$arg" ;;
    esac
done

# --- Checks ---

if [ -z "$IMG" ]; then
    echo "Error: image not specified"
    echo "Usage: $0 [--xz] <image.img or .img.xz>"
    exit 1
fi

if [ ! -f "$IMG" ]; then
    echo "Error: $IMG not found"
    exit 1
fi

if [ ! -d "$BLOBS" ] || [ ! -d "$TOOLS" ]; then
    echo "Error: project structure missing"
    echo "Expected:"
    echo "  ${BLOBS}/"
    echo "  ${TOOLS}/"
    exit 1
fi

if [ ! -f "$UBOOT_DTB" ]; then
    echo "Error: $UBOOT_DTB not found"
    echo ""
    echo "Build mainline U-Boot first (with binman OFF):"
    echo "  echo '# CONFIG_BINMAN is not set' >> configs/napi-rk3308_defconfig"
    echo "  make napi-rk3308_defconfig && make -j\$(nproc)"
    echo "  cp u-boot-dtb.bin ${UBOOT_DTB}"
    exit 1
fi

MISSING=""
for tool in mkimage sgdisk debugfs; do
    command -v $tool &>/dev/null || MISSING="$MISSING $tool"
done
if [ -n "$MISSING" ]; then
    echo "Error: missing tools:$MISSING"
    echo "Install: apt install u-boot-tools gdisk e2fsprogs"
    exit 1
fi

for blob in "$DDR_BLOB" "$MINILOADER_BLOB" "$BL31_BLOB"; do
    if [ ! -f "${BLOBS}/${blob}" ]; then
        echo "Error: ${BLOBS}/${blob} not found"
        echo "See README.md - copy blob from rkbin/bin/rk33/"
        exit 1
    fi
done

for tool in loaderimage trust_merger; do
    if [ ! -x "${TOOLS}/${tool}" ]; then
        echo "Error: ${TOOLS}/${tool} not found or not executable"
        echo "Copy from rkbin/tools/ and run chmod +x"
        exit 1
    fi
done

# --- Decompress xz ---

ORIG_IMG="$IMG"
if [[ "$IMG" == *.xz ]]; then
    echo "Decompressing $IMG..."
    xz -dk "$IMG"
    IMG="${IMG%.xz}"
fi

# --- Output filename ---

TIMESTAMP="$(date +%d%h-%H%M)"
BASENAME="$(basename "$IMG")"
DIRNAME="${IMG_DIR:-$(dirname "$IMG")}"

EMMC_NAME="$(echo "$BASENAME" | sed "s/\([0-9][0-9][A-Z][a-z][a-z]-[0-9][0-9][0-9][0-9]\)/\1_${TIMESTAMP}_mainline/")"
if [ "$EMMC_NAME" = "$BASENAME" ]; then
    EMMC_NAME="${BASENAME%.img}_${TIMESTAMP}_mainline.img"
fi
EMMC_IMG="${DIRNAME}/${EMMC_NAME}"

echo "Copying: $(basename "$IMG") -> $(basename "$EMMC_IMG")"
mkdir -p "$DIRNAME"
cp "$IMG" "$EMMC_IMG"

if [[ "$ORIG_IMG" == *.xz ]]; then
    rm -f "$IMG"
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

# --- Convert MBR -> GPT (if needed) ---

dd if=/dev/zero bs=1M count=1 >> "$EMMC_IMG" 2>/dev/null
if ! fdisk -l "$EMMC_IMG" 2>/dev/null | grep -qi "gpt"; then
    echo "Converting MBR -> GPT..."
    sgdisk -g "$EMMC_IMG" >/dev/null 2>&1
    if ! fdisk -l "$EMMC_IMG" 2>/dev/null | grep -qi "gpt"; then
        echo "Warning: GPT conversion failed"
    fi
else
    echo "Partition table is already GPT, skipping conversion."
fi

# --- Write new mainline U-Boot ---

echo "Writing idbloader (sector 64)..."
dd if="${TMPDIR}/idbloader.bin" of="${EMMC_IMG}" seek=64 bs=512 conv=notrunc status=none

echo "Writing uboot.img (sector 16384)..."
dd if="${TMPDIR}/uboot.img" of="${EMMC_IMG}" seek=16384 bs=512 conv=notrunc status=none

echo "Writing trust.bin (sector 24576)..."
dd if="${TMPDIR}/trust.bin" of="${EMMC_IMG}" seek=24576 bs=512 conv=notrunc status=none
sync

# --- Determine partition offset ---

PART_INFO=$(fdisk -l "$EMMC_IMG" 2>/dev/null | tail -1 | awk '{for(i=1;i<=NF;i++){if($i+0==$i && $i>=32768){print $i}}}' | head -3)
PART_START=$(echo "$PART_INFO" | sed -n '1p')
PART_END=$(echo "$PART_INFO" | sed -n '2p')

if [ -z "$PART_START" ] || [ -z "$PART_END" ]; then
    echo "Error: failed to determine partition offset"
    exit 1
fi

PART_SECTORS=$((PART_END - PART_START + 1))

# --- Extract ext4 partition ---

echo "Extracting ext4 partition..."
dd if="${EMMC_IMG}" of="${TMPDIR}/rootfs.ext4" bs=512 skip=${PART_START} count=${PART_SECTORS} status=none

# --- Detect and update env file ---

ENV_NAME=""
rm -f "${TMPDIR}/env.txt"

debugfs -R "dump boot/armbianEnv.txt ${TMPDIR}/env.txt" "${TMPDIR}/rootfs.ext4" 2>/dev/null
if [ -s "${TMPDIR}/env.txt" ]; then
    ENV_NAME="boot/armbianEnv.txt"
else
    rm -f "${TMPDIR}/env.txt"
    debugfs -R "dump boot/uEnv.txt ${TMPDIR}/env.txt" "${TMPDIR}/rootfs.ext4" 2>/dev/null
    if [ -s "${TMPDIR}/env.txt" ]; then
        ENV_NAME="boot/uEnv.txt"
    fi
fi

if [ -n "$ENV_NAME" ] && [ -s "${TMPDIR}/env.txt" ]; then
    sed -i '/^kernel_addr_r=/d; /^ramdisk_addr_r=/d; /^fdt_addr_r=/d' "${TMPDIR}/env.txt"
    cat >> "${TMPDIR}/env.txt" << 'ENVEOF'
kernel_addr_r=0x02080000
ramdisk_addr_r=0x06000000
fdt_addr_r=0x01f00000
ENVEOF
    debugfs -w -R "rm ${ENV_NAME}" "${TMPDIR}/rootfs.ext4" 2>/dev/null
    debugfs -w -R "write ${TMPDIR}/env.txt ${ENV_NAME}" "${TMPDIR}/rootfs.ext4" 2>/dev/null
    echo "Memory addresses updated in $(basename "$ENV_NAME")"
else
    echo "Warning: armbianEnv.txt or uEnv.txt not found"
fi

# --- Decompress gzip kernel (for Debian) ---

KERNEL_FILE=""
if [ -s "${TMPDIR}/env.txt" ]; then
    KERNEL_FILE=$(grep -E "^kernelimg=" "${TMPDIR}/env.txt" 2>/dev/null | cut -d= -f2)
fi

if [ -n "$KERNEL_FILE" ]; then
    debugfs -R "dump ${KERNEL_FILE} ${TMPDIR}/kernel.bin" "${TMPDIR}/rootfs.ext4" 2>/dev/null

    if [ -s "${TMPDIR}/kernel.bin" ]; then
        MAGIC=$(od -A n -t x1 -N 2 "${TMPDIR}/kernel.bin" | tr -d ' \n')

        if [ "$MAGIC" = "1f8b" ]; then
            echo "Kernel is gzip-compressed, decompressing..."
            KERNEL_BASE=$(basename "$KERNEL_FILE")
            IMAGE_NAME="Image-${KERNEL_BASE#vmlinuz-}"
            IMAGE_PATH="boot/${IMAGE_NAME}"

            zcat "${TMPDIR}/kernel.bin" > "${TMPDIR}/Image.bin"
            debugfs -w -R "write ${TMPDIR}/Image.bin ${IMAGE_PATH}" "${TMPDIR}/rootfs.ext4" 2>/dev/null

            sed -i "s|^kernelimg=.*|kernelimg=${IMAGE_PATH}|" "${TMPDIR}/env.txt"
            debugfs -w -R "rm ${ENV_NAME}" "${TMPDIR}/rootfs.ext4" 2>/dev/null
            debugfs -w -R "write ${TMPDIR}/env.txt ${ENV_NAME}" "${TMPDIR}/rootfs.ext4" 2>/dev/null
            echo "Kernel decompressed: ${IMAGE_PATH}"
        fi
    fi
fi

# --- Write partition back to image ---

echo "Writing partition back to image..."
dd if="${TMPDIR}/rootfs.ext4" of="${EMMC_IMG}" bs=4M oflag=seek_bytes seek=$((PART_START * 512)) conv=notrunc status=progress
sync

# --- Compress with xz ---

echo "Compressing ${EMMC_IMG}..."
xz -T0 -v "$EMMC_IMG"
echo ""
echo "Done: ${EMMC_IMG}.xz"

# napi-mainline-uboot-tool

Tools for replacing U-Boot in OpenWrt and Armbian/Debian images with mainline
U-Boot using Rockchip vendor boot chain — for eMMC boot on NAPI-C (RK3308).

## Why

Mainline U-Boot 2024.10 with the binman/SPL/BL31 chain on RK3308 cannot
re-initialize eMMC in the proper U-Boot phase (works in SPL only).
Radxa solves this by using the Rockchip miniloader for hardware initialization
and then handing off to mainline U-Boot proper. This tool does the same.

Vendor U-Boot 2017.09 has the opposite problem — it is outdated and lacks modern
features. Mainline U-Boot 2023.10 with this boot chain works correctly:
eMMC at 52MHz, USB host, Ethernet.

## Boot chain (Radxa-style)

```
idbloader.bin  =  DDR blob + Rockchip miniloader  (no SPL!)
uboot.img      =  mainline u-boot-dtb.bin wrapped by loaderimage
trust.bin      =  BL31 (ATF) wrapped by trust_merger
```

## Scripts

| Script | Input image | Notes |
|---|---|---|
| `napiwrt-mainline-uboot.sh` | OpenWrt sysupgrade `.img.gz` | supports `--xz` |
| `napidebian-mainline-uboot.sh` | Armbian/Debian `.img` or `.img.xz` | output is always `.xz` |

## Layout

```
napi-mainline-uboot-tool/
├── napiwrt-mainline-uboot.sh
├── napidebian-mainline-uboot.sh
├── blobs/
│   ├── u-boot-dtb.bin                          (mainline U-Boot, built without binman)
│   ├── rk3308_ddr_589MHz_uart0_m0_v2.07.bin    (DDR init blob)
│   ├── rk3308_miniloader_v1.39.bin             (Rockchip miniloader)
│   └── rk3308_bl31_v2.26.elf                   (ARM Trusted Firmware BL31)
└── tools/
    ├── loaderimage                             (uboot.img packer)
    └── trust_merger                            (trust.bin packer)
```

## System dependencies

```bash
sudo apt install u-boot-tools gdisk e2fsprogs xz-utils
```

## Get rkbin (loaderimage, trust_merger, blobs)

```bash
git clone https://github.com/rockchip-linux/rkbin /tmp/rkbin
cp /tmp/rkbin/tools/loaderimage tools/
cp /tmp/rkbin/tools/trust_merger tools/
chmod +x tools/loaderimage tools/trust_merger
cp /tmp/rkbin/bin/rk33/rk3308_ddr_589MHz_uart0_m0_v2.07.bin blobs/
cp /tmp/rkbin/bin/rk33/rk3308_miniloader_v1.39.bin blobs/
cp /tmp/rkbin/bin/rk33/rk3308_bl31_v2.26.elf blobs/
```

## Build mainline U-Boot

Uses a NAPI-C port fork: [napilab/u-boot-2023.10](https://github.com/napilab/u-boot-2023.10)
(tags `napi-c-mainline-v1`, `napi-c-mainline-v2`).

**Important:** build without binman — `CONFIG_BINMAN` must be disabled, otherwise
eMMC does not work in the proper U-Boot phase on RK3308.

```bash
sudo apt install gcc-aarch64-linux-gnu
git clone https://github.com/napilab/u-boot-2023.10 /tmp/u-boot-2023.10
cd /tmp/u-boot-2023.10
git checkout napi-c-mainline-v2
export CROSS_COMPILE=aarch64-linux-gnu-
make napi-rk3308_defconfig
make -j$(nproc)
cp u-boot-dtb.bin /path/to/napi-mainline-uboot-tool/blobs/u-boot-dtb.bin
```

## Usage

### OpenWrt

```bash
# Image in current directory
./napiwrt-mainline-uboot.sh ~/images/openwrt-rockchip-armv8-napilab_napic-ext4-sysupgrade.img.gz

# Compress result with xz
./napiwrt-mainline-uboot.sh --xz ~/images/openwrt-rockchip-armv8-napilab_napic-ext4-sysupgrade.img.gz

# Specify output directory
./napiwrt-mainline-uboot.sh --xz --dir=/tmp/out ~/images/openwrt-rockchip-armv8-napilab_napic-ext4-sysupgrade.img.gz
```

### Armbian / Debian

```bash
# Uncompressed image
./napidebian-mainline-uboot.sh ~/images/Armbian_Napic_noble_current_6.12.84_minimal.img

# Compressed image
./napidebian-mainline-uboot.sh ~/images/Armbian_Napic_noble_current_6.12.84_minimal.img.xz

# Specify output directory
./napidebian-mainline-uboot.sh --dir=/tmp/out ~/images/Armbian_Napic_noble_current_6.12.84_minimal.img.xz
```

Output: image with `_mainline` suffix and current timestamp, ready to flash to eMMC.

## Flashing to eMMC

From SD-booted NAPI-C:

```bash
xzcat image_mainline.img.xz | dd of=/dev/mmcblk0 bs=4M status=progress
sync
reboot
```

Remove SD card before reboot.

## eMMC layout after processing

```
Sector 64       : idbloader.bin (DDR init + miniloader)
Sector 16384    : uboot.img (mainline U-Boot 2023.10)
Sector 24576    : trust.bin (BL31)
Sector 32768+   : rootfs partition
```

## Supported images

- OpenWrt sysupgrade for NAPI-C (`.img.gz`)
- Armbian for NAPI-C (`armbianEnv.txt`, raw `Image` kernel)
- Debian for NAPI-C (`uEnv.txt`, `vmlinuz` kernel)

## Known limitations

- Mainline U-Boot 2024.10 on RK3308 has an eMMC regression in the proper U-Boot phase (CMD8/CMD2 timeout) — 2023.10 is used instead
- Kernel 6.18+ requires overlay `max-frequency = <22000000>` for eMMC (regression in `dw_mmc`)
- Kernel 6.12 works with eMMC at full 52MHz speed without limitations

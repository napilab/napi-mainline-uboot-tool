# napi-mainline-uboot-tool

Утилиты для замены U-Boot в образах OpenWrt и Armbian/Debian на mainline U-Boot
с Rockchip vendor boot chain — для загрузки с eMMC на NAPI-C (RK3308).

## Зачем

Mainline U-Boot 2024.10 с цепочкой binman/SPL/BL31 на RK3308 не может
переинициализировать eMMC в фазе proper U-Boot (работает только в SPL).
Radxa решает это через Rockchip miniloader для инициализации железа с последующей
передачей управления mainline U-Boot proper. Этот инструмент делает то же самое.

Vendor U-Boot 2017.09 имеет другую проблему — он устарел и не поддерживает
современные функции. Mainline U-Boot 2023.10 с этой boot chain работает корректно:
eMMC на 52MHz, USB host, Ethernet.

## Boot chain (Radxa-style)

```
idbloader.bin  =  DDR blob + Rockchip miniloader  (без SPL!)
uboot.img      =  mainline u-boot-dtb.bin, завёрнутый loaderimage
trust.bin      =  BL31 (ATF), завёрнутый trust_merger
```

## Скрипты

| Скрипт | Входной образ | Примечание |
|---|---|---|
| `napiwrt-mainline-uboot.sh` | OpenWrt sysupgrade `.img.gz` | поддерживает `--xz` |
| `napidebian-mainline-uboot.sh` | Armbian/Debian `.img` или `.img.xz` | результат всегда `.xz` |

## Структура

```
napi-mainline-uboot-tool/
├── napiwrt-mainline-uboot.sh
├── napidebian-mainline-uboot.sh
├── blobs/
│   ├── u-boot-dtb.bin                          (mainline U-Boot, собранный без binman)
│   ├── rk3308_ddr_589MHz_uart0_m0_v2.07.bin    (DDR init blob)
│   ├── rk3308_miniloader_v1.39.bin             (Rockchip miniloader)
│   └── rk3308_bl31_v2.26.elf                   (ARM Trusted Firmware BL31)
└── tools/
    ├── loaderimage                             (упаковщик uboot.img)
    └── trust_merger                            (упаковщик trust.bin)
```

## Установка зависимостей

```bash
sudo apt install u-boot-tools gdisk e2fsprogs xz-utils
```

## Получение rkbin (loaderimage, trust_merger, blobs)

```bash
git clone https://github.com/rockchip-linux/rkbin /tmp/rkbin
cp /tmp/rkbin/tools/loaderimage tools/
cp /tmp/rkbin/tools/trust_merger tools/
chmod +x tools/loaderimage tools/trust_merger
cp /tmp/rkbin/bin/rk33/rk3308_ddr_589MHz_uart0_m0_v2.07.bin blobs/
cp /tmp/rkbin/bin/rk33/rk3308_miniloader_v1.39.bin blobs/
cp /tmp/rkbin/bin/rk33/rk3308_bl31_v2.26.elf blobs/
```

## Сборка mainline U-Boot

Используется форк с портом для NAPI-C: [napilab/u-boot-2023.10](https://github.com/napilab/u-boot-2023.10)
(теги `napi-c-mainline-v1`, `napi-c-mainline-v2`).

**Важно:** собирать без binman — `CONFIG_BINMAN` должен быть отключён, иначе
eMMC не работает в фазе proper U-Boot на RK3308.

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

## Использование

### OpenWrt

```bash
# Образ в текущей директории
./napiwrt-mainline-uboot.sh ~/images/openwrt-rockchip-armv8-napilab_napic-ext4-sysupgrade.img.gz

# Сжать результат xz
./napiwrt-mainline-uboot.sh --xz ~/images/openwrt-rockchip-armv8-napilab_napic-ext4-sysupgrade.img.gz

# Указать выходную директорию
./napiwrt-mainline-uboot.sh --xz --dir=/tmp/out ~/images/openwrt-rockchip-armv8-napilab_napic-ext4-sysupgrade.img.gz
```

### Armbian / Debian

```bash
# Обычный образ
./napidebian-mainline-uboot.sh ~/images/Armbian_Napic_noble_current_6.12.84_minimal.img

# Сжатый образ
./napidebian-mainline-uboot.sh ~/images/Armbian_Napic_noble_current_6.12.84_minimal.img.xz

# Указать выходную директорию
./napidebian-mainline-uboot.sh --dir=/tmp/out ~/images/Armbian_Napic_noble_current_6.12.84_minimal.img.xz
```

Результат: образ с суффиксом `_mainline` и текущим timestamp, готовый к прошивке.

## Прошивка в eMMC

С запущенного с SD-карты NAPI-C:

```bash
xzcat image_mainline.img.xz | dd of=/dev/mmcblk0 bs=4M status=progress
sync
reboot
```

Вытащить SD-карту перед перезагрузкой.

## Разметка eMMC после обработки

```
Sector 64       : idbloader.bin (DDR init + miniloader)
Sector 16384    : uboot.img (mainline U-Boot 2023.10)
Sector 24576    : trust.bin (BL31)
Sector 32768+   : раздел rootfs
```

## Поддерживаемые образы

- OpenWrt sysupgrade для NAPI-C (`.img.gz`)
- Armbian для NAPI-C (`armbianEnv.txt`, ядро `Image`)
- Debian для NAPI-C (`uEnv.txt`, ядро `vmlinuz`)

## Известные ограничения

- Mainline U-Boot 2024.10 на RK3308 имеет регрессию eMMC в фазе proper U-Boot (CMD8/CMD2 timeout) — используется 2023.10
- Kernel 6.18+ требует overlay `max-frequency = <22000000>` для eMMC (регрессия в `dw_mmc`)
- Kernel 6.12 работает с eMMC на полной скорости 52MHz без ограничений

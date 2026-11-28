# KAON AR1344E REV06 – önálló OpenWrt ARMv7 indítási próba

A PC-n előállított initramfs a hivatalos OpenWrt 24.10.2 ARMv7 rootfs-t indítja QEMU virt gépen. A tesztben az OpenWrt saját initje indul, a PID 1 a procd, és a rendszer eléri az ubus system.board metódust. A --nand kapcsoló hozzáadja a KAON 1.2.64 első slotjából azonosított 18 darab 4.1.52-es kernelmodult, az 5 GHz-es rádió firmware-ét, a wl programot és annak négy futtatókönyvtárát. A virtuális gép a gyári wl dinamikus linkelését tudja ellenőrizni. A 6.6.93-as emulált kernel mellett a gyári modulok a csomagban maradnak.

## Újraépítés Linux PC-n

Szükséges a Python 3.9 vagy újabb, a curl és a qemu-system-arm. A saját nand_dump.bin fájlt tedd az aktuális könyvtárba. A parancsokat a szkriptek könyvtárában futtasd.

```sh
url=https://downloads.openwrt.org/releases/24.10.2/targets/armsr/armv7/openwrt-24.10.2-armsr-armv7
curl -fL "$url-rootfs.tar.gz" -o rootfs.tar.gz
curl -fL "$url-generic-kernel.bin" -o arm.kernel
echo '4c00a592a15cbf9094cb00e151858f6e6d13364eb8312405b38f839f5a585527  arm.kernel' | sha256sum -c -
python3 build-arm-ramtest.py rootfs.tar.gz kaon.cpio --nand nand_dump.bin
qemu-system-arm -machine virt -cpu cortex-a7 -m 256 -smp 3 -nographic -monitor none -nic none -no-reboot -kernel arm.kernel -initrd kaon.cpio -append 'console=ttyAMA0 rdinit=/init'
```

A QEMU-konzolon az Enter után futtasd: `/etc/init.d/ramtest start`. A teszt sikerét a `RAMTEST PASS: procd + ubus system.board` sor igazolja. A fenti dumpból épített kaon.cpio SHA-256 értéke `8269b14722a1e9164a1f4ee6dac5e35034723c082b76da6d2cb4224283953ca8`. A QEMU-kernel és a CPIO kizárólag emulátoros teszthez készült.

## Fizikai eszköz

A verify-stock.sh a futó gyári firmware fájljainak SHA-256 értékét hasonlítja össze a referenciával. Az ismert dump első slotjának öt, a kiválasztott fájlokat érintő UBIFS adatcsomópontjában egy-egy bit eltért a tárolt CRC-től. A builder memóriában korrigálja ezeket, ellenőrzi a csomópontok CRC-jét, figyelembe veszi a ritka fájlok üres lapjait, és a kész fájlok teljes hash-ét is ellenőrzi. A futó készülékről kapott 24/24 eredmény független ellenőrzést ad.

A KAON-specifikus következő feladat a gyári 4.1.52-es kernel alatti önálló indítás, a rádiók kalibrációjának és hitelesítési szolgáltatásainak betöltése, a LAN menedzsment elérése és a két fizikai port LACP-tesztje. A partícióválasztás és az UART nélküli visszatérés fizikai ellenőrzést igényel.

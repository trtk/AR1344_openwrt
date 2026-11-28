#!/bin/sh
# Compare live firmware files against the exact QEMU test bundle.
set -u
version=$(cat /etc/image_version) || exit 1
echo "Gyári build: $version"
[ "$version" = 5027p1AR13441481951 ] || { echo 'Eltérő build.'; exit 1; }
ok=0
total=0
while read -r expected file; do
    total=$((total+1))
    if actual=$(sha256sum "$file") && [ "${actual%% *}" = "$expected" ]; then
        ok=$((ok+1))
    else
        echo "ELTÉR vagy nem olvasható: $file"
        [ -z "${actual:-}" ] || echo "KAON: ${actual%% *}  referencia: $expected"
    fi
done <<'HASHES'
c3def66187c2433fb3773f8eb0c3f8b24875c10bcbfe66c970a3225c5bf3c88d /etc/wlan/dhd/43684b0/rtecdc.bin
a21ea53ce2cffbd5b527ef4eb49d8988e51cb9a5427ad0fd94f1c2f0364fc7df /lib/modules/4.1.52/extra/archer.ko
adf06947436a735059856c1f3c5f3435699106994a1096403743b4b282dbe35d /lib/modules/4.1.52/extra/bcm_enet.ko
67b56ebcca98e2681635596f2ff2f2e1fd1f2b62592539981a28b384a03d4645 /lib/modules/4.1.52/extra/bcm_ingqos.ko
25db6c08a2aedd7a0e19ae2a6eb04490fc18a3e250a2d32b6c55e8cf64d600b7 /lib/modules/4.1.52/extra/bcm_pcie_hcd.ko
844a2a0e875de3f3915aa70706d28b87ef082a19e0d82628b52907c22c3b767c /lib/modules/4.1.52/extra/bcmlibs.ko
841c68e8513ee8f0bed513b8f858969e0ac2730296e7f20ab5aefd303b03593f /lib/modules/4.1.52/extra/bcmmcast.ko
8454d40c320a495c764c77cd4799f34c41cc643eba5baa4944a805fc92432644 /lib/modules/4.1.52/extra/bcmvlan.ko
a3f28adec71239c921a7a6ea61234a9da6901dfad3acdd24343bf7971a3bd8fd /lib/modules/4.1.52/extra/chipinfo.ko
1151b1de4a82ada22e9953934a1dccb8ed4327d93946ca7d4bbd52b513bd697f /lib/modules/4.1.52/extra/cmdlist.ko
3782d98831f7bd9fd844d27396d0c2627b07bf0bcb57491de4d6978799806a86 /lib/modules/4.1.52/extra/dhd.ko
dbbcc8ed94c2cadcceb2180a731bf6d4d4f45c062e3900019f5db5d7cdd89c18 /lib/modules/4.1.52/extra/emf.ko
5d66d2981ad4cc705e3e49cabd23b6554083afe67539c6662963e3f75ce3ffc8 /lib/modules/4.1.52/extra/hnd.ko
51f1b523794825cbd847820101f083a07abc101aa7fa62e81e77febffbede17d /lib/modules/4.1.52/extra/igs.ko
9e7c7dded04b9e91e5d4bd463756eb5d4aa3df0a3901abd17f46c6463e28ec25 /lib/modules/4.1.52/extra/pktflow.ko
7e12a333a348be3154e56869138edf4daca0e9b184987223e20055b6dd20e7e2 /lib/modules/4.1.52/extra/wl.ko
3eda416bb9d7e774d49e35b691462ce5575b3711c413392c71fcf1d64ec02475 /lib/modules/4.1.52/extra/wlcsm.ko
2927e148125ebc201480090d81fe56b791e24887342cebe3fff5561789810320 /lib/modules/4.1.52/kernel/drivers/net/bonding/bonding.ko
c63e2f86c0dde620ada83964dd18a8e2b76116238a03ad69ec88d376399dcefe /lib/modules/4.1.52/kernel/net/wireless/cfg80211.ko
c019efd3ed301f4d5b67f6cf119e165878a919cfc3c443877f6b862967934262 /lib/ld-linux.so.3
ba92e7b4d99da8c0f92205dd3d017cc93999744366c7cc31744c96b50edc7970 /lib/libc.so.6
af2998b3e9fbb9714863ea2235f42e3212772c9ee84dc3661dd927633c5ae9eb /lib/libpthread.so.0
3d65b3ace32976591b4bca79e33c1617e9e83e36d334e52a769dedfb605eb601 /lib/librt.so.1
cbfcfd4ff60dc6bd7ff04b58c38b3fde9529d029bb1bf16680afa4cffeb29d83 /usr/sbin/wl
HASHES
echo "$ok/$total gyári fájl egyezik."
[ "$ok" = "$total" ]

#!/bin/sh
# KAON AR1344_REV06. "network" and "rules" only print target configuration.
set -eu
network() {
    cat <<'UCI'
config interface 'loopback'
    option device 'lo'
    option proto 'static'
    option ipaddr '127.0.0.1'
    option netmask '255.0.0.0'

config device 'management_bridge'
    option name 'br0'
    option type 'bridge'
    option stp '1'
    list ports 'kaonlan1'

config interface 'lan'
    option device 'br0'
    option proto 'static'
    option ipaddr '192.168.1.20'
    option netmask '255.255.254.0'
UCI
}
rules() {
    cat <<'RULES'
# Target recipe for a fresh standalone driver instance, before netifd starts.
# The loader wrapper and the bcmvlan character device must already exist.
vlan() { /opt/kaon/ld-linux.so.3 --library-path /opt/kaon /opt/kaon/vlanctl "$@"; }
vlan --if eth1 --set-if-mode-rg
vlan --if-create-name eth1 kaonlan1
for tags in 0 1 2; do
    vlan --if eth1 --rx --tags "$tags" --default-miss-drop
    vlan --if eth1 --tx --tags "$tags" --default-miss-drop
    vlan --if eth1 --rx --tags "$tags" --set-rxif kaonlan1 --rule-append
    vlan --if eth1 --tx --tags "$tags" --filter-txif kaonlan1 --rule-append
done
ip link set dev eth1 up
ip link set dev kaonlan1 up
RULES
}
case "${1:-check}" in
    network) network; exit 0;;
    rules) rules; exit 0;;
    check) ;;
    *) echo 'Usage: management-lan.sh [check|network|rules]' >&2; exit 2;;
esac
fail() { echo "$*" >&2; exit 1; }
[ "$(cat /etc/image_version)" = 5027p1AR13441481951 ] || fail 'Ismeretlen gyári build.'
[ -c /dev/bcmvlan ] || fail 'A gyári bcmvlan eszköz nem elérhető.'
hash_ok() {
    value=$(sha256sum "$1") && [ "${value%% *}" = "$2" ]
}
hash_ok /bin/vlanctl 1e486e57da93d5b3c623c0a9a90dbae6d5f8e45cf6c0a21aabdcf198baa7ce8e || fail 'Eltérő vlanctl.'
hash_ok /lib/libvlanctl.so 7783329124c846b6c10d0f8caf913d424dc9a80e18defb17857b636bc103df43 || fail 'Eltérő libvlanctl.'
work=/mnt/kaon-lan-check-$$
umask 077
mkdir "$work"
mounted=0
cleanup() {
    cd /
    if [ "$mounted" = 1 ]; then umount "$work" || return 1; fi
    rm -rf "$work"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
mount -t tmpfs -o size=16m tmpfs "$work"
mounted=1
cd "$work"
digest=d35df2c93137c37bcd18057dbc9f8862e4029182ed0d86f4683886ddcfe0aba4
archive=/data/kaon-luci/rootfs.tar.gz
if [ ! -r "$archive" ]; then archive=/mnt/owrt-ram/owrt.tar.gz; fi
if [ ! -r "$archive" ]; then
    archive=$work/rootfs.tar.gz
    /bin/curl -fkSL --max-time 90 -o "$archive" https://downloads.openwrt.org/releases/24.10.2/targets/armsr/armv7/openwrt-24.10.2-armsr-armv7-rootfs.tar.gz
fi
hash_ok "$archive" "$digest" || fail 'A rootfs hash eltér.'
mkdir -p root/opt/kaon root/dev root/tmp/.uci root/etc/config
tar -xzf "$archive" -C root ./bin/busybox ./sbin/uci ./lib/ld-musl-armhf.so.1 ./lib/libc.so ./lib/libgcc_s.so.1 ./lib/libuci.so.20250120 ./lib/libubox.so.20240329
bb() { "$work/root/lib/ld-musl-armhf.so.1" --library-path "$work/root/lib" "$work/root/bin/busybox" "$@"; }
inside() { bb chroot "$work/root" "$@"; }
for f in /bin/vlanctl /lib/libvlanctl.so /lib/ld-linux.so.3 /lib/libc.so.6; do bb cp -L "$f" root/opt/kaon/; done
# Recreate only the two character devices in the temporary file system.
for dev in null bcmvlan; do
    numbers=$(bb ls -lnL "/dev/$dev" | awk '$1 ~ /^c/ {gsub(/,/, "", $5); print $5, $6}')
    set -- $numbers
    [ "$#" = 2 ] || fail "Nem olvasható az eszközazonosító: $dev"
    bb mknod -m 600 "root/dev/$dev" c "$1" "$2"
done
network >root/etc/config/network
[ "$(inside /sbin/uci get network.management_bridge.ports)" = kaonlan1 ]
[ "$(inside /sbin/uci get network.lan.ipaddr)" = 192.168.1.20 ]
[ "$(inside /sbin/uci get network.lan.netmask)" = 255.255.254.0 ]
echo 'OpenWrt UCI: br0, kaonlan1, 192.168.1.20/23'
for dir in rx tx; do
    inside /opt/kaon/ld-linux.so.3 --library-path /opt/kaon /opt/kaon/vlanctl --if eth1 "--$dir" --tags 0 --show-table
    echo "OpenWrt chroot: eth1 $dir --show-table: kilépési kód 0"
done

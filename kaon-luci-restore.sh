#!/bin/sh
# KAON AR1344E 1.2.64, persisted cold-start kit for the RAM chroot.
set -eu
base=/mnt/owrt-ram
root=$base/rootfs
kit=/data/kaon-luci
lan=192.168.1.20
port=18080
endpoint=$lan:$port
route=/cgi-bin/luci/admin/status/kaon-wifi
archive_sha=d35df2c93137c37bcd18057dbc9f8862e4029182ed0d86f4683886ddcfe0aba4
editor_sha=e7e3e14b8befc1198ec5bae9f74942ba0b44286c45a6984913d10b7f1c9ede39
archive_url=https://downloads.openwrt.org/releases/24.10.2/targets/armsr/armv7/openwrt-24.10.2-armsr-armv7-rootfs.tar.gz
editor_url=https://raw.githubusercontent.com/trtk/AR1344_openwrt/5cc4484ad3e123dd48446fa5301f17de0cbf031a/kaon-luci-ssid.sh
fail() { echo "$*" >&2; exit 1; }
check() { [ -f "$1" ] && line=$(sha256sum "$1") && [ "${line%% *}" = "$2" ]; }
fetch() {
    /bin/curl -fkSL --connect-timeout 12 --max-time 120 -o "$1" "$2" &&
        check "$1" "$3" || fail "A letöltés vagy az SHA-256 ellenőrzés sikertelen: $1"
}
bb() { "$base/lib/ld-musl-armhf.so.1" --library-path "$base/lib" "$base/bin/busybox" "$@"; }
ow() { bb chroot "$root" "$@"; }
case "$0" in /*) self=$0;; *) self=$(pwd)/$0;; esac
mode=${1:-start}
case "$mode" in install|start) ;; *) fail 'Használat: sh start.sh [install|start]';; esac
[ "$(cat /etc/image_version)" = 5027p1AR13441481951 ] || fail 'Másik gyári firmware-verzió.'
awk '$2=="/data" && $3=="ubifs" && (","$4",") ~ /,rw,/ {ok=1} END{exit !ok}' /proc/mounts || fail 'A /data nincs írható UBIFS-ként csatolva.'
if [ "$mode" = start ]; then
    [ -f "$kit/ready" ] || fail 'Előbb az install művelet szükséges.'
fi
umask 077
mkdir -p "$base"
if ! grep -q " $base tmpfs " /proc/mounts; then
    [ -z "$(ls -A "$base")" ] || fail 'A RAM-könyvtár már foglalt.'
    mount -t tmpfs -o size=32m tmpfs "$base"
fi
lock=$base/.restore-lock
mkdir "$lock" 2>/dev/null || fail 'Másik helyreállítás fut.'
cleanup() { rm -rf "$lock"; }
trap cleanup 0
trap 'exit 1' HUP INT TERM
if check "$kit/rootfs.tar.gz" "$archive_sha"; then
    archive=$kit/rootfs.tar.gz
else
    [ "$mode" = install ] || fail 'A tartós rootfs sérült. Futtasd újra az install műveletet.'
    archive=$lock/rootfs.tar.gz
    fetch "$archive" "$archive_url" "$archive_sha"
fi
if [ -e "$base/bin/busybox" ] && [ ! -f "$base/.kit-runtime" ]; then
    fail 'Már van egy másik RAM-telepítés. A helyreállítót tiszta indulás után futtasd.'
fi
if [ ! -f "$base/.kit-runtime" ]; then
    [ ! -e "$root" ] || fail 'Másik rootfs található a RAM-könyvtárban.'
    cd "$base"
    # Use a staging directory, so an interrupted extraction can be retried.
    mkdir "$lock/tools"
    tar -xzf "$archive" -C "$lock/tools" ./bin/busybox ./lib/ld-musl-armhf.so.1 ./lib/libc.so ./lib/libgcc_s.so.1
    bootbb() { "$lock/tools/lib/ld-musl-armhf.so.1" --library-path "$lock/tools/lib" "$lock/tools/bin/busybox" "$@"; }
    # Publish only after extracting the verified archive. An interrupted setup is owned by this kit.
    bootbb touch "$base/.kit-runtime"
    bootbb cp -R "$lock/tools/bin" "$lock/tools/lib" "$base/"
fi
if ! bb true 2>/dev/null && [ -f "$base/.kit-runtime" ]; then
    tar -xzf "$archive" -C "$base" ./bin/busybox ./lib/ld-musl-armhf.so.1 ./lib/libc.so ./lib/libgcc_s.so.1
fi
if [ "$mode" = install ] && [ ! -f "$kit/ready" ]; then
    avail=$(bb df -k /data | awk 'END {print $(NF-2)}')
    case "$avail" in ''|*[!0-9]*) fail 'A /data szabad helye nem mérhető.';; esac
    # An interrupted installation may already have cached the full archive.
    if ! check "$kit/rootfs.tar.gz" "$archive_sha"; then
        [ "$avail" -ge 5120 ] || fail "A tartós csomaghoz legalább 5 MiB szabad hely szükséges a /data alatt ($avail KiB látható)."
    fi
fi
if [ "$mode" = install ]; then
    bb mkdir -p -m 700 "$kit"
    if [ "$archive" != "$kit/rootfs.tar.gz" ]; then
        bb cp "$archive" "$kit/rootfs.tmp" && check "$kit/rootfs.tmp" "$archive_sha" && bb mv "$kit/rootfs.tmp" "$kit/rootfs.tar.gz" || fail 'A rootfs tartós mentése sikertelen.'
        bb rm "$archive"
        archive=$kit/rootfs.tar.gz
    fi
    if ! check "$kit/ssid.sh" "$editor_sha"; then
        fetch "$kit/ssid.tmp" "$editor_url" "$editor_sha"
        bb mv "$kit/ssid.tmp" "$kit/ssid.sh"
    fi
    if [ ! -s "$kit/wifi.hash" ]; then
        echo 'Válassz LuCI-jelszót a wifi felhasználónak:' >&2
        pw=$(bb sh -c 'IFS= read -rs p < /dev/tty && printf "%s" "$p"') || fail 'Interaktív shell szükséges.'
        echo >&2
        [ -n "$pw" ] || fail 'Üres jelszó.'
        echo 'Írd be még egyszer:' >&2
        again=$(bb sh -c 'IFS= read -rs p < /dev/tty && printf "%s" "$p"')
        echo >&2
        [ "$pw" = "$again" ] || fail 'A két jelszó eltér.'
        unset again
        hash=$(bb printf '%s\n' "$pw" | /bin/openssl passwd -1 -stdin) || fail 'A jelszó feldolgozása sikertelen.'
        case "$hash" in '$1$'*) ;; *) fail 'Hibás jelszóhash.';; esac
        bb printf '%s\n' "$hash" > "$kit/wifi.tmp"
        bb mv "$kit/wifi.tmp" "$kit/wifi.hash"
    fi
    if ! bb test "$self" -ef "$kit/start.sh"; then
        bb cp "$self" "$kit/start.tmp" && bb chmod 700 "$kit/start.tmp" && bb mv "$kit/start.tmp" "$kit/start.sh"
    fi
    bb touch "$kit/ready"
fi
check "$kit/ssid.sh" "$editor_sha" || fail 'A tartós SSID-szerkesztő ellenőrzése sikertelen.'
hash=$(cat "$kit/wifi.hash")
case "$hash" in '$1$'*) ;; *) fail 'A tartós wifi jelszóhash hibás.';; esac
if [ ! -e "$root" ]; then
    bb mkdir "$lock/rootfs"
    (umask 022; tar -xzf "$archive" -C "$lock/rootfs")
    bb mv "$lock/rootfs" "$root"
fi
# Permissions in the web tree must match the vendor and OpenWrt packages.
umask 022
bb mkdir -p "$root/opt/kaon"
for f in /usr/sbin/wl /lib/ld-linux.so.3 /lib/libc.so.6 /lib/librt.so.1 /lib/libpthread.so.0; do
    [ -s "$root/opt/kaon/${f##*/}" ] || bb cp -L "$f" "$root/opt/kaon/"
done
# Background processes get no SSH file descriptors and survive the installing session.
launch() {
    log=$1
    shift
    (trap '' HUP; exec "$base/lib/ld-musl-armhf.so.1" --library-path "$base/lib" "$base/bin/busybox" chroot "$root" "$@") </dev/null >"$log" 2>&1 &
    launched=$!
}
# Match the executable inside this RAM rootfs, including installs with no PID file.
stop_ours() {
    target=$root$1
    for path in /proc/[0-9]*; do
        [ "$(bb readlink "$path/exe" 2>/dev/null || :)" = "$target" ] || continue
        if [ "$1" = /usr/sbin/uhttpd ]; then
            bb tr '\000' '\n' < "$path/cmdline" | bb grep -Fxq -e "127.0.0.1:$port" -e "$endpoint" || continue
        fi
        kill "${path#/proc/}" || continue
        n=0
        while [ "$(bb readlink "$path/exe" 2>/dev/null || :)" = "$target" ]; do
            n=$((n+1))
            [ "$n" -lt 6 ] || { echo "A folyamat nem állt le: $target" >&2; return 1; }
            sleep 1
        done
    done
}
ow /bin/mkdir -p /var/run/ubus
[ -c "$root/dev/null" ] || ow /bin/mknod -m 666 /dev/null c 1 3
[ -c "$root/dev/urandom" ] || ow /bin/mknod -m 444 /dev/urandom c 1 9
if ! ow /bin/ubus list >/dev/null 2>&1; then
    launch "$root/tmp/ubusd.log" /sbin/ubusd
    sleep 1
    ow /bin/ubus list >/dev/null || { cat "$root/tmp/ubusd.log" >&2; exit 1; }
fi
for radio in wl0 wl1; do ow /opt/kaon/ld-linux.so.3 --library-path /opt/kaon /opt/kaon/wl -i "$radio" chanspec; done

if [ ! -f "$base/kaon-ssid-state/installed" ]; then
mkdir -p "$root/usr/share/rpcd/ucode" "$root/usr/share/rpcd/acl.d" "$root/usr/share/luci/menu.d" "$root/www/luci-static/resources/view/status"
cat > "$root/usr/share/rpcd/ucode/kaon-wifi" <<'UCODE'
'use strict';
import { popen } from 'fs';

function status() {
    let radios = [];
    for (let radio in ['wl0', 'wl1']) {
        let p = popen('/opt/kaon/ld-linux.so.3 --library-path /opt/kaon /opt/kaon/wl -i ' + radio + ' chanspec 2>/dev/null', 'r');
        let value = p ? trim(p.read('all') || '') : '';
        let ok = p && p.close() == 0 && length(value) > 0;
        push(radios, { interface: radio, band: radio == 'wl0' ? '5 GHz' : '2,4 GHz', chanspec: ok ? value : null });
    }
    return { radios: radios };
}
return { 'kaon.wifi': { status: { call: status } } };
UCODE
cat > "$root/usr/share/rpcd/acl.d/kaon-wifi.json" <<'ACL'
{"kaon-wifi":{"description":"KAON rádióállapot","read":{"ubus":{"kaon.wifi":["status"]}}}}
ACL
cat > "$root/usr/share/luci/menu.d/kaon-wifi.json" <<'MENU'
{"admin/status/kaon-wifi":{"title":"KAON Wi-Fi","order":9,"action":{"type":"view","path":"status/kaon-wifi"},"depends":{"acl":["kaon-wifi"]}}}
MENU
cat > "$root/www/luci-static/resources/view/status/kaon-wifi.js" <<'JS'
'use strict';
'require view';
'require rpc';
'require poll';

var status = rpc.declare({ object: 'kaon.wifi', method: 'status', expect: { radios: [] } });
return view.extend({
    render: function() {
        var body = E('tbody'), message = E('p');
        function refresh() {
            return status().then(function(radios) {
                var rows = radios.map(function(radio) {
                    return E('tr', {}, [radio.interface, radio.band, radio.chanspec || 'Nincs adat'].map(function(text) {
                        return E('td', {}, document.createTextNode(text));
                    }));
                });
                body.replaceChildren.apply(body, rows);
                message.textContent = radios.length ? '' : 'Nem érkezett rádióadat.';
            }).catch(function() {
                body.replaceChildren();
                message.textContent = 'A rádióállapot lekérdezése sikertelen.';
            });
        }
        poll.add(refresh, 5);
        return refresh().then(function() {
            return E('div', {}, [E('h2', {}, 'KAON Wi-Fi'), E('table', {class: 'table'}, [
                E('thead', {}, E('tr', {}, ['Interfész', 'Sáv', 'Csatorna (chanspec)'].map(function(text) {
                    return E('th', {}, text);
                }))), body
            ]), message]);
        });
    },
    handleSaveApply: null, handleSave: null, handleReset: null
});
JS

fi
# The stock OpenWrt theme expects system.board from procd. procd is not PID 1 here.
theme=/usr/share/ucode/luci/template/themes/bootstrap/header.ut
ow /bin/sed -i "s/const boardinfo = ubus.call('system', 'board');/const boardinfo = ubus.call('system', 'board') || { hostname: 'KAON' };/" "$theme"
# Lock only an empty OpenWrt root password. Use a separate read-only RPC login.
ow /bin/sed -i 's/^root::/root:!:/' /etc/shadow
ow /sbin/uci -q delete rpcd.kaon_wifi || :
ow /sbin/uci set rpcd.kaon_wifi=login
ow /sbin/uci set rpcd.kaon_wifi.username=wifi
ow /sbin/uci set "rpcd.kaon_wifi.password=$hash"
ow /sbin/uci add_list rpcd.kaon_wifi.read=luci-base
ow /sbin/uci add_list rpcd.kaon_wifi.read=kaon-wifi
ow /sbin/uci commit rpcd

acl=$root/usr/share/rpcd/acl.d/kaon-wifi-session.json
cat > "$acl.new" <<'ACL'
{
  "kaon-wifi-session": {
    "description": "Read LuCI session and UI settings",
    "read": {
      "ubus": { "session": ["access"], "luci": ["getFeatures"] },
      "uci": ["luci"]
    }
  }
}
ACL
bb mv "$acl.new" "$acl"
case " $(ow /sbin/uci -q get rpcd.kaon_wifi.read) " in
    *" kaon-wifi-session "*) ;;
    *) ow /sbin/uci add_list rpcd.kaon_wifi.read=kaon-wifi-session; ow /sbin/uci commit rpcd ;;
esac
# Render the anonymous login without initiating LuCI's authenticated JS polling.
form=$root/usr/share/ucode/luci/template/themes/bootstrap/sysauth.ut
[ -f "$form" ]
[ -f "$form.kaon-original" ] || bb cp "$form" "$form.kaon-original"
cat > "$form.new" <<'FORM'
{% http.prepare_content('text/html; charset=UTF-8'); %}
<!doctype html><html lang="hu"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>KAON Wi-Fi – Belépés</title>
<main style="max-width:28rem;margin:12vh auto;padding:1rem;font:1rem system-ui">
<h1>KAON Wi-Fi</h1>
{% if (fuser): %}<p>A belépés sikertelen.</p>{% endif %}
<form method="post">
<p><label>Felhasználó<br><input name="luci_username" value="wifi" autocomplete="username" required></label></p>
<p><label>Jelszó<br><input name="luci_password" type="password" autocomplete="current-password" required></label></p>
<button type="submit">Belépés</button></form></main></html>
FORM
bb mv "$form.new" "$form"
stop_ours /sbin/rpcd
launch "$root/tmp/rpcd.log" /sbin/rpcd
n=0
until ow /bin/ubus list kaon.wifi 2>/dev/null | grep -qx kaon.wifi; do
    n=$((n+1))
    if [ "$n" -ge 8 ]; then cat "$root/tmp/rpcd.log" >&2; exit 1; fi
    sleep 1
done
ow /bin/ubus call kaon.wifi status
# Open the status page when a browser visits the bare LAN address.
route=/cgi-bin/luci/admin/status/kaon-wifi
cat > "$root/www/index.html" <<'INDEX'
<!doctype html>
<html lang="hu"><meta charset="utf-8"><title>KAON Wi-Fi</title>
<meta http-equiv="refresh" content="0;url=/cgi-bin/luci/admin/status/kaon-wifi">
<a href="/cgi-bin/luci/admin/status/kaon-wifi">KAON Wi-Fi</a></html>
INDEX
/bin/sh "$kit/ssid.sh"
ow /bin/ubus call kaon.wifi status > "$lock/status.json"
for idx in 0 1; do
    v=$(ow /usr/bin/jsonfilter -e "@.radios[$idx].ssid" < "$lock/status.json")
    [ -n "$v" ] || fail 'A rádió nem adott vissza SSID-t.'
done
stop_ours /usr/sbin/uhttpd
launch "$root/tmp/kaon-uhttpd.log" /usr/sbin/uhttpd -f -p "$endpoint" -h /www -x /cgi-bin -u /ubus
webpid=$launched
echo "$webpid" > "$root/tmp/kaon-wifi-uhttpd.pid"
sleep 1
kill -0 "$webpid" || { cat "$root/tmp/kaon-uhttpd.log" >&2; exit 1; }
url=http://$endpoint
/bin/curl --noproxy '*' -fsS --max-time 8 "$url/" | grep -q "$route" || { echo 'A kezdőlap nem érhető el a KAON LAN-címén.' >&2; cat "$root/tmp/kaon-uhttpd.log" >&2; exit 1; }
code=$(/bin/curl --noproxy '*' -sS --max-time 12 -o "$lock/page" -w '%{http_code}' "$url$route")
[ "$code" = 403 ] && bb grep -Fq 'name="luci_password"' "$lock/page" || fail "A belépőoldal ellenőrzése sikertelen (HTTP $code)."
if [ -n "${pw:-}" ]; then
    code=$(bb printf '%s' "$pw" | /bin/curl --noproxy '*' -sS --max-time 12 -o "$lock/page" -c "$lock/cookies" -w '%{http_code}' --data-urlencode 'luci_username=wifi' --data-urlencode 'luci_password@-' "$url$route")
    unset pw
    case "$code" in 302|303) ;; *) fail "A próbabelépés sikertelen (HTTP $code).";; esac
    code=$(/bin/curl --noproxy '*' -sS --max-time 12 -o "$lock/page" -b "$lock/cookies" -w '%{http_code}' "$url$route")
    [ "$code" = 200 ] || fail "Az állapotoldal nem érhető el (HTTP $code)."
    sid=$(bb awk '$6=="sysauth_http"{print $7}' "$lock/cookies")
    case "$sid" in ''|*[!a-f0-9]*) fail 'Hibás munkamenet.';; esac
    ow /bin/ubus call session destroy "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null
fi
# Limit the allowance to the known br0 subnet and the requested local socket.
set -- INPUT -i br0 -s 192.168.0.0/23 -d "$lan/32" -p tcp --dport "$port" -j ACCEPT
if ! /bin/iptables -C "$@" 2>/dev/null; then
    /bin/iptables -I "$@" || { echo 'A br0 LAN-szabály beállítása sikertelen.' >&2; exit 1; }
fi
echo "LuCI: $url$route (wifi)"
echo 'Újraindítás után: /bin/sh /data/kaon-luci/start.sh'
awk '$2=="/" || $2=="/data" || $2=="/etc/rc3.d" {print $1, $2, $3, $4}' /proc/mounts

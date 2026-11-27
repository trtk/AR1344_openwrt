#!/bin/sh
# Run in the KAON vendor shell after the OpenWrt RAM and ubus tests.
set -eu
base=/mnt/owrt-ram
root=$base/rootfs
lan=192.168.1.20
port=18080
endpoint=$lan:$port
grep -q " $base tmpfs " /proc/mounts || { echo 'A RAM-fájlrendszer nincs felcsatolva.' >&2; exit 1; }
cd "$base"
bb() { "$base/lib/ld-musl-armhf.so.1" --library-path "$base/lib" "$base/bin/busybox" "$@"; }
ow() { bb chroot "$root" "$@"; }
# Background processes get no SSH file descriptors and survive the installing session.
launch() {
    log=$1
    shift
    "$base/lib/ld-musl-armhf.so.1" --library-path "$base/lib" "$base/bin/busybox" chroot "$root" "$@" </dev/null >"$log" 2>&1 &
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

# The stock OpenWrt theme expects system.board from procd. procd is not PID 1 here.
theme=/usr/share/ucode/luci/template/themes/bootstrap/header.ut
ow /bin/sed -i "s/const boardinfo = ubus.call('system', 'board');/const boardinfo = ubus.call('system', 'board') || { hostname: 'KAON' };/" "$theme"
# Lock only an empty OpenWrt root password. Use a separate read-only RPC login.
ow /bin/sed -i 's/^root::/root:!:/' /etc/shadow
password=$(/bin/openssl rand -hex 16)
[ "${#password}" = 32 ] || exit 1
hash=$(echo "$password" | /bin/openssl passwd -1 -stdin)
case "$hash" in '$1$'*) ;; *) echo 'Hiba a jelszó létrehozásakor.' >&2; exit 1;; esac
ow /sbin/uci -q delete rpcd.kaon_wifi || :
ow /sbin/uci set rpcd.kaon_wifi=login
ow /sbin/uci set rpcd.kaon_wifi.username=wifi
ow /sbin/uci set "rpcd.kaon_wifi.password=$hash"
ow /sbin/uci add_list rpcd.kaon_wifi.read=luci-base
ow /sbin/uci add_list rpcd.kaon_wifi.read=kaon-wifi
ow /sbin/uci commit rpcd

stop_ours /sbin/rpcd
launch "$root/tmp/rpcd.log" /sbin/rpcd
n=0
until ow /bin/ubus list kaon.wifi 2>/dev/null | grep -qx kaon.wifi; do
    n=$((n+1))
    if [ "$n" -ge 8 ]; then cat "$root/tmp/rpcd.log" >&2; exit 1; fi
    sleep 1
done
ow /bin/ubus call kaon.wifi status
sid=$(ow /bin/ubus call session login "{\"username\":\"wifi\",\"password\":\"$password\"}" | ow /usr/bin/jsonfilter -e '@.ubus_rpc_session')
[ "${#sid}" = 32 ] || { echo 'A wifi fiók belépési próbája sikertelen.' >&2; exit 1; }
access() {
    ow /bin/ubus call session access "{\"ubus_rpc_session\":\"$sid\",\"scope\":\"ubus\",\"object\":\"$1\",\"function\":\"$2\"}" | ow /usr/bin/jsonfilter -e '@.access'
}
[ "$(access kaon.wifi status)" = true ] && [ "$(access file exec)" = false ] || { echo 'A jogosultságpróba sikertelen.' >&2; exit 1; }
ow /bin/ubus call session destroy "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null
# Open the status page when a browser visits the bare LAN address.
route=/cgi-bin/luci/admin/status/kaon-wifi
cat > "$root/www/index.html" <<'INDEX'
<!doctype html>
<html lang="hu"><meta charset="utf-8"><title>KAON Wi-Fi</title>
<meta http-equiv="refresh" content="0;url=/cgi-bin/luci/admin/status/kaon-wifi">
<a href="/cgi-bin/luci/admin/status/kaon-wifi">KAON Wi-Fi</a></html>
INDEX
stop_ours /usr/sbin/uhttpd
launch "$root/tmp/kaon-uhttpd.log" /usr/sbin/uhttpd -f -p "$endpoint" -h /www -x /cgi-bin -u /ubus
webpid=$launched
echo "$webpid" > "$root/tmp/kaon-wifi-uhttpd.pid"
sleep 1
kill -0 "$webpid" || { cat "$root/tmp/kaon-uhttpd.log" >&2; exit 1; }
url=http://$endpoint
/bin/curl --noproxy '*' -fsS --max-time 8 "$url/" | grep -q "$route" || { echo 'A kezdőlap nem érhető el a KAON LAN-címén.' >&2; cat "$root/tmp/kaon-uhttpd.log" >&2; exit 1; }
# LuCI serves its sign-in form with 403 and a login-required header.
probe="$root/tmp/kaon-luci-login"
http_code=$(/bin/curl --noproxy '*' -sS --max-time 10 -D "$probe.headers" -o "$probe.html" -w '%{http_code}' "$url$route") || {
    echo 'A LuCI HTTP-kapcsolat sikertelen.' >&2
    cat "$root/tmp/kaon-uhttpd.log" >&2
    exit 1
}
if [ "$http_code" != 403 ] || ! bb grep -iq '^X-LuCI-Login-Required:[[:space:]]*yes[[:space:]]*$' "$probe.headers" || ! bb grep -Fq 'name="luci_password"' "$probe.html"; then
    echo "Nem a várt LuCI belépőűrlap érkezett (HTTP $http_code). Válasz: $probe.headers és $probe.html" >&2
    cat "$root/tmp/kaon-uhttpd.log" >&2
    exit 1
fi
# Limit the allowance to the known br0 subnet and the requested local socket.
set -- INPUT -i br0 -s 192.168.0.0/23 -d "$lan/32" -p tcp --dport "$port" -j ACCEPT
if ! /bin/iptables -C "$@" 2>/dev/null; then
    /bin/iptables -I "$@" || { echo 'A br0 LAN-szabály beállítása sikertelen.' >&2; exit 1; }
fi
echo "LuCI: $url/"
echo "Felhasználó: wifi"
echo "Jelszó: $password"

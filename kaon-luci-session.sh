#!/bin/sh
# Apply to the running KAON RAM install. Keep the existing wifi account.
set -eu
base=/mnt/owrt-ram
root=$base/rootfs
grep -q " $base tmpfs " /proc/mounts || { echo 'Az OpenWrt RAM-telepítés nem fut.' >&2; exit 1; }
bb() { "$base/lib/ld-musl-armhf.so.1" --library-path "$base/lib" "$base/bin/busybox" "$@"; }
ow() { bb chroot "$root" "$@"; }
[ "$(ow /sbin/uci -q get rpcd.kaon_wifi.username)" = wifi ] || { echo 'A wifi fiók hiányzik.' >&2; exit 1; }
ow /bin/ubus list kaon.wifi | bb grep -qx kaon.wifi || { echo "Az OpenWrt kaon.wifi ubus szolgáltatása nem elérhető." >&2; exit 1; }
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
# CGI requests start a fresh LuCI process. rpcd reads login ACLs for new sessions.
lan=192.168.1.20
port=18080
endpoint=$lan:$port
url=http://$endpoint
page=$url/cgi-bin/luci/admin/status/kaon-wifi
umask 077
tmp=$(bb mktemp -d "$base/session-test.XXXXXX")
sid=''
cleanup() {
    if [ -n "$sid" ]; then ow /bin/ubus call session destroy "{\"ubus_rpc_session\":\"$sid\"}" >/dev/null 2>&1 || :; fi
    bb rm -rf "$tmp"
}
trap cleanup 0
http() { /bin/curl -sS --max-time 12 --noproxy '*' "$@"; }
fail() { echo "$1" >&2; exit 1; }
# A reply of any HTTP status proves that a listener is already present.
# Launch a new daemon only on connection refusal/failure (curl exit 7).
probe_http() { http --connect-timeout 2 --max-time 3 -o /dev/null "$url/"; }
if probe_http 2>"$tmp/connect.err"; then
    :
else
    reason=$?
    [ "$reason" = 7 ] || { cat "$tmp/connect.err" >&2; fail "HTTP-próba: curl $reason"; }
    log=$root/tmp/kaon-uhttpd.log
    echo "A LuCI HTTP-szolgáltatás indítása: $endpoint"
    (
        trap '' HUP
        exec "$base/lib/ld-musl-armhf.so.1" --library-path "$base/lib" "$base/bin/busybox" chroot "$root" /usr/sbin/uhttpd -f -p "$endpoint" -h /www -x /cgi-bin -u /ubus
    ) </dev/null >>"$log" 2>&1 &
    webpid=$!
    n=0
    until probe_http 2>"$tmp/connect.err"; do
        if ! kill -0 "$webpid" 2>/dev/null || [ "$n" -ge 6 ]; then
            cat "$tmp/connect.err" >&2
            bb tail -n 12 "$log" >&2
            fail "Az uhttpd nem érhető el: $endpoint"
        fi
        n=$((n+1))
        sleep 1
    done
    if kill -0 "$webpid" 2>/dev/null; then echo "$webpid" > "$root/tmp/kaon-wifi-uhttpd.pid"; fi
fi
code=$(http -o "$tmp/page" -w '%{http_code}' "$page")
[ "$code" = 403 ] && bb grep -q 'name="luci_password"' "$tmp/page" || fail "Belépőűrlap: HTTP $code"
echo 'Írd be a meglévő wifi jelszót (nem jelenik meg):' >&2
pw=$(bb sh -c 'IFS= read -rs p </dev/tty || exit 1; printf "%s" "$p"')
echo >&2
code=$(bb printf '%s' "$pw" | http -o "$tmp/page" -c "$tmp/jar" -w '%{http_code}' --data-urlencode 'luci_username=wifi' --data-urlencode 'luci_password@-' "$page")
unset pw
case "$code" in 302|303) ;; *) fail "Webes belépés: HTTP $code (ellenőrizd a wifi jelszót)." ;; esac
sid=$(bb awk '$6 == "sysauth_http" {print $7}' "$tmp/jar")
[ "${#sid}" = 32 ] || fail 'A belépés után nem érkezett LuCI-munkamenetsüti.'
code=$(http -o "$tmp/page" -b "$tmp/jar" -w '%{http_code}' "$page")
[ "$code" = 200 ] && bb grep -q 'status/kaon-wifi' "$tmp/page" || fail "Állapotoldal sütivel: HTTP $code"
rpc() {
    bb printf '{"jsonrpc":"2.0","id":1,"method":"call","params":["%s","%s","%s",%s]}' "$sid" "$1" "$2" "$3" |
        http -f -H 'Content-Type: application/json' --data-binary @- "$url/ubus/" >"$tmp/rpc"
}
check_access() {
    rpc session access "{\"scope\":\"$1\",\"object\":\"$2\",\"function\":\"$3\"}"
    [ "$(ow /usr/bin/jsonfilter -e '@.result[1].access' <"$tmp/rpc")" = "$4" ] || fail "Jogosultságpróba sikertelen: $1 $2 $3"
}
check_access uci luci read true
check_access ubus file exec false
rpc kaon.wifi status '{}'
radios=$(ow /usr/bin/jsonfilter -e '@.result[1].radios[*].interface' <"$tmp/rpc")
for r in wl0 wl1; do echo "$radios" | bb grep -qx "$r" || fail "Webes rádiólekérdezés sikertelen: $r"; done
# An earlier installer may have stopped before allowing access from br0.
set -- INPUT -i br0 -s 192.168.0.0/23 -d "$lan/32" -p tcp --dport "$port" -j ACCEPT
if ! /bin/iptables -C "$@" 2>/dev/null; then /bin/iptables -I "$@" || fail 'A LAN tűzfalszabály beállítása sikertelen.'; fi
echo "OK: webes belépés, süti, LuCI jogosultságok, wl0 és wl1. Nyisd meg: $page"

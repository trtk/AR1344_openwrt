#!/bin/sh
# Apply to the running KAON RAM install. Keep the existing wifi account.
set -eu
base=/mnt/owrt-ram
root=$base/rootfs
grep -q " $base tmpfs " /proc/mounts || { echo 'Az OpenWrt RAM-telepítés nem fut.' >&2; exit 1; }
bb() { "$base/lib/ld-musl-armhf.so.1" --library-path "$base/lib" "$base/bin/busybox" "$@"; }
ow() { bb chroot "$root" "$@"; }
[ "$(ow /sbin/uci -q get rpcd.kaon_wifi.username)" = wifi ] || { echo 'A wifi fiók hiányzik.' >&2; exit 1; }
ow /bin/ubus list kaon.wifi | bb grep -qx kaon.wifi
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
url=http://192.168.1.20:18080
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
echo "OK: webes belépés, süti, LuCI jogosultságok, wl0 és wl1. Nyisd meg: $page"

#!/bin/sh
# Install into the running KAON 1.2.64 RAM setup. Invoke with 'remove' to undo.
set -eu
base=/mnt/owrt-ram
root=$base/rootfs
state=$base/kaon-ssid-state
asset=/webs/assets/js/common.js
plugin=$root/usr/share/rpcd/ucode/kaon-wifi
view=$root/www/luci-static/resources/view/status/kaon-wifi.js
bb() { "$base/lib/ld-musl-armhf.so.1" --library-path "$base/lib" "$base/bin/busybox" "$@"; }
ow() { bb chroot "$root" "$@"; }
die() { echo "$*" >&2; exit 1; }
grep -q " $base tmpfs " /proc/mounts || die 'Az OpenWrt RAM-környezet hiányzik.'
[ "$(cat /etc/image_version)" = 5027p1AR13441481951 ] || die 'Eltérő gyári firmware.'
[ -f "$plugin" ] && [ -f "$view" ] && [ -f "$asset" ] || die 'A működő KAON LuCI és a gyári webfelület szükséges.'
mode=${1:-install}
case "$mode" in install|remove) ;; *) die 'Az elérhető műveletek: install, remove.';; esac
mounted() { grep -Fq " $asset " /proc/mounts; }
ownmount() { mounted && bb test "$asset" -ef "$state/common.js"; }
restart_rpc() {
    for p in /proc/[0-9]*; do
        [ "$(bb readlink "$p/exe" 2>/dev/null || :)" = "$root/sbin/rpcd" ] || continue
        kill "${p#/proc/}" || return 1
        i=0
        while [ "$(bb readlink "$p/exe" 2>/dev/null || :)" = "$root/sbin/rpcd" ]; do
            i=$((i+1)); [ "$i" -lt 8 ] || return 1; sleep 1
        done
    done
    "$base/lib/ld-musl-armhf.so.1" --library-path "$base/lib" "$base/bin/busybox" chroot "$root" /sbin/rpcd </dev/null >"$root/tmp/kaon-ssid-rpcd.log" 2>&1 &
    i=0
    until ow /bin/ubus list kaon.wifi 2>/dev/null | grep -qx kaon.wifi; do
        i=$((i+1)); [ "$i" -lt 10 ] || return 1; sleep 1
    done
}
restore() {
    if mounted; then ownmount && bb umount "$asset" || return 1; fi
    bb cp -p "$state/status.original" "$plugin.old" && bb mv "$plugin.old" "$plugin" &&
    bb cp -p "$state/view.original" "$view.old" && bb mv "$view.old" "$view" &&
    restart_rpc
}
bb mkdir "$base/.kaon-ssid-lock" || die 'Másik telepítés fut.'
rollback=0
cleanup() {
    rc=$?
    trap - EXIT HUP INT TERM
    if [ "$rollback" = 1 ]; then
        if restore; then bb rm -rf "$state"; else echo 'A visszaállításhoz futtasd a telepítőt remove argumentummal.' >&2; fi
    fi
    bb rmdir "$base/.kaon-ssid-lock"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
if [ "$mode" = remove ]; then
    [ -d "$state" ] || { echo 'Nincs telepítve.'; exit 0; }
    restore || die 'A visszaállítás sikertelen.'
    bb rm -rf "$state"; echo 'Az előző KAON LuCI nézet visszaállítva.'; exit 0
fi
if [ -e "$state" ]; then
    ownmount && [ -f "$state/installed" ] && { echo 'Az SSID-szerkesztő már telepítve van.'; exit 0; }
    die 'Korábbi telepítés található. Futtasd a telepítőt remove argumentummal.'
fi
if mounted; then die 'A gyári webes fájlon már van másik csatolás.'; fi
grep -q 'function validSSIDName' "$asset" || die 'Ismeretlen gyári webes fájl.'
ow /bin/ubus call kaon.wifi status >/dev/null || die 'A meglévő rádióállapot nem érhető el.'
for ap in wl0.1 wl1.1; do /usr/sbin/wl -i "$ap" ssid | grep -q '^Current SSID: "' || die "Nincs SSID-adat: $ap"; done
bb mkdir -m 700 "$state"
bb cp -p "$plugin" "$state/status.original"
bb cp -p "$view" "$state/view.original"
bb cp "$asset" "$state/common.js"
echo >> "$state/common.js"
cat >> "$state/common.js" <<'KAON_EOF'
// KAON-LUCI-SSID-HANDOFF v1
(function () {
    'use strict';
    var luci = 'http://192.168.1.20:18080';
    if (location.origin !== 'http://192.168.1.20' || window !== window.top || !window.opener) return;
    if (window.kaonSsidListener) window.removeEventListener('message', window.kaonSsidListener);
    function prepare(e) {
        if (e.origin !== luci || e.source !== window.opener) return;
        var d = e.data;
        if (!d || d.kind !== 'kaon-ssid-draft' || !/^[0-9a-f]{32}$/.test(d.id) ||
            (d.band !== '2g' && d.band !== '5g') || window.kaonLastDraft === d.id) return;
        var form2 = document.getElementById('pr_24g'), form5 = document.getElementById('pr_5g');
        var two = document.getElementById('2G_ssid'), five = document.getElementById('5G_ssid');
        var steering = document.getElementById('band-steering');
        if (!form2 || !form5 || !two || !five || !steering || !form2.contains(two) ||
            !form5.contains(five) || !two.getClientRects().length || !five.getClientRects().length) return;
        window.kaonLastDraft = d.id;
        function reply(result) { e.source.postMessage({kind:'kaon-ssid-reply', id:d.id, result:result}, luci); }
        var field = d.band === '2g' ? two : five;
        if (steering.checked) return reply('steering');
        if (field.disabled || field.readOnly || two.value !== d.two || five.value !== d.five) return reply('stale');
        if (typeof d.name !== 'string' || !d.name || new TextEncoder().encode(d.name).length > 32 ||
            /[\x00-\x1f\x7f%&\\/]/.test(d.name)) return reply('invalid');
        var label = d.band === '2g' ? '2,4 GHz' : '5 GHz';
        if (!window.confirm(label + ' SSID: ' + field.value + ' → ' + d.name + '\nKitöltöd a gyári űrlapot?')) return reply('cancel');
        field.value = d.name;
        field.focus();
        reply('filled');
    }
    window.kaonSsidListener = prepare;
    window.addEventListener('message', prepare);
})();
KAON_EOF
cat > "$state/status.new" <<'KAON_EOF'
'use strict';
import { popen } from 'fs';

function read_wl(ifname, key) {
    let pipe = popen('/opt/kaon/ld-linux.so.3 --library-path /opt/kaon /opt/kaon/wl -i ' + ifname + ' ' + key + ' 2>/dev/null', 'r');
    if (!pipe) return null;
    let out = trim(pipe.read('all') || '');
    return pipe.close() == 0 && length(out) ? out : null;
}

function status() {
    let radios = [];
    for (let dev in ['wl0', 'wl1']) {
        let ap = dev + '.1';
        let line = read_wl(ap, 'ssid');
        let name = line ? match(line, /^Current SSID: "(.*)"$/) : null;
        push(radios, { interface: dev, ap: ap, band: dev == 'wl0' ? '5 GHz' : '2,4 GHz',
            ssid: name ? name[1] : null, chanspec: read_wl(dev, 'chanspec') });
    }
    return { radios: radios };
}
return { 'kaon.wifi': { status: { call: status } } };
KAON_EOF
cat > "$state/view.new" <<'KAON_EOF'
'use strict';
'require view';
'require rpc';
'require poll';

var getStatus = rpc.declare({ object: 'kaon.wifi', method: 'status', expect: { radios: [] } });
var stock = 'http://192.168.1.20';
return view.extend({
    render: function() {
        var body = E('tbody'), note = E('p', {'role':'status'}), error = E('p');
        var band = E('select', {}, [E('option', {value:'2g'}, '2,4 GHz'), E('option', {value:'5g'}, '5 GHz')]);
        var name = E('input', {type:'text', maxlength:'32', autocomplete:'off'});
        var button = E('button', {type:'button', 'class':'btn cbi-button-action'}, 'Megnyitás a gyári felületen');
        var current, expected, until, draft, tab, timer, refreshing;
        function stopSending() { clearInterval(timer); draft = null; }
        function refresh() {
            if (refreshing) return refreshing;
            refreshing = getStatus().then(function(radios) {
                current = {};
                body.replaceChildren();
                radios.forEach(function(r) {
                    if (r.ap === 'wl0.1') current.five = r.ssid;
                    if (r.ap === 'wl1.1') current.two = r.ssid;
                    body.appendChild(E('tr', {}, [r.ap || r.interface, r.band, r.ssid, r.chanspec].map(function(value) {
                        return E('td', {}, document.createTextNode(value == null ? 'Nincs adat' : value));
                    })));
                });
                error.textContent = '';
                button.disabled = typeof current.two !== 'string' || typeof current.five !== 'string';
                if (expected && current.two === expected.two && current.five === expected.five) {
                    note.textContent = 'A rádiók visszaigazolták mindkét hálózat nevét.';
                    expected = null;
                } else if (expected && Date.now() > until) {
                    note.textContent = 'A két rádió állapota még nem igazolta a kért beállítást. Az aktuális nevek a táblázatban láthatók.';
                    expected = null;
                }
            }).catch(function() {
                current = null;
                button.disabled = true;
                body.replaceChildren();
                error.textContent = 'A rádiók jelenleg nem érhetők el.';
            }).finally(function() { refreshing = null; });
            return refreshing;
        }
        var replies = {
            filled:'Az új név a gyári űrlapon van. Ott kattints az Alkalmaz gombra, majd erősítsd meg a mentést.',
            cancel:'Az előkészítést megszakítottad.',
            stale:'Eltérés van a gyári űrlap és a rádiók között, vagy a mező zárolt. Frissítsd a gyári oldalt.',
            steering:'A band steering összehangolja a két nevet. Az egyetlen sávot érintő átnevezéshez külön SSID-k szükségesek.',
            invalid:'A gyári űrlaphoz másik név szükséges.'
        };
        function receive(e) {
            if (!draft || e.origin !== stock || e.source !== tab || !e.data ||
                e.data.kind !== 'kaon-ssid-reply' || e.data.id !== draft.id ||
                !Object.prototype.hasOwnProperty.call(replies, e.data.result)) return;
            note.textContent = replies[e.data.result];
            if (e.data.result === 'filled') {
                expected = {two:draft.two, five:draft.five};
                expected[draft.band === '2g' ? 'two' : 'five'] = draft.name;
                until = Date.now() + 180000;
            }
            stopSending();
        }
        window.addEventListener('message', receive);
        button.onclick = function() {
            if (!current || button.disabled) return;
            var value = name.value, key = band.value === '2g' ? 'two' : 'five';
            if (!value || new TextEncoder().encode(value).length > 32 || /[\x00-\x1f\x7f%&\\/]/.test(value)) {
                note.textContent = 'Adj meg 1–32 bájtos SSID-t vezérlőjel, %, &, perjel és fordított perjel nélkül.'; return;
            }
            if (value === current[key]) { note.textContent = 'A rádió már ezt a nevet használja.'; return; }
            if (draft || expected) {
                if (!window.confirm('Az előző művelet követése még folyamatban van. Új átnevezést kezdesz?')) return;
            }
            stopSending(); expected = null;
            tab = window.open(stock + '/', '_blank');
            if (!tab) { note.textContent = 'Engedélyezd a gyári oldal megnyitását új lapon.'; return; }
            var id = Array.from(crypto.getRandomValues(new Uint8Array(16)), function(v) { return ('0' + v.toString(16)).slice(-2); }).join('');
            draft = {kind:'kaon-ssid-draft', id:id, name:value, band:band.value, two:current.two, five:current.five};
            var deadline = Date.now() + 180000;
            note.textContent = 'Az új lapon lépj be a masterre, és nyisd meg a Wi-Fi-beállításokat.';
            timer = setInterval(function() {
                if (tab.closed || Date.now() > deadline) {
                    stopSending(); note.textContent = 'A gyári űrlap nem igazolta a kitöltést. Próbáld újra a master Wi-Fi-oldalán.'; return;
                }
                tab.postMessage(draft, stock);
            }, 1000);
        };
        button.disabled = true;
        poll.add(refresh, 5);
        window.addEventListener('pagehide', function() { stopSending(); window.removeEventListener('message', receive); }, {once:true});
        return refresh().then(function() {
            return E('div', {}, [E('h2', {}, 'KAON Wi-Fi'), E('table', {'class':'table'}, [
                E('thead', {}, E('tr', {}, ['Interfész','Sáv','Aktuális SSID','Csatorna'].map(function(s){return E('th', {}, s);}))), body]),
                error, E('h3', {}, 'SSID módosítása'), E('p', {}, [E('label', {}, ['Sáv ', band]), ' ', E('label', {}, ['Új név ', name])]),
                button, note]);
        });
    },
    handleSaveApply: null, handleSave: null, handleReset: null
});
KAON_EOF

rollback=1
bb mount -o bind "$state/common.js" "$asset"
ownmount || die 'A RAM-csatolás ellenőrzése sikertelen.'
/bin/curl --noproxy '*' --max-time 6 -fsS 'http://192.168.1.20/assets/js/common.js' > "$state/served.js" &&
    grep -q 'KAON-LUCI-SSID-HANDOFF v1' "$state/served.js" || die 'A gyári webszerver másik példányból szolgálja ki a fájlt.'
bb rm -f "$state/served.js"
bb cp "$state/status.new" "$plugin.new" && bb chmod 644 "$plugin.new" && bb mv "$plugin.new" "$plugin"
restart_rpc || die 'Az OpenWrt rádiószolgáltatás nem indult el.'
ow /bin/ubus call kaon.wifi status > "$state/radios.json" || die 'A rádiók visszaolvasása sikertelen.'
for index in 0 1; do
    got=$(ow /usr/bin/jsonfilter -e "@.radios[$index].ssid" < "$state/radios.json")
    [ -n "$got" ] || die 'Az új nézethez mindkét aktív SSID szükséges.'
done
bb cp "$state/view.new" "$view.new" && bb chmod 644 "$view.new" && bb mv "$view.new" "$view"
bb touch "$state/installed"
rollback=0
cat "$state/radios.json"
echo 'SSID-szerkesztő: http://192.168.1.20:18080/cgi-bin/luci/admin/status/kaon-wifi'

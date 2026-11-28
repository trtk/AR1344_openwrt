#!/bin/sh
# Read the active boot volume. The dump supplies sizes and names; verify them on the device.
set -eu
fail() { echo "$*" >&2; exit 1; }
dev=$(awk '$4 == "\"filestruct_full.bin\"" { sub(/:$/, "", $1); print "/dev/" $1 }' /proc/mtd)
[ -c "$dev" ] || fail 'Nem található a filestruct_full.bin MTD.'
whole=$(sha256sum "$dev") || fail 'Az indítókötet nem olvasható.'
[ "${whole%% *}" = e934eb2590905e6ca108ce9462d2a0cc2cd21004741fa96c9cf662ed5c6efb52 ] || fail "Másik indítókötet: $whole"

# Read full pages in one operation. Trim only the two partial pages byte by byte.
slice() (
    start=$1; left=$2; page=$((start / 4096)); skip=$((start % 4096))
    if [ "$skip" -gt 0 ]; then
        take=$((4096 - skip))
        if [ "$take" -gt "$left" ]; then take=$left; fi
        dd if="$dev" bs=4096 skip="$page" count=1 2>/dev/null | dd bs=1 skip="$skip" count="$take" 2>/dev/null
        left=$((left - take)); page=$((page + 1))
    fi
    pages=$((left / 4096))
    if [ "$pages" -gt 0 ]; then
        dd if="$dev" bs=4096 skip="$page" count="$pages" 2>/dev/null
        page=$((page + pages))
    fi
    rest=$((left % 4096))
    if [ "$rest" -gt 0 ]; then
        dd if="$dev" bs=4096 skip="$page" count=1 2>/dev/null | dd bs=1 count="$rest" 2>/dev/null
    fi
)
# CRC and size in the gzip footer are little-endian. The Broadcom CRC is
# complemented relative to the gzip value and stored big-endian.
check_footer() {
    awk -v footer="$1" -v stored="$2" -v size="$3" '
    function decode(s, a,    alpha,i,d,buf,bits,n) {
        alpha="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        for (i=1;i<=length(s) && substr(s,i,1)!="=";i++) {
            d=index(alpha,substr(s,i,1))-1
            if (d<0) return -1
            buf=buf*64+d; bits+=6
            if (bits>=8) {
                bits-=8; a[++n]=int(buf/(2^bits)); buf=buf%(2^bits)
            }
        }
        return n
    }
    BEGIN {
        if (decode(footer,f)!=8 || decode(stored,c)!=4) exit 2
        if ((f[5]+256*(f[6]+256*(f[7]+256*f[8])))!=size) exit 2
        for (i=1;i<=4;i++) if (c[i]+f[5-i]!=255) exit 1
    }'
}
while read -r name offset length start end expected_name hdr header_crc expected; do
    # Verify the live record boundaries and the NUL-terminated record name.
    actual=$(slice "$offset" 12 | openssl base64 -A)
    [ "$actual" = "$hdr" ] || fail "$name: eltérő rekordszerkezet."
    name_size=$((start - offset - 16))
    actual_name=$(slice "$((offset + 16))" "$name_size" | openssl base64 -A)
    [ "$actual_name" = "$expected_name" ] || fail "$name: eltérő rekordnév."
    digest=$(slice "$start" "$length" | sha256sum)
    digest=${digest%% *}
    match=egyezik
    [ "$digest" = "$expected" ] || match=ELTÉR
    hc=$(slice "$((offset + 12))" 4 | openssl base64 -A)
    sc=$(slice "$end" 4 | openssl base64 -A)
    body_length=$((end - offset - 16))
    footer=$(slice "$((offset + 16))" "$body_length" | gzip -c | tail -c 8 | openssl base64 -A)
    crc=OK
    if check_footer "$footer" "$sc" "$body_length"; then :; else
        rc=$?
        [ "$rc" = 1 ] || fail "$name: hiányos CRC-adat vagy olvasási hiba."
        crc=ELTÉR
    fi
    [ "$hc" = "$header_crc" ] || crc=ELTÉR
    echo "$name: $match, CRC $crc"
    [ "$match" = egyezik ] || echo "  SHA-256: $digest"
done <<'RECORDS'
963178.dtb 0 5120 27 5147 OTYzMTc4LmR0YgA= AAAUGwAAABMAABQA jRT+qQ== a18db67c5bbcd231881b2d40ee4f86263dec991145254137481d863289e2a36c
963178REF1.dtb 5151 5482 5182 10664 OTYzMTc4UkVGMS5kdGIA AAAViQAAABcAABVq x0ng6A== 3a14f985aba9ee6fc00ae0dd568b05104913bdbcba2f796a01aa9ab801098700
cferam.000 10668 434128 10695 444823 Y2ZlcmFtLjAwMAA= AAaf6wAAABMABp/Q t5vqYA== e620bc059e63e8dfae41222fd53df57ecac54cfdb19ed03997f9de2b6470f37b
vmlinux.lz 444827 2177201 444854 2622055 dm1saW51eC5segA= ACE4zAAAABMAITix U9mlcw== 68956a24cfa46ba9fa358b1b5de9a8474c2e1202b9fd9294e6640524e414ff6f
image_ident 2622059 84 2622087 2622171 aW1hZ2VfaWRlbnQA AAAAcAAAABQAAABU je9e6g== 3a0e5cf85121a2495fc0e398ce1404e0ca004fe2fe009e7f00f0d81c44bdc482
image_version 2622175 20 2622205 2622225 aW1hZ2VfdmVyc2lvbgA= AAAAMgAAABYAAAAU cZdnmw== f4d33a6aed7528986343e2af2a9d0e56ba61befcf2d6811843312c586b6fa153
RECORDS

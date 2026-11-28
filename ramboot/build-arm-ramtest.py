#!/usr/bin/env python3
"""Build the KAON ARMv7 userspace boot test for QEMU virt."""
import argparse
import hashlib
import io
import stat
import struct
import subprocess
import tarfile
import zlib
from pathlib import Path

ROOTFS_SHA = 'd35df2c93137c37bcd18057dbc9f8862e4029182ed0d86f4683886ddcfe0aba4'
SLOT_SHA = 'f994eca485cdceb3b53ecb3947863895e277d8983782c40761c7e31e97b041ee'
# Single-bit corrections for five data nodes in this exact main-area NAND dump.
# Entries are slot-relative node offsets, node-relative byte offsets and bit positions.
BIT_ERRORS = {0x1441000:(2726,7), 0x14599a0:(989,4), 0x1828fb8:(1305,1),
              0x19b74c8:(1369,1), 0x1bbf0d0:(498,1)}
DONOR = {
    'etc/wlan/dhd/43684b0/rtecdc.bin': (1183, 2447206, 'c3def66187c2433fb3773f8eb0c3f8b24875c10bcbfe66c970a3225c5bf3c88d'),
    'lib/modules/4.1.52/extra/archer.ko': (1368, 222128, 'a21ea53ce2cffbd5b527ef4eb49d8988e51cb9a5427ad0fd94f1c2f0364fc7df'),
    'lib/modules/4.1.52/extra/bcm_enet.ko': (1372, 181668, 'adf06947436a735059856c1f3c5f3435699106994a1096403743b4b282dbe35d'),
    'lib/modules/4.1.52/extra/bcm_ingqos.ko': (1355, 38420, '67b56ebcca98e2681635596f2ff2f2e1fd1f2b62592539981a28b384a03d4645'),
    'lib/modules/4.1.52/extra/bcm_pcie_hcd.ko': (1357, 57168, '25db6c08a2aedd7a0e19ae2a6eb04490fc18a3e250a2d32b6c55e8cf64d600b7'),
    'lib/modules/4.1.52/extra/bcmlibs.ko': (1360, 29516, '844a2a0e875de3f3915aa70706d28b87ef082a19e0d82628b52907c22c3b767c'),
    'lib/modules/4.1.52/extra/bcmmcast.ko': (1371, 78200, '841c68e8513ee8f0bed513b8f858969e0ac2730296e7f20ab5aefd303b03593f'),
    'lib/modules/4.1.52/extra/bcmvlan.ko': (1369, 131572, '8454d40c320a495c764c77cd4799f34c41cc643eba5baa4944a805fc92432644'),
    'lib/modules/4.1.52/extra/chipinfo.ko': (1367, 4444, 'a3f28adec71239c921a7a6ea61234a9da6901dfad3acdd24343bf7971a3bd8fd'),
    'lib/modules/4.1.52/extra/cmdlist.ko': (1358, 95824, '1151b1de4a82ada22e9953934a1dccb8ed4327d93946ca7d4bbd52b513bd697f'),
    'lib/modules/4.1.52/extra/dhd.ko': (1370, 986108, '3782d98831f7bd9fd844d27396d0c2627b07bf0bcb57491de4d6978799806a86'),
    'lib/modules/4.1.52/extra/emf.ko': (1361, 23892, 'dbbcc8ed94c2cadcceb2180a731bf6d4d4f45c062e3900019f5db5d7cdd89c18'),
    'lib/modules/4.1.52/extra/hnd.ko': (1374, 413244, '5d66d2981ad4cc705e3e49cabd23b6554083afe67539c6662963e3f75ce3ffc8'),
    'lib/modules/4.1.52/extra/igs.ko': (1366, 31336, '51f1b523794825cbd847820101f083a07abc101aa7fa62e81e77febffbede17d'),
    'lib/modules/4.1.52/extra/pktflow.ko': (1365, 252840, '9e7c7dded04b9e91e5d4bd463756eb5d4aa3df0a3901abd17f46c6463e28ec25'),
    'lib/modules/4.1.52/extra/wl.ko': (1363, 7990040, '7e12a333a348be3154e56869138edf4daca0e9b184987223e20055b6dd20e7e2'),
    'lib/modules/4.1.52/extra/wlcsm.ko': (1356, 12176, '3eda416bb9d7e774d49e35b691462ce5575b3711c413392c71fcf1d64ec02475'),
    'lib/modules/4.1.52/kernel/drivers/net/bonding/bonding.ko': (1381, 149132, '2927e148125ebc201480090d81fe56b791e24887342cebe3fff5561789810320'),
    'lib/modules/4.1.52/kernel/net/wireless/cfg80211.ko': (1435, 243640, 'c63e2f86c0dde620ada83964dd18a8e2b76116238a03ad69ec88d376399dcefe'),
    'opt/kaon/ld-linux.so.3': (1498, 138508, 'c019efd3ed301f4d5b67f6cf119e165878a919cfc3c443877f6b862967934262'),
    'opt/kaon/libc.so.6': (1482, 1242964, 'ba92e7b4d99da8c0f92205dd3d017cc93999744366c7cc31744c96b50edc7970'),
    'opt/kaon/libpthread.so.0': (1488, 92700, 'af2998b3e9fbb9714863ea2235f42e3212772c9ee84dc3661dd927633c5ae9eb'),
    'opt/kaon/librt.so.1': (1299, 26564, '3d65b3ace32976591b4bca79e33c1617e9e83e36d334e52a769dedfb605eb601'),
    'opt/kaon/wl': (122, 1197628, 'cbfcfd4ff60dc6bd7ff04b58c38b3fde9529d029bb1bf16680afa4cffeb29d83'),
}
PROBE = b'''#!/bin/sh /etc/rc.common
START=99
start() {
    [ "$(tr -d '\\000' </proc/device-tree/model)" = linux,dummy-virt ] || return 0
    pid1=$(cat /proc/1/comm)
    echo "RAMTEST pid1=$pid1" >/dev/console
    . /etc/openwrt_release
    echo "RAMTEST release=$DISTRIB_RELEASE kernel=$(uname -r)" >/dev/console
    if [ -e /opt/kaon/wl ]; then
        /opt/kaon/ld-linux.so.3 --library-path /opt/kaon --list /opt/kaon/wl >/dev/null || return 1
        echo 'RAMTEST donor wl dynamic linking OK' >/dev/console
    fi
    ubus -t 5 call system board >/dev/null &&
        [ "$pid1" = procd ] && echo 'RAMTEST PASS: procd + ubus system.board' >/dev/console
}
'''

LAN_DONOR = {
    'opt/kaon/vlanctl': (842, 30424, '1e486e57da93d5b3c623c0a9a90dbae6d5f8e45cf6c0a21aabdcf198baa7ce8e'),
    'opt/kaon/libvlanctl.so': (1485, 34372, '7783329124c846b6c10d0f8caf913d424dc9a80e18defb17857b636bc103df43'),
}


def donor_files(nand, files=DONOR):
    with nand.open('rb') as src:
        src.seek(0x100000)
        slot = src.read(0x3080000)
    if hashlib.sha256(slot).hexdigest() != SLOT_SHA:
        raise ValueError('Expected the verified AR1344_REV06 first firmware slot without OOB')
    blocks = {ino: {} for ino, _, _ in files.values()}
    sizes = {}
    for off in range(0, len(slot), 0x20000):
        peb = slot[off:off + 0x20000]
        if peb[:4] != b'UBI#':
            continue
        vid, pos = struct.unpack_from('>II', peb, 16)
        if peb[vid:vid+4] != b'UBI!' or struct.unpack_from('>I', peb, vid+8)[0] != 0:
            continue
        while (start := peb.find(b'\x31\x18\x10\x06', pos)) >= 0:
            pos = start + 4
            if start + 48 > len(peb) or peb[start+20] not in (0, 1):
                continue
            ino, key = struct.unpack_from('<II', peb, start+24)
            if ino not in blocks:
                continue
            crc, seq, length = struct.unpack_from('<IQI', peb, start+4)
            node = bytearray(peb[start:start+length])
            if off+start in BIT_ERRORS:
                index, bit = BIT_ERRORS[off+start]
                node[index] ^= 1 << bit
            if len(node) != length or (zlib.crc32(node[8:]) ^ 0xffffffff) != crc:
                raise ValueError(f'Invalid UBIFS node for inode {ino}')
            if node[20] == 0:
                if ino not in sizes or seq > sizes[ino][0]:
                    sizes[ino] = (seq, struct.unpack_from('<Q', node, 48)[0])
                continue
            page = key & 0x1fffffff
            pages = blocks[ino]
            if page not in pages or seq > pages[page][0]:
                codec, = struct.unpack_from('<H', node, 44)
                if codec not in (0, 2):
                    raise ValueError(f'Unsupported compression for inode {ino}')
                pages[page] = seq, zlib.decompress(node[48:], -15) if codec else node[48:]
    for path, (ino, expected_size, expected_hash) in files.items():
        size = sizes[ino][1]
        data = bytearray(size)
        for page, (_, payload) in blocks[ino].items():
            data[page*4096:page*4096+len(payload)] = payload
        if size != expected_size or hashlib.sha256(data).hexdigest() != expected_hash:
            raise ValueError(f'Invalid vendor file: {path}')
        yield path, data

def archive(tgz, nand, management_lan=False):
    out = io.BytesIO()
    inode = 0
    def pad():
        out.write(bytes(-out.tell() % 4))
    def entry(name, mode, data=b'', major=0, minor=0):
        nonlocal inode
        inode += 1
        raw = name.encode() + b'\0'
        fields = (inode, mode, 0, 0, 1, 0, len(data), 0, 0, major, minor, len(raw), 0)
        out.write(b'070701' + ''.join(f'{v:08x}' for v in fields).encode() + raw)
        pad()
        out.write(data)
        pad()
    directories = set()
    with tarfile.open(fileobj=io.BytesIO(tgz), mode='r:gz') as tar:
        for f in tar:
            path = f.name.removeprefix('./')
            if path in ('', '.'):
                continue
            if f.isfile():
                entry(path, stat.S_IFREG | f.mode, tar.extractfile(f).read())
            elif f.isdir():
                directories.add(path)
                entry(path, stat.S_IFDIR | f.mode)
            elif f.issym():
                entry(path, stat.S_IFLNK | 0o777, f.linkname.encode())
            else:
                raise ValueError(f'Unexpected archive member {path}')
    if nand:
        files = {**DONOR, **LAN_DONOR} if management_lan else DONOR
        for path, data in donor_files(nand, files):
            for parent in reversed(Path(path).parents):
                directory = str(parent)
                if directory != '.' and directory not in directories:
                    entry(directory, stat.S_IFDIR | 0o755)
                    directories.add(directory)
            entry(path, stat.S_IFREG | (0o755 if path.startswith('opt/') else 0o644), data)
    if management_lan:
        profile = Path(__file__).with_name('management-lan.sh')
        entry('usr/share/kaon', stat.S_IFDIR | 0o755)
        for mode in ('network', 'rules'):
            data = subprocess.check_output(['sh', str(profile), mode])
            entry('usr/share/kaon/' + mode, stat.S_IFREG | 0o644, data)
    entry('dev/console', stat.S_IFCHR | 0o600, major=5, minor=1)
    entry('dev/null', stat.S_IFCHR | 0o666, major=1, minor=3)
    entry('init', stat.S_IFLNK | 0o777, b'/sbin/init')
    entry('etc/init.d/ramtest', stat.S_IFREG | 0o755, PROBE)
    entry('etc/rc.d/S99ramtest', stat.S_IFLNK | 0o777, b'../init.d/ramtest')
    entry('TRAILER!!!', 0)
    return out.getvalue()

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('rootfs', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--nand', type=Path)
    parser.add_argument('--management-lan', action='store_true',
                        help='include vlanctl and the staged KAON LAN profile in the test archive')
    args = parser.parse_args()
    if args.management_lan and not args.nand:
        parser.error('--management-lan requires --nand')
    tgz = args.rootfs.read_bytes()
    if hashlib.sha256(tgz).hexdigest() != ROOTFS_SHA:
        parser.error('Expected the official OpenWrt 24.10.2 armsr/armv7 rootfs archive')
    image = archive(tgz, args.nand, args.management_lan)
    with args.output.open('xb') as dest:
        dest.write(image)
    print(hashlib.sha256(image).hexdigest(), args.output)

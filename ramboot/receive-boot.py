#!/usr/bin/env python3
"""Receive the KAON's active filestruct_full.bin on a LAN PC and compare its records."""
import hashlib
import os
import secrets
import socket
import struct
import sys
import tempfile
import time
import zlib
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

ROUTER = '192.168.1.20'
PORT = 18081
SIZE = 2622233
LIVE_HASH = 'e934eb2590905e6ca108ce9462d2a0cc2cd21004741fa96c9cf662ed5c6efb52'
OUTPUT = Path('kaon-mtd11-live.bin')
# Raw first-slot record digests from the original NAND dump.
REFERENCE = {
    '963178.dtb': 'a18db67c5bbcd231881b2d40ee4f86263dec991145254137481d863289e2a36c',
    '963178REF1.dtb': '3a14f985aba9ee6fc00ae0dd568b05104913bdbcba2f796a01aa9ab801098700',
    'cferam.000': 'e620bc059e63e8dfae41222fd53df57ecac54cfdb19ed03997f9de2b6470f37b',
    'vmlinux.lz': '68956a24cfa46ba9fa358b1b5de9a8474c2e1202b9fd9294e6640524e414ff6f',
    'image_ident': '3a0e5cf85121a2495fc0e398ce1404e0ca004fe2fe009e7f00f0d81c44bdc482',
    'image_version': 'f4d33a6aed7528986343e2af2a9d0e56ba61befcf2d6811843312c586b6fa153',
}


def compare_records(blob):
    pos = 0
    result = []
    for expected, previous_sha in REFERENCE.items():
        size, offset, data_size, header_crc = struct.unpack_from('>IIII', blob, pos)
        end = pos + size
        begin = pos + 8 + offset
        if not pos + 16 < begin <= end <= len(blob) - 4 or begin + data_size != end:
            raise ValueError(f'Ismeretlen rekordhatár (0x{pos:x}).')
        if blob[pos+16:begin] != expected.encode() + b'\0':
            raise ValueError(f'Ismeretlen rekordnév (0x{pos:x}).')
        crc = lambda data: zlib.crc32(data) ^ 0xffffffff
        stored_crc, = struct.unpack_from('>I', blob, end)
        valid = crc(blob[pos:pos+12]) == header_crc and crc(blob[pos+16:end]) == stored_crc
        digest = hashlib.sha256(blob[begin:end]).hexdigest()
        result.append(f"{expected}: {'egyezik' if digest == previous_sha else 'eltér'}, CRC {'OK' if valid else 'ELTÉR'}")
        pos = end + 4
    if blob[pos:] != bytes(4):
        raise ValueError('Ismeretlen kötetzárás.')
    return result


def save_copy(blob):
    # Publish a complete file in one operation and never overwrite an existing capture.
    with tempfile.NamedTemporaryFile(dir=OUTPUT.parent) as tmp:
        tmp.write(blob)
        tmp.flush()
        os.fsync(tmp.fileno())
        os.link(tmp.name, OUTPUT)


def main():
    if OUTPUT.exists():
        if OUTPUT.stat().st_size != SIZE or hashlib.sha256(OUTPUT.read_bytes()).hexdigest() != LIVE_HASH:
            sys.exit(f'Már létezik egy másik fájl: {OUTPUT}. Válassz üres könyvtárat.')
        blob = OUTPUT.read_bytes()
    else:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as route:
            route.connect((ROUTER, PORT))
            address = route.getsockname()[0]
        path = '/boot/' + secrets.token_hex(12)

        class Receiver(BaseHTTPRequestHandler):
            def setup(self):
                super().setup()
                self.connection.settimeout(15)

            def do_POST(self):
                if self.client_address[0] != ROUTER or self.path != path:
                    self.send_error(403)
                    return
                if self.headers.get('Content-Length') != str(SIZE) or self.headers.get('Transfer-Encoding'):
                    self.send_error(400, 'Wrong content length')
                    return
                data = self.rfile.read(SIZE)
                if len(data) != SIZE or hashlib.sha256(data).hexdigest() != LIVE_HASH:
                    self.send_error(422, 'SHA-256 mismatch')
                    return
                save_copy(data)
                self.server.received = data
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'OK\n')

            def log_message(self, *args):
                pass

        with HTTPServer((address, PORT), Receiver) as server:
            server.timeout = 2
            server.received = None
            print('A KAON # shelljében futtasd ezt az egy sort:', flush=True)
            print(f"curl --noproxy '*' -fsS --max-time 45 -H 'Expect:' --data-binary @- http://{address}:{PORT}{path} < /dev/mtd11", flush=True)
            deadline = time.monotonic() + 180
            while server.received is None and time.monotonic() < deadline:
                server.handle_request()
            if server.received is None:
                sys.exit('Nem érkezett ellenőrzött fájl 3 percen belül.')
            blob = server.received
    print(f'{OUTPUT}: {len(blob)} bájt, SHA-256 {LIVE_HASH}')
    try:
        print('\n'.join(compare_records(blob)))
    except (ValueError, struct.error) as error:
        sys.exit(f'A hitelesített másolat elkészült. A rekordok elemzése megállt: {error}')


if __name__ == '__main__':
    main()

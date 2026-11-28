#!/usr/bin/env python3
"""Builds SSDT-PS2K-MicMute.aml without iasl. Equivalent ASL:

DefinitionBlock ("", "SSDT", 2, "TBTB", "PS2KMUTE", 0x00001000)
{
    External (_SB_.PC00.LPCB.PS2K, DeviceObj)
    Name (_SB.PC00.LPCB.PS2K.RMCF, Package ()
    {
        "Keyboard", Package ()
        {
            "Custom ADB Map", Package ()
            {
                Package () {},
                "e057=5a",      // Lenovo mic-mute key (F4) -> F20, handled by ThinkBook Toolbox
            },
        },
    })
}
"""
import struct, sys

def pkglen(n_body):
    # PkgLength counts itself; pick the smallest encoding that fits
    for extra in range(4):
        total = n_body + 1 + extra
        if extra == 0 and total < 0x40:
            return bytes([total])
        if extra > 0 and total < (1 << (4 + 8 * extra)):
            b = [(extra << 6) | (total & 0x0F)]
            v = total >> 4
            for _ in range(extra):
                b.append(v & 0xFF); v >>= 8
            return bytes(b)
    raise ValueError("too long")

def string(s): return b"\x0D" + s.encode() + b"\x00"
def package(*elems):
    body = bytes([len(elems)]) + b"".join(elems)
    return b"\x12" + pkglen(len(body)) + body

def namepath(*segs):
    assert all(len(s) == 4 for s in segs)
    return b"\\" + b"\x2F" + bytes([len(segs)]) + b"".join(s.encode() for s in segs)

pkg = package(
    string("Keyboard"),
    package(
        string("Custom ADB Map"),
        package(package(), string("e057=5a")),
    ),
)
body = b"\x08" + namepath("_SB_", "PC00", "LPCB", "PS2K", "RMCF") + pkg

header = bytearray(36)
header[0:4] = b"SSDT"
struct.pack_into("<I", header, 4, 36 + len(body))
header[8] = 2                       # revision
header[10:16] = b"TBTB\x00\x00"     # OEM ID
header[16:24] = b"PS2KMUTE"         # OEM table ID
struct.pack_into("<I", header, 24, 0x1000)
header[28:32] = b"INTL"
struct.pack_into("<I", header, 32, 0x20200925)
table = bytearray(header + body)
table[9] = (-sum(table)) & 0xFF     # checksum: all bytes sum to 0
assert sum(table) & 0xFF == 0
open(sys.argv[1] if len(sys.argv) > 1 else "SSDT-PS2K-MicMute.aml", "wb").write(table)
print(f"wrote {len(table)} bytes")

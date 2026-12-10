#!/usr/bin/env python3
"""极简 ADB 值解码器：dump 一个 .apk 的 ADB 块对象树，用于和真实包对比。"""
import sys, struct, zlib

T = {0x0: "SPECIAL", 0x1: "INT", 0x2: "INT32", 0x3: "INT64",
     0x8: "BLOB8", 0x9: "BLOB16", 0xA: "BLOB32",
     0xD: "ARRAY", 0xE: "OBJECT"}


def load(path):
    d = open(path, "rb").read()
    raw = zlib.decompressobj(-15).decompress(d[4:])
    assert raw[:4] == b"ADB.", raw[:4]
    size = struct.unpack_from("<I", raw, 8)[0] & 0x3FFFFFFF
    payload = raw[12:8 + size]
    return raw, payload


def decode(buf, tag, depth=0, maxdepth=6):
    ty = (tag >> 28) & 0xF
    val = tag & 0x0FFFFFFF
    if ty == 0x1:
        return val
    if ty == 0x2:
        return struct.unpack_from("<i", buf, val)[0]
    if ty == 0x3:
        return struct.unpack_from("<q", buf, val)[0]
    if ty == 0x8:
        n = buf[val]
        return buf[val + 1:val + 1 + n]
    if ty == 0x9:
        n = struct.unpack_from("<H", buf, val)[0]
        return buf[val + 2:val + 2 + n]
    if ty == 0xA:
        n = struct.unpack_from("<I", buf, val)[0]
        return buf[val + 4:val + 4 + n]
    if ty in (0xD, 0xE):
        cnt = struct.unpack_from("<I", buf, val)[0]
        out = []
        for i in range(cnt - 1):
            t = struct.unpack_from("<I", buf, val + 4 + i * 4)[0]
            out.append(decode(buf, t, depth + 1, maxdepth) if depth < maxdepth else hex(t))
        return out
    return f"<{T.get(ty, hex(ty))} {val:#x}>"


def dump(path):
    raw, payload = load(path)
    root_tag = struct.unpack_from("<I", payload, 4)[0]
    print(f"== {path}: raw={len(raw)} payload={len(payload)} root={root_tag:#010x}")
    print(f"   version={struct.unpack_from('<I', payload, 0)[0]}  rootoff={root_tag & 0x0FFFFFFF:#x}")
    tree = decode(payload, root_tag, 0, 1)
    for i, item in enumerate(tree):
        print(f"   [{i}] {item}")


if __name__ == "__main__":
    for p in sys.argv[1:]:
        dump(p)
        print()

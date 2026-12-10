#!/usr/bin/env python3
"""遍历 .apk(ADB v3) 块链，校验块长/对齐。用法: python check_apk_blocks.py <file.apk>"""
import sys, struct, zlib

TYPES = {0: "ADB", 1: "SIG", 2: "DATA"}


def walk(path):
    d = open(path, "rb").read()
    magic = d[:3]
    if magic != b"ADB":
        print("not an ADB file:", d[:8])
        return False
    flag = d[3:4]
    print(f"file={path} size={len(d)} magic={d[:4]!r}")
    body = d[4:]
    if flag == b"c":
        print("  compression=explicit", body[:2].hex())
        body = body[2:]
    if flag in (b"d", b"c"):
        raw = zlib.decompressobj(-15).decompress(body)
    elif flag == b".":
        raw = body
    else:
        print("  unknown compression flag", flag)
        return False
    print(f"  raw(解压后)={len(raw)}")
    assert raw[:4] == b"ADB.", raw[:4]
    schema = struct.unpack_from("<I", raw, 4)[0]
    print(f"  schema={schema:#010x} ({struct.pack('<I', schema)!r})")

    off = 8
    ok = True
    n = 0
    while off + 4 <= len(raw):
        v = struct.unpack_from("<I", raw, off)[0]
        btype = v >> 30
        size = v & 0x3FFFFFFF
        if size < 4 or off + size > len(raw):
            print(f"  !! off={off:#x} 非法块 type={btype} size={size}")
            ok = False
            break
        if n < 3 or btype != 2:
            extra = ""
            if btype == 0:
                ver = struct.unpack_from("<I", raw, off + 4)[0]
                root = struct.unpack_from("<I", raw, off + 8)[0]
                extra = f" version={ver} root={root:#010x}"
            print(f"  [{n}] off={off:#08x} type={TYPES.get(btype,btype)} size={size}{extra}")
        n += 1
        end = off + size
        r = end & 7
        if r:
            end += 8 - r
        if end > len(raw):
            print(f"  !! off={off:#x} size={size} 对齐后越过结尾")
            ok = False
            break
        off = end
    print(f"  块数={n} 结束偏移={off:#x} raw长度={len(raw):#x} 尾部余={len(raw)-off}")
    if off != len(raw):
        ok = False
    print("  结果:", "OK" if ok else "FAIL")
    return ok


if __name__ == "__main__":
    allok = True
    for p in sys.argv[1:]:
        allok &= walk(p)
        print()
    sys.exit(0 if allok else 1)

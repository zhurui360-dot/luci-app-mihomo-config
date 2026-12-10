#!/usr/bin/env python3
"""
adb_writer.py — 按 apk v3 (ADB) wire format 序列化，供 build-pkgs.py 打包 .apk

全部字段布局都是从一个真实可安装的 OpenWrt 25.12 包 (luci-lib-jsonc) 反解出来的，
不是猜的。apk 的 ADB 解码器是 schema 驱动的：某个对象多一个槽位就会整体解析失败，
所以下面的字段数必须严格一致。

容器:
  文件 = b"ADB" + 压缩标记 + body
        标记: '.' 不压缩 / 'd' 裸 deflate (无 gzip/zlib 头)
  body(解压后) = b"ADB." + schema(u32) + 块序列
  块 = u32 tag + payload
        tag 高 2 位类型 (0=ADB, 1=SIG, 2=DATA), 低 30 位 = size(含 tag 自身 4 字节)
        块结束后按绝对偏移向上对齐到 8 字节

值 tag: 高 4 位类型, 低 28 位立即值或偏移
  INT=0x1 INT32=0x2 INT64=0x3 BLOB8=0x8 BLOB16=0x9 BLOB32=0xa
  ARRAY=0xd OBJECT=0xe  SPECIAL(NULL)=0x0
对象: 在 offset 处 u32 count，其后 (count-1) 个 u32 槽位
blob: 在 offset 处先放长度 u8/u16/u32，紧跟数据
"""

import hashlib
import struct
import zlib

SCHEMA_PACKAGE = 0x676B6370   # "pckg"
ADB_VERSION = 0               # 块 payload 首个 u32

# 值类型
T_SPECIAL = 0x00000000
T_INT = 0x10000000
T_INT32 = 0x20000000
T_INT64 = 0x30000000
T_BLOB8 = 0x80000000
T_BLOB16 = 0x90000000
T_BLOB32 = 0xA0000000
T_ARRAY = 0xD0000000
T_OBJECT = 0xE0000000

# 块类型
B_ADB = 0
B_SIG = 1
B_DATA = 2

# scripts 对象的 7 个槽位（顺序取自真实包 adbdump 的字段名）
SCRIPT_SLOTS = ("trigger", "pre-install", "post-install", "pre-deinstall",
                "post-deinstall", "pre-upgrade", "post-upgrade")


class AdbWriter:
    """先写数据区，再回头填根 tag。"""

    def __init__(self):
        # payload: buf[0:4] = 格式版本(u32=0)，buf[4:8] = 根对象 tag
        self.buf = bytearray(8)
        self.root_tag_pos = 4

    def _align(self, n=4):
        while len(self.buf) % n:
            self.buf.append(0)

    def blob(self, data, prefer=None):
        if data is None:
            return None
        if isinstance(data, str):
            data = data.encode()
        n = len(data)
        self._align(4)
        off = len(self.buf)
        if prefer is None:
            prefer = T_BLOB8 if n <= 0xFF else (T_BLOB16 if n <= 0xFFFF else T_BLOB32)
        if prefer == T_BLOB8:
            self.buf += struct.pack("<B", n)
        elif prefer == T_BLOB16:
            self.buf += struct.pack("<H", n)
        else:
            self.buf += struct.pack("<I", n)
        self.buf += data
        return prefer | off

    def int_val(self, v, prefer=T_INT):
        if v is None:
            return None
        if prefer == T_INT and 0 <= v <= 0x0FFFFFFF:
            return T_INT | v
        self._align(4)
        off = len(self.buf)
        if prefer == T_INT64:
            self.buf += struct.pack("<Q", v)
            return T_INT64 | off
        self.buf += struct.pack("<I", v & 0xFFFFFFFF)
        return T_INT32 | off

    def array(self, tags, kind=T_ARRAY):
        tags = list(tags)
        self._align(4)
        off = len(self.buf)
        self.buf += struct.pack("<I", len(tags) + 1)   # count 含自身
        for t in tags:
            self.buf += struct.pack("<I", 0 if t is None else t)
        return kind | off

    def object(self, tags):
        return self.array(tags, T_OBJECT)

    def finish(self, schema=SCHEMA_PACKAGE, root_tag=None):
        if root_tag is None:
            raise ValueError("必须提供 root_tag")
        struct.pack_into("<I", self.buf, self.root_tag_pos, root_tag)
        struct.pack_into("<I", self.buf, 0, ADB_VERSION)
        return bytes(self.buf)


# ------------------------------------------------------------------ 组件构造

def build_acl(w, mode, user="root", group="root"):
    """acl 对象: 3 个槽位 (mode, user, group)。"""
    return w.object([w.int_val(mode), w.blob(user), w.blob(group)])


def build_file(w, name, size, mtime, mode, sha256_hex):
    """file 对象: 严格 5 个槽位 (name, acl, size, mtime, hash)。"""
    return w.object([
        w.blob(name),
        build_acl(w, mode),
        w.int_val(size),
        w.int_val(mtime, prefer=T_INT32 if mtime > 0x0FFFFFFF else T_INT),
        w.blob(bytes.fromhex(sha256_hex)),
    ])


def build_dir(w, name, file_specs, mode=0o755):
    """
    dir 对象: 2 个槽位 (name, acl)，有文件时追加第 3 个 (files)。
    根目录 name 为 NULL。
    """
    tags = [
        w.blob(name) if name else None,
        build_acl(w, mode),
    ]
    if file_specs:
        tags.append(w.object([build_file(w, *f) for f in file_specs]))
    return w.object(tags)


def build_named_list(w, names):
    """depends / provides 容器：每项是一个只有 name 的 1 槽对象。"""
    return w.object([w.object([w.blob(n)]) for n in names])


def build_pkginfo(w, name, version, arch, license_, origin, maintainer,
                  url, description, installed_size, depends, provides=()):
    """info 对象: 严格 16 个槽位。"""
    return w.object([
        w.blob(name),                                  # 0  name
        w.blob(version),                               # 1  version
        None,                                          # 2  hashes(身份哈希，留空)
        w.blob(description),                           # 3  description
        w.blob(arch),                                  # 4  arch
        w.blob(license_),                              # 5  license
        w.blob(origin),                                # 6  origin
        w.blob(maintainer),                            # 7  maintainer
        w.blob(url),                                   # 8  url
        None,                                          # 9  repo-commit
        None,                                          # 10 build-time
        w.int_val(installed_size),                     # 11 installed-size
        None,                                          # 12 file-size
        None,                                          # 13 provider-priority
        build_named_list(w, depends) if depends else None,   # 14 depends
        build_named_list(w, provides) if provides else None,  # 15 provides
    ])


def build_scripts(w, scripts=None):
    """scripts 对象: 严格 7 个槽位。"""
    scripts = scripts or {}
    return w.object([
        w.blob(scripts.get("trigger")),
        w.blob(scripts.get("pre-install")),
        w.blob(scripts.get("post-install")),
        w.blob(scripts.get("pre-deinstall")),
        w.blob(scripts.get("post-deinstall")),
        w.blob(scripts.get("pre-upgrade")),
        w.blob(scripts.get("post-upgrade")),
    ])


# ------------------------------------------------------------------ 打包

def write_package(path, *, name, version, arch, license_, origin, maintainer,
                  url, description, installed_size, depends, dirs,
                  provides=(), scripts=None, level=9):
    """
    dirs: list[(dirname, [(fname, bytes, mode, mtime)])]
          目录名不带前导斜杠；祖先目录会自动补齐，根 "" 永远排第一。
    """
    # 汇总目录（含所有祖先），根目录在最前，其余按字典序
    tree = {"": []}
    for dname, files in dirs:
        tree.setdefault(dname, []).extend(files)
        parts = dname.split("/") if dname else []
        for i in range(1, len(parts)):
            tree.setdefault("/".join(parts[:i]), [])
    order = [""] + sorted(k for k in tree if k)

    w = AdbWriter()
    info = build_pkginfo(w, name, version, arch, license_, origin, maintainer,
                         url, description, installed_size, depends, provides)

    dir_tags = []
    for dname in order:
        specs = [(fname, len(data), mtime, mode, hashlib.sha256(data).hexdigest())
                 for fname, data, mode, mtime in tree[dname]]
        dir_tags.append(build_dir(w, dname, specs))
    paths = w.object(dir_tags)

    root = w.object([info, paths, build_scripts(w, scripts)])

    payload = w.finish(root_tag=root)

    # ---- 容器 ----
    raw = bytearray(b"ADB." + struct.pack("<I", SCHEMA_PACKAGE))

    def emit_block(btype, body):
        size = 4 + len(body)                  # size 含 tag 自身
        raw.extend(struct.pack("<I", (btype << 30) | size))
        raw.extend(body)
        r = len(raw) & 7
        if r:
            raw.extend(b"\x00" * (8 - r))

    emit_block(B_ADB, payload)

    # DATA 块：u32 dir_idx(1 基) + u32 file_idx(1 基) + 文件内容
    for di, dname in enumerate(order, 1):
        for fi, (fname, data, mode, mtime) in enumerate(tree[dname], 1):
            if not data:
                continue
            emit_block(B_DATA, struct.pack("<II", di, fi) + data)

    comp = zlib.compressobj(level, zlib.DEFLATED, -15)
    packed = comp.compress(bytes(raw)) + comp.flush()

    with open(path, "wb") as f:
        f.write(b"ADBd" + packed)
    return path

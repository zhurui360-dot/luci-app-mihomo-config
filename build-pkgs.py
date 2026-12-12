#!/usr/bin/env python3
"""
build-pkgs.py — 为 luci-app-mihomo-config 生成 OpenWrt 的 .ipk 与 .apk 安装包

- .ipk : ar 归档 (debian-binary + control.tar.gz + data.tar.gz)，opkg 时代格式
- .apk : apk-tools v3 的 ADB 容器（OpenWrt 25.12+/iStoreOS apk 分支）

插件是纯 shell + JS，无编译产物，不需要交叉编译工具链，直接按格式封装。

用法:
    python build-pkgs.py                       # all 架构，两种包都出
    python build-pkgs.py --arch x86_64 --only apk
    python build-pkgs.py --out ./dist
"""

import argparse
import gzip
import hashlib
import io
import os
import re
import struct
import tarfile

from adb_writer import write_package

# ---------------------------------------------------------------- 包元数据

ROOT = os.path.dirname(os.path.abspath(__file__))


def makefile_var(name, default):
    """从 Makefile 读 PKG_VERSION / PKG_RELEASE。

    版本号只允许有一个真相源。以前这里和 Makefile 各写一份，
    改了 Makefile 忘了这行，dist/ 里就会出现两个不同数字的包。
    """
    path = os.path.join(ROOT, "Makefile")
    try:
        with open(path, encoding="utf-8") as f:
            src = f.read()
    except OSError:
        return default
    m = re.search(r"^%s\s*[:+?]?=\s*(\S+)" % re.escape(name), src, re.M)
    return m.group(1) if m else default


PKG_NAME = "luci-app-mihomo-config"
PKG_VERSION = makefile_var("PKG_VERSION", "0.0.000")
PKG_RELEASE = makefile_var("PKG_RELEASE", "1")
PKG_LICENSE = "MIT"
PKG_MAINTAINER = "zhurui360"
PKG_URL = "https://github.com/zhurui360-dot/luci-app-mihomo-config"
PKG_DESC = ("LuCI app: manage mihomo (Clash.Meta) config files, core binary and "
            "zashboard web panel. Hot reload, online core upgrade with ARM-aware "
            "arch detection, panel upgrade and rollback.")
PKG_DEPENDS = ["libc", "curl", "ca-bundle"]

# (设备绝对路径, 仓库内相对路径, 权限)
FILES = [
    ("/usr/bin/mihomo-config.sh", "files/usr/bin/mihomo-config.sh", 0o755),
    ("/usr/bin/mihomo-kernel.sh", "files/usr/bin/mihomo-kernel.sh", 0o755),
    ("/usr/bin/mihomo-dashboard.sh", "files/usr/bin/mihomo-dashboard.sh", 0o755),
    ("/etc/config/mihomo_config", "files/etc/config/mihomo_config", 0o644),
    ("/usr/libexec/rpcd/luci.mihomo_config", "files/usr/libexec/rpcd/luci.mihomo_config", 0o755),
    ("/usr/share/luci/menu.d/luci-app-mihomo-config.json",
     "files/usr/share/luci/menu.d/luci-app-mihomo-config.json", 0o644),
    ("/usr/share/rpcd/acl.d/luci-app-mihomo-config.json",
     "files/usr/share/rpcd/acl.d/luci-app-mihomo-config.json", 0o644),
    ("/www/luci-static/resources/view/mihomo_config.js",
     "htdocs/luci-static/resources/view/mihomo_config.js", 0o644),
]

CONFFILES = ["/etc/config/mihomo_config"]

POSTINST = """#!/bin/sh
[ -n "$IPKG_INSTROOT" ] && exit 0
/etc/init.d/rpcd restart >/dev/null 2>&1
rm -f /tmp/luci-indexcache.* 2>/dev/null
rm -rf /tmp/luci-modulecache/ 2>/dev/null

# 让浏览器重新加载前端资源。
#
# LuCI 给每个 view 的 URL 拼 ?v=<resource_version>，版本串来自 luci.js 的初始化：
#   document.querySelectorAll('script[src*="/luci.js"]')
#       .forEach(s => setenv.resource_version = <最后一个的 ?v=>)
# 是「最后一个赢」，不是第一个。
#
# iStoreOS 的页面上 luci.js 被加载了两次：
#   1) themes/argon/head.ut   -> luci.js?v=<luciversion>-argon-<argon/js-version>
#   2) template/header.ut     -> luci.js?v=<luciversion>-<pkgs_update_time>
# 第二次在后面，所以真正生效的是 pkgs_update_time，也就是 /lib/apk/db/installed
# （或 /usr/lib/opkg/status）的 mtime。
#
# 所以想强制浏览器重取 view JS，两条都得动：
#   - touch 包数据库 -> 改 pkgs_update_time
#   - 重写 js-version  -> 保险，主题分支将来若变成「第一个赢」也不至于失效
for _db in /lib/apk/db/installed /usr/lib/opkg/status; do
\t[ -f "$_db" ] && touch "$_db" 2>/dev/null
done
for _jv in /www/luci-static/*/js-version; do
\t[ -f "$_jv" ] && printf '%s' "$(date +%s)" > "$_jv" 2>/dev/null
done
exit 0
"""

PRERM = """#!/bin/sh
[ -n "$IPKG_INSTROOT" ] && exit 0
/etc/init.d/mihomo stop >/dev/null 2>&1
exit 0
"""

MTIME = 1700000000


def read_file(rel):
    path = os.path.join(ROOT, rel)
    if not os.path.exists(path):
        raise SystemExit(f"缺少文件: {rel}")
    with open(path, "rb") as f:
        return f.read()


def norm(name):
    return name.lstrip("/")


def gz(data, mtime=MTIME):
    out = io.BytesIO()
    with gzip.GzipFile(fileobj=out, mode="wb", compresslevel=9, mtime=mtime) as g:
        g.write(data)
    return out.getvalue()


def tar_bytes(members):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT) as tf:
        for arcname, data, mode in members:
            ti = tarfile.TarInfo(norm(arcname))
            ti.mtime = MTIME
            ti.uid = ti.gid = 0
            ti.uname = ti.gname = "root"
            ti.mode = mode
            if data is None:
                ti.type = tarfile.DIRTYPE
                ti.size = 0
                tf.addfile(ti)
            else:
                ti.type = tarfile.REGTYPE
                ti.size = len(data)
                tf.addfile(ti, io.BytesIO(data))
    return buf.getvalue()


def all_dirs(paths):
    out = []
    for p in paths:
        parts = norm(p).split("/")
        for i in range(1, len(parts)):
            d = "/".join(parts[:i])
            if d not in out:
                out.append(d)
    return out


# ---------------------------------------------------------------- ipk

def build_ipk(out_dir, arch):
    payload = [(dest, read_file(src), mode) for dest, src, mode in FILES]
    total = sum(len(d) for _, d, _ in payload)

    members = [(d, None, 0o755) for d in all_dirs([p[0] for p in payload])]
    members += [(norm(dest), data, mode) for dest, data, mode in payload]
    data_gz = gz(tar_bytes(members))

    ctrl = (
        f"Package: {PKG_NAME}\n"
        f"Version: {PKG_VERSION}-r{PKG_RELEASE}\n"
        f"Depends: {','.join(PKG_DEPENDS)}\n"
        f"Source: package/{PKG_NAME}\n"
        f"SourceName: {PKG_NAME}\n"
        f"License: {PKG_LICENSE}\n"
        f"Section: luci\n"
        f"Priority: optional\n"
        f"Maintainer: {PKG_MAINTAINER}\n"
        f"Architecture: {arch}\n"
        f"Installed-Size: {total}\n"
        f"Description: {PKG_DESC}\n"
    )
    ctrl_members = [
        (".", None, 0o755),
        ("control", ctrl.encode(), 0o644),
        ("conffiles", "".join(c + "\n" for c in CONFFILES).encode(), 0o644),
        ("postinst", POSTINST.encode(), 0o755),
        ("prerm", PRERM.encode(), 0o755),
    ]
    ctrl_gz = gz(tar_bytes(ctrl_members))

    def ar_entry(name, data):
        hdr = name.encode().ljust(16, b" ")
        hdr += str(MTIME).encode().ljust(12, b" ")
        hdr += b"0".ljust(6, b" ")
        hdr += b"0".ljust(6, b" ")
        hdr += b"100644".ljust(8, b" ")
        hdr += str(len(data)).encode().ljust(10, b" ")
        hdr += b"`\n"
        return hdr + data + (b"\n" if len(data) % 2 else b"")

    blob = b"!<arch>\n"
    blob += ar_entry("debian-binary", b"2.0\n")
    blob += ar_entry("control.tar.gz", ctrl_gz)
    blob += ar_entry("data.tar.gz", data_gz)

    path = os.path.join(out_dir, f"{PKG_NAME}_{PKG_VERSION}-r{PKG_RELEASE}_{arch}.ipk")
    with open(path, "wb") as f:
        f.write(blob)
    return path


# ---------------------------------------------------------------- apk

def build_apk(out_dir, arch):
    # apk v3 里「架构无关」叫 noarch；ipk/opkg 里叫 all
    arch = "noarch" if arch == "all" else arch

    # 按目录分组，目录名不带前导斜杠
    groups = {}
    order = []
    for dest, src, mode in FILES:
        d = os.path.dirname(norm(dest))
        if d not in groups:
            groups[d] = []
            order.append(d)
        groups[d].append((os.path.basename(norm(dest)), read_file(src), mode, MTIME))

    dirs = [(d, groups[d]) for d in order]
    total = sum(len(data) for _, files in dirs for _, data, _, _ in files)

    path = os.path.join(out_dir, f"{PKG_NAME}-{PKG_VERSION}-r{PKG_RELEASE}.apk")
    write_package(
        path,
        name=PKG_NAME,
        version=f"{PKG_VERSION}-r{PKG_RELEASE}",
        arch=arch,
        license_=PKG_LICENSE,
        origin=f"feeds/luci/applications/{PKG_NAME}",
        maintainer=PKG_MAINTAINER,
        url=PKG_URL,
        description=PKG_DESC,
        installed_size=total,
        depends=PKG_DEPENDS,
        provides=[f"{PKG_NAME}-any"],
        dirs=dirs,
        # apk 只在首次安装跑 post-install，升级跑的是 post-upgrade。
        # 两个都要给，否则从旧版升上来时脚本根本不执行。
        scripts={"post-install": POSTINST.encode(),
                 "post-upgrade": POSTINST.encode(),
                 "pre-deinstall": PRERM.encode()},
    )
    return path


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(ROOT, "dist"))
    ap.add_argument("--arch", action="append", help="all / x86_64 / aarch64_generic ...")
    ap.add_argument("--only", choices=["ipk", "apk", "both"], default="both")
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    arches = args.arch or ["all"]

    made = []
    for arch in arches:
        if args.only in ("ipk", "both"):
            made.append(build_ipk(args.out, arch))
        if args.only in ("apk", "both"):
            made.append(build_apk(args.out, arch))

    for p in made:
        with open(p, "rb") as f:
            data = f.read()
        print(f"{os.path.basename(p):<56} {len(data):>8}  {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()

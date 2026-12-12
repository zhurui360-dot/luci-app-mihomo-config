#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
用 GitHub REST API 建 Release 并上传安装包资产。

用法:
    GITHUB_TOKEN=ghp_xxx python tools/make_release.py
    GITHUB_TOKEN=ghp_xxx python tools/make_release.py --tag v0.0.001 --dry-run

token 需要:
    classic PAT   -> 勾 repo (公开仓库 public_repo 即可)
    fine-grained  -> 该仓库 Contents: Read and write

不传 --tag 时自动取 git describe --tags 的结果。
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys

try:
    import requests
except ImportError:
    sys.exit("缺 requests: pip install requests")

API = "https://api.github.com"


def sh(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def repo_info(cwd):
    url = sh("git", "remote", "get-url", "origin", cwd=cwd)
    # https://github.com/owner/repo.git  /  git@github.com:owner/repo.git
    s = url.rstrip("/")
    if s.endswith(".git"):
        s = s[:-4]
    if s.startswith("git@"):
        s = s.split(":", 1)[1]
    else:
        s = s.split("github.com/", 1)[1]
    owner, repo = s.split("/", 1)
    return owner, repo


def hdr(token):
    return {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "luci-app-mihomo-config-release",
    }


def get_release_by_tag(token, owner, repo, tag):
    r = requests.get(f"{API}/repos/{owner}/{repo}/releases/tags/{tag}",
                     headers=hdr(token), timeout=30)
    if r.status_code == 200:
        return r.json()
    if r.status_code == 404:
        return None
    sys.exit(f"查 release 失败 {r.status_code}: {r.text[:300]}")


def create_release(token, owner, repo, tag, name, body):
    payload = {
        "tag_name": tag,
        "name": name,
        "body": body,
        "draft": False,
        "prerelease": False,
    }
    r = requests.post(f"{API}/repos/{owner}/{repo}/releases",
                      headers=hdr(token), data=json.dumps(payload), timeout=30)
    if r.status_code not in (200, 201):
        sys.exit(f"建 release 失败 {r.status_code}: {r.text[:500]}")
    return r.json()


def upload_asset(token, upload_url, path):
    """upload_url 形如 https://uploads.github.com/.../assets{?name,label}"""
    base = upload_url.split("{", 1)[0]
    name = os.path.basename(path)
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        data = f.read()
    r = requests.post(base, params={"name": name}, headers={
        **hdr(token),
        "Content-Type": "application/octet-stream",
        "Content-Length": str(size),
    }, data=data, timeout=300)
    if r.status_code not in (200, 201):
        return None, f"{r.status_code}: {r.text[:300]}"
    j = r.json()
    return j, None


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tag", default=None)
    ap.add_argument("--name", default=None)
    ap.add_argument("--body-file", default=None)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--root", default=None, help="仓库根目录，默认脚本上一级")
    args = ap.parse_args()

    root = args.root or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if not token:
        sys.exit("没给 token。用 GITHUB_TOKEN=ghp_xxx 运行。")

    owner, repo = repo_info(root)
    # --abbrev=0 拿最近的 tag 名本身，避免 describe 输出 v1.0.0-3-gabcdef 这种后缀
    tag = args.tag or sh("git", "describe", "--tags", "--abbrev=0", cwd=root)
    name = args.name or tag

    dist = os.path.join(root, "dist")
    # dist 里会堆着历史版本，只传跟 tag 匹配的那两个，否则 Release 里混进旧包
    ver = tag.lstrip("vV")
    assets = []
    if os.path.isdir(dist):
        for fn in sorted(os.listdir(dist)):
            if not fn.endswith((".ipk", ".apk")):
                continue
            if ver and ver not in fn:
                continue
            assets.append(os.path.join(dist, fn))
        if not assets:  # tag 跟包名对不上时退回全量，至少别发空 Release
            assets = [os.path.join(dist, fn) for fn in sorted(os.listdir(dist))
                      if fn.endswith((".ipk", ".apk"))]
    if not assets:
        sys.exit(f"{dist} 下没有 .ipk/.apk，先跑 python build-pkgs.py --out dist")

    # 生成 body：默认列出资产 + sha256
    if args.body_file and os.path.isfile(args.body_file):
        body = open(args.body_file, encoding="utf-8").read()
    else:
        lines = [
            f"## {tag}",
            "",
            "### 安装包",
            "",
            "| 文件 | 大小 | sha256 |",
            "|---|---|---|",
        ]
        for p in assets:
            lines.append(f"| `{os.path.basename(p)}` | {os.path.getsize(p)} B | `{sha256(p)}` |")
        apk_asset = next((p for p in assets if p.endswith(".apk")), None)
        ipk_asset = next((p for p in assets if p.endswith(".ipk")), None)
        dl = f"https://github.com/{owner}/{repo}/releases/download/{tag}"

        lines += ["", "### 安装", ""]
        if apk_asset:
            lines += [
                "apk 系统（OpenWrt 24.10+ / iStoreOS apk 分支）：",
                "",
                "```sh",
                f"wget -O /tmp/a.apk {dl}/{os.path.basename(apk_asset)}",
                "apk add --allow-untrusted /tmp/a.apk",
                "```",
                "",
            ]
        if ipk_asset:
            lines += [
                "opkg 系统：",
                "",
                "```sh",
                f"wget -O /tmp/a.ipk {dl}/{os.path.basename(ipk_asset)}",
                "opkg install /tmp/a.ipk",
                "```",
                "",
            ]
        lines += [
            "> apk 没有 conffiles 保护，`apk del` 会连 `/etc/config/mihomo_config` 一起删。",
            "> 卸载前先备份；`/etc/mihomo/` 下的真实配置不在包内，不受影响。",
            "",
            "### 一键安装（自动装内核 + 面板）",
            "",
            "```sh",
            f"wget -O- https://raw.githubusercontent.com/{owner}/{repo}/main/quick-install.sh | sh",
            "```",
        ]
        body = "\n".join(lines)

    print(f"repo  = {owner}/{repo}")
    print(f"tag   = {tag}")
    print(f"assets:")
    for p in assets:
        print(f"  {os.path.basename(p)}  {os.path.getsize(p)} B  {sha256(p)[:16]}...")

    if args.dry_run:
        print("\n--- body ---")
        print(body)
        print("\n[dry-run] 不实际调用 API")
        return

    rel = get_release_by_tag(token, owner, repo, tag)
    if rel:
        print(f"\nrelease 已存在: {rel['html_url']}")
    else:
        rel = create_release(token, owner, repo, tag, name, body)
        print(f"\nrelease 已创建: {rel['html_url']}")

    existing = {a["name"]: a["id"] for a in rel.get("assets", [])}
    for p in assets:
        bn = os.path.basename(p)
        if bn in existing:
            print(f"  跳过 {bn}（已存在，id={existing[bn]}）")
            continue
        j, err = upload_asset(token, rel["upload_url"], p)
        if err:
            print(f"  失败 {bn}: {err}")
            continue
        print(f"  上传 {bn} -> {j['browser_download_url']}")

    print(f"\n完成: {rel['html_url']}")


if __name__ == "__main__":
    main()

#!/bin/sh
# mihomo-kernel.sh — mihomo 内核下载 / 升级 / 回滚
# 子命令:
#   info                      输出当前内核与架构信息(JSON)
#   check                     查询最新正式版 tag(JSON)
#   install <release|alpha>   按通道装最新版(release=正式版, alpha=测试版)
#   install <vX.Y.Z>          也可指定具体 tag
#   official <release|alpha>  同上(兼容旧写法)
#   mirror <ver> <url>        从自定义镜像地址下载(适用于路由器无法访问 GitHub)
#   local <path>              从本机已有文件安装(package 目录, 供离线设备使用)
#   rollback                  回滚到上一次 install 前的备份
#   list                      列出内核备份


BIN=/usr/libexec/mihomo
LINK=/usr/bin/mihomo
WORK=/etc/mihomo/kernel-downloads
BK=/etc/mihomo/kernel-backup
META=/etc/mihomo/kernel-backup/last-install
LOCK=/var/lock/mihomo-kernel.lock
PROXY="${MIHOMO_CFG_PROXY:-}"

# 只有真需要写盘时创建（info/list 这类只读子命令也要加载本脚本）
[ -d "$WORK" ] && [ -d "$BK" ] || mkdir -p "$WORK" "$BK"

GH_REPO=MetaCubeX/mihomo
# alpha(测试版) 是固定 tag 的滚动发布，资源名带 commit 短 sha
GH_ALPHA_TAG=Prerelease-Alpha

# 下载源: 官方在前, 镜像兜底(国内直连 GitHub release 经常挂)
# 可用 MIHOMO_CFG_GH_BASES="https://a https://b" 覆盖
# 全部按 "<base>/<owner>/<repo>/releases/..." 拼，所以 kkgithub 这种整站镜像也能直接塞进来
GH_DOWNLOAD_BASES="${MIHOMO_CFG_GH_BASES:-https://github.com https://ghfast.top/https://github.com https://gh-proxy.com/https://github.com https://ghproxy.net/https://github.com https://gh.llkk.cc/https://github.com https://github.moeyy.xyz/https://github.com https://hub.gitmirror.com/https://github.com https://kkgithub.com}"

# ---------- 工具 ----------

has() { command -v "$1" >/dev/null 2>&1; }

# 取文件字节数。busybox 的 `wc -c < file` 会把整个文件流式读完
# （62MB 内核要 1s+），stat 只是一次 lstat，纳秒级。
# 这是页面卡顿的主因之一，别换回 wc。
fsize() {
	[ -e "$1" ] || { echo 0; return 0; }
	stat -c %s "$1" 2>/dev/null || wc -c < "$1" 2>/dev/null | tr -d ' ' || echo 0
}

# ---------- GitHub 访问层：无代理 / 无 DNS 也能连 ----------
# 真实故障场景（实测）：路由器停掉 mihomo 后，/etc/config/dhcp 里还挂着
#   list server '127.0.0.1#1053'
# 也就是全 LAN 的 DNS 都被钉在 mihomo 自己的 DNS 上；内核一停，整网 DNS 变砖，
# curl 一律 "Could not resolve"，连镜像域名都解析不出来，换多少镜像都没用。
# 所以这里不信任系统解析，三级兜底：
#   1) 系统 DNS 能解析就直接走（最快，什么都不改）；
#   2) 解析不了 -> 问公共 DNS 要 IP，用 curl --resolve 钉住再请求；
#   3) 公共 DNS 也不通（纯离线/内网隔离）-> 用 github.com 内置 IP 列表硬撞。
PUB_DNS="${MIHOMO_CFG_PUB_DNS:-223.5.5.5 119.29.29.29 1.1.1.1 8.8.8.8}"

# GitHub 的下载会 302 到这些 CDN 域名，--resolve 要一起钉，
# 否则第一跳成功、跟随时又去查 DNS，照样断在中间。
GH_CDN_HOSTS="objects.githubusercontent.com codeload.github.com raw.githubusercontent.com github-releases.githubusercontent.com release-assets.githubusercontent.com api.github.com"

# github.com 直连 IP 兜底（常用段；证书按域名校验，钉 IP 不影响 TLS）
GH_FALLBACK_IPS="140.82.112.3 140.82.113.3 140.82.114.3 140.82.116.3 20.205.243.166"

GH_TIMEOUT="${MIHOMO_CFG_GH_TIMEOUT:-600}"
GH_BASE_CACHE=/tmp/.mihomo-ghbase

# 只取第一个 A 记录。busybox nslookup 的 Server 行是 "Address: 1.1.1.1:53"，
# 带端口，下面的正则只认纯 IPv4，顺手就把它滤掉了。
dns_lookup() {
	nslookup "$1" ${2:+"$2"} 2>/dev/null \
		| sed -n 's/^Address:[[:space:]]*//p' \
		| grep -E '^[0-9]+([.][0-9]+){3}$' \
		| head -1
}

# 先系统 DNS，再公共 DNS
host_ip() {
	_ip=$(dns_lookup "$1")
	[ -n "$_ip" ] && { echo "$_ip"; return 0; }
	for _d in $PUB_DNS; do
		_ip=$(dns_lookup "$1" "$_d")
		[ -n "$_ip" ] && { echo "$_ip"; return 0; }
	done
	return 1
}

# 从 curl 参数里挑出 URL 的 host
arg_host() {
	for _a in "$@"; do
		case "$_a" in
			http://*|https://*)
				echo "$_a" | sed -e 's#^[A-Za-z][A-Za-z0-9+.-]*://##' -e 's#/.*##' -e 's#:.*##'
				return 0 ;;
		esac
	done
	return 1
}

GH_MODE=get
curl_gh() { GH_MODE=get; _gh_curl "$@"; }

# HEAD 模式不跟 302（要读 Location），失败后恢复默认模式
curl_head() {
	GH_MODE=head
	_gh_curl "$@"
	_r=$?
	GH_MODE=get
	return $_r
}

_run_curl() {
	_ex="$1"; shift
	if [ "$GH_MODE" = head ]; then
		_fl="-sI --connect-timeout 5 --max-time 20"
	else
		_fl="-sSL --connect-timeout 5 --max-time $GH_TIMEOUT --retry 1"
	fi
	if [ -n "$PROXY" ]; then
		curl $_fl -x "$PROXY" $_ex "$@" 2>/dev/null
	else
		curl $_fl $_ex "$@" 2>/dev/null
	fi
}

_gh_curl() {
	# 1) 常规
	_run_curl "" "$@"
	[ $? -eq 0 ] && return 0

	_h=$(arg_host "$@")
	_rs=""
	for _x in $_h $GH_CDN_HOSTS; do
		_ip=$(host_ip "$_x") || continue
		_rs="$_rs --resolve $_x:443:$_ip --resolve $_x:80:$_ip"
	done

	# 2) 钉 IP 重发（同时解决 DNS 被污染 / 被墙）
	if [ -n "$_rs" ]; then
		_run_curl "$_rs" "$@"
		[ $? -eq 0 ] && return 0
	fi

	# 3) github.com 内置 IP，公共 DNS 也挂的时候用
	if [ "$_h" = "github.com" ]; then
		for _ip in $GH_FALLBACK_IPS; do
			_run_curl "--resolve github.com:443:$_ip --resolve github.com:80:$_ip" "$@"
			[ $? -eq 0 ] && return 0
		done
	fi
	return 1
}

# 最近一次成功的下载源排最前，省得每次从第一个开始白等
gh_bases() {
	_lb=$(cat "$GH_BASE_CACHE" 2>/dev/null)
	[ -n "$_lb" ] && printf '%s ' "$_lb"
	for _b in $GH_DOWNLOAD_BASES; do
		[ "$_b" = "$_lb" ] && continue
		printf '%s ' "$_b"
	done
}

gh_base_hit() { printf '%s' "$1" > "$GH_BASE_CACHE" 2>/dev/null; }

# 设备架构识别，按可信度依次尝试：
#   1. /etc/openwrt_release 的 DISTRIB_ARCH —— 最准。iStoreOS / OpenWrt 都会写，
#      形如 x86_64 / aarch64_generic / arm_cortex-a7_neon-vfpv4 / mipsel_24kc
#   2. opkg print-architecture 的第一条 arch —— 部分精简版固件没有 openwrt_release，
#      但装了 opkg 就有。注意官方 iStoreOS x86 上这条可能输出空（实测），所以放第二位
#   3. /tmp/sysinfo/board_name 关键词 —— 有些固件只写板名
#   4. uname -m —— 最后兜底，信息最少（分不出 armv6 / armv7 / aarch64 的浮点变体）
detect_arch() {
	# 1) openwrt_release
	if [ -f /etc/openwrt_release ]; then
		a=$(sed -n "s/^DISTRIB_ARCH=['\"]\{0,1\}\([^'\"]*\)['\"]\{0,1\}$/\1/p" \
			/etc/openwrt_release 2>/dev/null | head -1)
		[ -n "$a" ] && { echo "$a"; return; }
	fi

	# 2) opkg
	if command -v opkg >/dev/null 2>&1; then
		a=$(opkg print-architecture 2>/dev/null | awk '$1=="arch"{print $2; exit}')
		[ -n "$a" ] && { echo "$a"; return; }
	fi

	# 3) 板名 / 内核 release 里的机器串
	probe="$(cat /tmp/sysinfo/board_name 2>/dev/null) $(cat /tmp/sysinfo/model 2>/dev/null) $(uname -r 2>/dev/null)"
	case "$probe" in
		*mvebu*)   echo "arm_cortex-a9"; return ;;
		*bcm27*)   echo "arm_cortex-a7"; return ;;
		*ipq806x*) echo "arm_cortex-a15"; return ;;
		*ipq807x*|*ipq60*) echo "aarch64_cortex-a53"; return ;;
		*mediatek*|*mt76*) echo "aarch64_cortex-a53"; return ;;
		*rockchip*|*rk33*) echo "aarch64_generic"; return ;;
		*sunxi*)   echo "arm_cortex-a7"; return ;;
	esac

	# 4) uname -m
	m=$(uname -m)
	case "$m" in
		x86_64|amd64)        echo "x86_64" ;;
		i386|i486|i586|i686) echo "i386" ;;
		aarch64|arm64)       echo "aarch64_generic" ;;
		armv8*)              echo "aarch64_generic" ;;
		armv7*)              echo "arm_cortex-a7" ;;
		armv6*)              echo "arm_arm1176jzf-s_vfp" ;;
		armv5*)              echo "arm_xscale" ;;
		mips64*)             echo "mips64_24kc" ;;
		mips*)               echo "mips_24kc" ;;
		*)                   echo "$m" ;;
	esac
}

# 运行时真正兜底：上面识别出来的 arch 串并不保证 mihomo 有对应归档
# （例如某些 arm_cortex-a5 / arm_920t 老内核，MetaCubeX 根本不发），
# 这时看 CPU 的浮点能力来决定 armv6 / armv7 还是软浮点版本。
armfp_class() {
	# 输出: hard | soft | none
	if [ -d /proc/device-tree ] || [ -f /proc/cpuinfo ]; then
		if grep -qE '^Features.*(vfpv3|vfpv4|neon)' /proc/cpuinfo 2>/dev/null; then
			echo hard; return
		fi
		if grep -qE '^Features.*vfp' /proc/cpuinfo 2>/dev/null; then
			echo hard; return
		fi
	fi
	# musl 的 loader 名字直接暴露 ABI：ld-musl-armhf.so.1 = 硬浮点，ld-musl-arm.so.1 = 软浮点
	if ls /lib/ld-musl-armhf.so.1 >/dev/null 2>&1; then echo hard; return; fi
	if ls /lib/ld-musl-arm.so.1 >/dev/null 2>&1; then echo soft; return; fi
	# glibc 系
	if ls /lib/ld-linux-armhf.so.3 >/dev/null 2>&1; then echo hard; return; fi
	echo none
}

# openwrt arch -> mihomo release 归档名后缀(不含版本/扩展名)
# 优先级列表，按顺序找第一个在下游真实存在的。
#
# ARM 注意：MetaCubeX 只发 linux-arm64 / linux-armv7 / linux-armv6 / linux-armv5。
#   - aarch64 一律 linux-arm64（这个没有浮点变体，arm64 ABI 强制硬浮点）
#   - armv7 全系 linux-armv7（v7 的 NEON 是可选，但 mihomo 的 armv7 包是硬浮点构建，
#     软浮点设备只能退 armv6 —— armv6 包是静态软浮点，能跑但慢）
#   - armv6 / arm1176 / arm11xx 老芯 -> linux-armv6，再退 linux-armv5
asset_candidates() {
	# 先看实际 CPU 能力，覆盖 arch 串里的不完全信息
	fp=""
	case "$1" in
		arm*|aarch64*) fp=$(armfp_class) ;;
	esac

	case "$1" in
		x86_64)
			echo "linux-amd64-v1 linux-amd64-v2 linux-amd64-compatible linux-amd64" ;;
		i386|i486|i586|i686)
			echo "linux-386" ;;

		# ---- ARM64 ----
		aarch64*|arm64*|armv8*)
			echo "linux-arm64" ;;

		# ---- ARMv6 / ARMv5 老平台 ----
		arm_arm1176*|arm_arm11*|arm_bcm2708*|arm_bcm2835*|arm_armv6*|\
		arm_arm926ejs*|arm_xscale*|arm_armv5*|arm_920t*|arm_926t*|arm_armeb*)
			echo "linux-armv6 linux-armv5"
			;;

		# ---- ARMv7 ----
		arm_cortex-a53*|arm_cortex-a55*|arm_cortex-a72*|arm_cortex-a73*|\
		arm_cortex-a76*|arm_cortex-a78*|arm_neon_quad)
			# 64 位核跑 32 位系统（如 rk3328 32 位固件），按 armv7 走
			echo "linux-armv7 linux-armv6" ;;

		arm_cortex-a5*|arm_cortex-a7*|arm_cortex-a8*|arm_cortex-a9*|\
		arm_cortex-a12*|arm_cortex-a15*|arm_cortex-a17*|arm_mpcore*|\
		arm_v7*|arm_armv7*)
			# armv7 但 CPU 无 VFP 的少数魔改固件，只能跑软浮点 armv6 包
			if [ "$fp" = "soft" ]; then
				echo "linux-armv6 linux-armv7 linux-armv5"
			else
				echo "linux-armv7 linux-armv6"
			fi
			;;

		# 其它 arm_* 一律按 32 位 ARM 处理：软浮点退 armv6，硬浮点走 armv7
		arm_*)
			if [ "$fp" = "soft" ]; then
				echo "linux-armv6 linux-armv5 linux-armv7"
			else
				echo "linux-armv7 linux-armv6"
			fi
			;;

		# ---- MIPS ----
		mipsel_24kc|mipsel_24kec|mipsel_1004kc|mipsel_mips32)
			echo "linux-mipsle-softfloat linux-mipsle-hardfloat" ;;
		mipsel_74kc|mipsel_*) echo "linux-mipsle-softfloat linux-mipsle-hardfloat" ;;
		mips64el_*)           echo "linux-mips64le" ;;
		mips_24kc|mips_*)     echo "linux-mips-softfloat linux-mips-hardfloat" ;;
		mips64_*)             echo "linux-mips64" ;;

		riscv64*)     echo "linux-riscv64" ;;
		loongarch64*) echo "linux-loong64-abi1 linux-loong64-abi2" ;;

		*) echo "" ;;
	esac
}

# 人类可读的设备描述（install 日志和 install.sh 都用来报一句「我认成什么了」）
describe_arch() {
	case "$1" in
		x86_64) echo "x86_64 (amd64)" ;;
		i386*)  echo "x86 32-bit (i386)" ;;
		aarch64*) echo "ARM64 (aarch64)" ;;
		arm_cortex-a76*|arm_cortex-a78*) echo "ARMv8 32-bit userspace (armv7)" ;;
		arm_cortex-a53*|arm_cortex-a55*) echo "ARMv7 (Cortex-A5x, 32-bit userspace)" ;;
		arm_cortex-a15*|arm_cortex-a17*) echo "ARMv7 (Cortex-A15/A17)" ;;
		arm_cortex-a7*|arm_cortex-a8*|arm_cortex-a9*) echo "ARMv7 (Cortex-A7/A8/A9)" ;;
		arm_cortex-a5*) echo "ARMv7-MP / Cortex-A5 (armv7)" ;;
		arm_arm1176*|arm_arm11*) echo "ARMv6 (ARM1176/ARM11)" ;;
		arm_armv6*) echo "ARMv6" ;;
		arm_armv5*|arm_arm926*|arm_xscale*|arm_920t*|arm_926t*) echo "ARMv5 (老平台)" ;;
		arm_armeb*) echo "ARM big-endian" ;;
		arm_*) echo "ARM 32-bit ($1)" ;;
		mipsel_24kc*) echo "MIPSel 24Kc" ;;
		mipsel*) echo "MIPSel ($1)" ;;
		mips_*) echo "MIPS BE ($1)" ;;
		mips64el*) echo "MIPS64el" ;;
		mips64*) echo "MIPS64 BE" ;;
		riscv64*) echo "RISC-V 64" ;;
		loongarch64*) echo "LoongArch 64" ;;
		*) echo "$1" ;;
	esac
}

local_ver_from() {
	[ -x "$1" ] || return 0
	"$1" -v 2>/dev/null | head -1
}

local_ver() {
	[ -x "$BIN" ] || return 0
	"$BIN" -v 2>/dev/null | head -1
}

# 取最新正式版 tag。
# 为什么不用 api.github.com：匿名 API 只有 60 次/小时，点几下「检查最新版」就
# 403 rate limit 了（实测就这么被打满的），而且镜像转发的还是同一个受限出口。
# 改成读 releases/latest 的 302 Location，纯网页跳转，不消耗任何 API 配额。
gh_latest_tag() {
	repo="${1:-$GH_REPO}"
	round=1
	# 两轮重试：首次装插件时刚拉起 curl，DNS/TLS 偶发失败会让内核整装白跑
	while [ "$round" -le 2 ]; do
		for base in $(gh_bases); do
			tag=$(curl_head -o /dev/null -w '%{redirect_url}' \
				"${base}/${repo}/releases/latest" 2>/dev/null \
				| sed -n 's#.*/releases/tag/##p' | head -1)
			[ -n "$tag" ] && { gh_base_hit "$base"; echo "$tag"; return 0; }
		done
		round=$((round + 1))
		[ "$round" -le 2 ] && sleep 1
	done
	return 1
}

# 列出某个 tag 下的资源名（一行一个）。
# 走 releases/expanded_assets/<tag> 这个 HTML 片段，同样不碰 API。
gh_assets_of() {
	repo="$1"; tag="$2"
	for base in $(gh_bases); do
		html=$(curl_gh --connect-timeout 5 --max-time 60 \
			"${base}/${repo}/releases/expanded_assets/${tag}" 2>/dev/null)
		[ -n "$html" ] || continue
		gh_base_hit "$base"
		printf '%s' "$html" \
			| tr '<' '\n' \
			| sed -n 's#.*releases/download/[^/]*/\([^"/?]*\)".*#\1#p' \
			| sed '/^$/d' | sort -u
		return 0
	done
	return 1
}

# 快速识别二进制身份用 md5 的前 8 位。
# 62MB 内核算一次 ~0.5s，页面每次刷新都要算就太亏了。
# 用 路径+size+mtime 做 key 缓存到 /tmp，文件没变就直接命中。
MD5CACHE=/tmp/.mihomo-md5cache
bin_md5s() {
	[ -f "$1" ] || return 0
	_cs=$(fsize "$1")
	_cm=$(stat -c %Y "$1" 2>/dev/null || echo 0)
	_ck="$1|$_cs|$_cm"

	if [ -f "$MD5CACHE" ]; then
		_hit=$(grep -F -- "$_ck|" "$MD5CACHE" 2>/dev/null | tail -1 | sed 's/.*|//')
		[ -n "$_hit" ] && { echo "$_hit"; return 0; }
	fi

	_v=$(md5sum "$1" 2>/dev/null | cut -c1-8)
	[ -n "$_v" ] && printf '%s|%s\n' "$_ck" "$_v" >> "$MD5CACHE" 2>/dev/null
	# 缓存超 200 行就重写，防止长期累积
	if [ -f "$MD5CACHE" ] && [ "$(wc -l < "$MD5CACHE" 2>/dev/null || echo 0)" -gt 200 ]; then
		tail -50 "$MD5CACHE" > "$MD5CACHE.tmp" 2>/dev/null && mv "$MD5CACHE.tmp" "$MD5CACHE"
	fi
	echo "$_v"
}

meta_get() {
	[ -f "$META" ] || return 0
	sed -n "s/^$1://p" "$META"
}

usage() {
	cat <<EOF2
usage: mihomo-kernel.sh <info|check|install [release|alpha]|mirror|local|rollback|list> [...]
EOF2
}

# ---------- info ----------

cmd_info() {
	arch=$(detect_arch)
	ver=""; path=""; size="0"
	if [ -x "$BIN" ]; then
		path=$BIN
	elif [ -x /usr/bin/mihomo ]; then
		path=/usr/bin/mihomo
	fi
	# 版本号优先读 META（install 时写过），避免每次 exec 62MB 二进制。
	# META 里没有才真的跑一次 -v。
	if [ -n "$path" ]; then
		if [ "$path" = "$BIN" ]; then
			_mv=$(meta_get ver)
			[ -n "$_mv" ] && ver="Mihomo Meta $_mv"
		fi
		[ -z "$ver" ] && ver=$("$path" -v 2>/dev/null | head -1)
	fi
	[ -n "$path" ] && size=$(fsize "$path")

	# 手写 JSON，避免依赖 jshn 的两套初始化套路
	printf '{'
	printf '"arch":"%s",' "$(echo "$arch" | sed 's/"/\\"/g')"
	printf '"arch_desc":"%s",' "$(describe_arch "$arch" | sed 's/"/\\"/g')"
	printf '"machine":"%s",' "$(uname -m)"
	printf '"version":"%s",' "$(echo "$ver" | sed 's/"/\\"/g')"
	printf '"path":"%s",' "$path"
	printf '"size":"%s",' "${size:-0}"
	printf '"candidates":"%s",' "$(asset_candidates "$arch")"
	printf '"md5_running":"%s",' "$(meta_get md5)"
	printf '"md5_running_ver":"%s",' "$(meta_get ver)"
	printf '"md5_file":"%s",' "$( [ -n "$path" ] && bin_md5s "$path" )"
	printf '"backup":'
	# 名字里带 20261210-143252 这种时间戳，字典序最大 = 最新，直接比字符串
	last_bk=""
	for _b in "$BK"/mihomo-*; do
		[ -f "$_b" ] || continue
		_bn=${_b##*/}
		[ "$_bn" \> "$last_bk" ] && last_bk=$_bn
	done
	printf '"%s"' "$(echo "$last_bk" | sed 's/"/\\"/g')"
	printf '}'
}

# ---------- check ----------

cmd_check() {
	arch=$(detect_arch)
	tag=$(gh_latest_tag)
	if [ -z "$tag" ]; then
		# 把 DNS 状态直接说出来：绝大多数「连不上 GitHub」其实是 dnsmasq 上游
		# 还钉在 127.0.0.1#1053，而 mihomo 已经停了
		if [ -n "$(dns_lookup github.com)" ]; then
			_why="GitHub 与全部镜像均不可达（DNS 正常，可能是链路被墙）"
		else
			_why="系统 DNS 已失效（dnsmasq 上游仍指向 127.0.0.1#1053？），公共 DNS 与镜像也不通"
		fi
		printf '{"ok":false,"error":"取不到最新正式版 tag：%s。可改用本地上传安装。"}\n' "$_why"
		exit 0
	fi
	avail=""
	for c in $(asset_candidates "$arch"); do
		avail="$avail mihomo-${c}-${tag}.gz"
	done
	printf '{"ok":true,"tag":"%s","arch":"%s","arch_desc":"%s","assets":"%s","latest_url":"https://github.com/%s/releases/latest","channels":"release alpha"}\n' \
		"$(echo "$tag" | sed 's/"/\\"/g')" \
		"$(echo "$arch" | sed 's/"/\\"/g')" \
		"$(describe_arch "$arch" | sed 's/"/\\"/g')" \
		"$(echo "$avail" | sed 's/^ //; s/"/\\"/g')" \
		"$GH_REPO"
}

# ---------- install helpers ----------

backup_current() {
	[ -x "$BIN" ] || return 0
	ts=$(date +%Y%m%d-%H%M%S)
	v=$(local_ver | awk '{print $3}')
	# 内容级去重：内核 59MB 一份，反复点「装最新版」但已经是最新版时，
	# 每点一次就白吃 59MB overlay。已有 md5 相同的备份就直接复用，不再落盘。
	cmd5=$(md5sum "$BIN" 2>/dev/null | cut -d' ' -f1)
	csize=$(fsize "$BIN")
	if [ -n "$cmd5" ]; then
		for f in "$BK"/mihomo-"${v:-unknown}"-*; do
			[ -f "$f" ] || continue
			[ "$(fsize "$f")" = "$csize" ] || continue
			[ "$(md5sum "$f" 2>/dev/null | cut -d' ' -f1)" = "$cmd5" ] || continue
			echo "$f"
			return 0
		done
	fi
	bk="$BK/mihomo-${v:-unknown}-$ts"
	cp -f "$BIN" "$bk" || { echo "ERROR: 备份当前内核失败"; return 1; }
	echo "backup $bk" >> "$BK/index.log"
	# 只留最近 3 份。59MB/份，不裁剪迟早把 overlay 吃干净。
	n=0
	for f in $(ls -1 "$BK"/mihomo-* 2>/dev/null | sort); do n=$((n + 1)); done
	if [ "$n" -gt 3 ]; then
		drop=$((n - 3))
		for f in $(ls -1 "$BK"/mihomo-* 2>/dev/null | sort); do
			[ "$drop" -le 0 ] && break
			rm -f "$f" 2>/dev/null || true
			drop=$((drop - 1))
		done
	fi
	echo "$bk"
}

install_file() {
	# install_file <path-to-uncompressed-binary> <new-version-string> [source]
	src="$1"; newver="$2"; source="${3:-}"
	[ -f "$src" ] || { echo "ERROR: 文件不存在"; return 1; }

	md5s=$(bin_md5s "$src")

	# 装之前先验货：拷到 /tmp 下一个名字不带 mihomo 的临时文件跑 -v。
	# 名字必须干净 —— ash 遇到 ENOEXEC 会退化成用 sh 去解释该文件，
	# 报错信息里带着脚本路径；若路径含 "mihomo"，光靠 *mihomo* 匹配就会被骗过去。
	chk="/tmp/.kchk.$$"
	if cp -f "$src" "$chk" 2>/dev/null; then
		chmod 0755 "$chk" 2>/dev/null
		vout=$(timeout 10 "$chk" -v 2>/dev/null | head -2)
		rm -f "$chk"
	else
		vout=""
	fi
	if ! printf '%s\n' "$vout" | grep -qE '(Mihomo|Clash)[[:space:]]+(Meta|Alpha|Premium|R)'; then
		rm -f "$chk"
		echo "ERROR: 这不是有效的 mihomo 内核，已拒绝安装（当前内核未改动）"
		[ -n "$vout" ] && echo "程序输出: $vout"
		return 1
	fi

	# 先落临时名再原子 mv，避免进程读到半截文件
	tmp="$BIN.new.$$"
	cp -f "$src" "$tmp" || { rm -f "$tmp"; echo "ERROR: 拷贝失败"; return 1; }
	chmod 0755 "$tmp"

	bk=$(backup_current) || return 1
	[ -n "$bk" ] && echo "已备份旧内核: $bk"

	# 目标路径可能就是 /usr/bin/mihomo(符号链接)，优先恢复出真实路径
	real_bin="$BIN"
	mv -f "$tmp" "$real_bin" || { rm -f "$tmp"; echo "ERROR: 替换失败(内核文件可能只读, 先卸载只读挂载?)"; return 1; }

	# 重建软链
	if [ "$real_bin" != "$LINK" ]; then
		ln -sfn "$real_bin" "$LINK" 2>/dev/null || true
	fi

	{
		echo "ver:$newver"
		echo "size:$(fsize "$real_bin")"
		echo "md5:$md5s"
		echo "sha256:$(sha256sum "$real_bin" | awk '{print $1}')"
		echo "time:$(date '+%Y-%m-%d %H:%M:%S')"
		echo "source:$source"
	} > "$META"

	echo "内核安装完成: $newver"
	echo "md5(8): $md5s"
}

# 延迟重启：当前 shell 可能还在执行被替换文件的页映射，直接 restart 容易
# 触发映射重置。这里 fork + sleep 2 脱钩，脚本先退出、再由子进程重启服务。
delayed_restart() {
	if [ "${MIHOMO_CFG_NO_RESTART:-0}" = "1" ]; then
		echo "跳过重启 (MIHOMO_CFG_NO_RESTART=1)"
		return 0
	fi
	( sleep 2; /etc/init.d/mihomo restart >/tmp/.mihomo_kernel_restart.log 2>&1
	  echo "restart rc=$? $(date +%H:%M:%S)" >> /tmp/.mihomo_kernel_restart.log ) </dev/null >/dev/null 2>&1 &
	echo "已在后台安排重启 mihomo (2s)"
}

cmd_official() {
	channel="${1:-release}"
	arch=$(detect_arch)

	# 只区分两个通道：release(正式版) / alpha(测试版)；
	# 传 vX.Y.Z 这种也认，直接按该 tag 装（命令行方便，界面不暴露）
	case "$channel" in
		release|latest|auto|"")
			channel=release
			tag=$(gh_latest_tag) || tag=""
			[ -n "$tag" ] || { echo "ERROR: 取不到最新正式版 tag（GitHub 不可达）"; exit 1; }
			;;
		alpha|beta|prerelease)
			channel=alpha
			tag="$GH_ALPHA_TAG"
			;;
		*)
			channel=custom
			tag="$channel"
			;;
	esac

	echo "通道: $channel"
	echo "目标版本: $tag"
	echo "设备架构: $arch  ($(describe_arch "$arch"))"
	echo "内核机器串: $(uname -m)   ABI: $( [ -n "$(ls /lib/ld-musl-*.so.1 2>/dev/null)" ] && echo musl || echo glibc )"

	# alpha 的归档名带 commit 短 sha（mihomo-linux-amd64-alpha-ffe2bda.gz），
	# 猜不出来，只能先把这个 tag 的资源列表拉下来
	alpha_assets=""
	if [ "$channel" = "alpha" ]; then
		alpha_assets=$(gh_assets_of "$GH_REPO" "$GH_ALPHA_TAG")
		[ -n "$alpha_assets" ] || { echo "ERROR: 拉取 alpha 资源列表失败（GitHub 不可达？）"; exit 1; }
	fi

	# 设备 CPU 实测能力（用于裁剪候选：nx 的 amd64 包分 v1/v2/v3 指令集，
	# 老 Intel Atom / x86_64 软路由跑 v2/v3 会 SIGILL）
	cpu_flags=$(grep -m1 '^flags' /proc/cpuinfo 2>/dev/null | cut -d: -f2)
	case "$arch" in
		x86_64)
			# mihomo 的 linux-amd64-vN 命名：v1 = 基础 SSE4.2 级别, v2 = AVX2, v3 = AVX512
			if printf '%s' "$cpu_flags" | grep -qw avx512f; then
				pref="linux-amd64-v3 linux-amd64-v2 linux-amd64-v1 linux-amd64-compatible"
			elif printf '%s' "$cpu_flags" | grep -qw avx2; then
				pref="linux-amd64-v2 linux-amd64-v1 linux-amd64-compatible"
			else
				pref="linux-amd64-v1 linux-amd64-compatible"
			fi
			cands="$pref"
			;;
		*)
			cands=$(asset_candidates "$arch")
			;;
	esac

	got=""
	tried=""
	realver=""
	for c in $cands; do
		if [ "$channel" = "alpha" ]; then
			name=$(printf '%s\n' "$alpha_assets" \
				| grep -E "^mihomo-${c}-alpha-[0-9a-f]+\.gz$" | head -1)
			[ -n "$name" ] || continue
			realver=$(printf '%s' "$name" | sed "s/^mihomo-${c}-//; s/\.gz$//")
		else
			name="mihomo-${c}-${tag}.gz"
			realver="$tag"
		fi
		out="$WORK/$name"
		for base in $(gh_bases); do
			url="${base}/${GH_REPO}/releases/download/${tag}/${name}"
			echo "GET $url"
			code=$(curl_gh -o "$out" -w '%{http_code}' "$url" 2>/dev/null)
			if [ "$code" = "200" ] && [ -s "$out" ]; then
				got="$out"
				gh_base_hit "$base"
				echo "已下载: $name ($(fsize "$out") 字节)"
				break
			fi
			tried="$tried\n  $url -> $code"
			rm -f "$out"
		done
		[ -n "$got" ] && break
	done

	if [ -z "$got" ]; then
		echo "ERROR: 没有可下载的匹配归档 (arch=$arch, tag=$tag)"
		echo "尝试过:"
		printf "%b\n" "$tried"
		echo "提示: 可到 /etc/mihomo/kernel-downloads 手动放 .gz 后用: mihomo-kernel.sh local <文件>"
		echo "      或指定镜像: mihomo-kernel.sh mirror <版本> <下载地址>"
		exit 1
	fi

	tmpbin="$WORK/.mihomo.$$"
	gzip -dc "$got" > "$tmpbin" 2>/dev/null || { echo "ERROR: 解压失败"; rm -f "$tmpbin"; exit 1; }
	[ -s "$tmpbin" ] || { echo "ERROR: 解压结果为空"; rm -f "$tmpbin"; exit 1; }
	chmod 0755 "$tmpbin"

	install_file "$tmpbin" "${realver:-$tag}" "official:$got"
	rc=$?
	rm -f "$tmpbin"
	[ $rc -eq 0 ] && delayed_restart
	exit $rc
}

cmd_mirror() {
	url="${1:-}"
	[ -n "$url" ] || { echo "ERROR: 缺少下载地址"; exit 1; }
	ver="${2:-mirror-$(date +%Y%m%d%H%M)}"
	out="$WORK/mirror.$$"
	echo "GET $url"
	code=$(curl_gh -o "$out" -w '%{http_code}' "$url" 2>/dev/null)
	[ "$code" = "200" ] || { echo "ERROR: 下载失败 HTTP $code"; rm -f "$out"; exit 1; }
	echo "已下载 $(fsize "$out") 字节"

	tmpbin="$WORK/.mihomo.mirror.$$"
	if gzip -t "$out" 2>/dev/null; then
		gzip -dc "$out" > "$tmpbin"
	else
		cp -f "$out" "$tmpbin"
	fi
	rm -f "$out"
	[ -s "$tmpbin" ] || { echo "ERROR: 解压/拷贝结果为空"; rm -f "$tmpbin"; exit 1; }
	chmod 0755 "$tmpbin"

	install_file "$tmpbin" "$ver" "mirror:$url"
	rc=$?
	rm -f "$tmpbin"
	[ $rc -eq 0 ] && delayed_restart
	exit $rc
}

cmd_local() {
	p="${1:-}"
	[ -f "$p" ] || { echo "ERROR: 文件不存在: $p"; exit 1; }
	tmpbin="$WORK/.mihomo.local.$$"
	if gzip -t "$p" 2>/dev/null; then
		gzip -dc "$p" > "$tmpbin"
	else
		cp -f "$p" "$tmpbin"
	fi
	[ -s "$tmpbin" ] || { echo "ERROR: 结果为空"; rm -f "$tmpbin"; exit 1; }
	chmod 0755 "$tmpbin"
	# 能跑就顺手抓真实版本号，META 里比 "local:文件名" 好看
	lver=$(timeout 10 "$tmpbin" -v 2>/dev/null | head -1 | sed -n 's/.*[[:space:]]\(v[0-9][0-9.]*\).*/\1/p')
	if [ -n "$lver" ]; then
		newver="$lver (local:$(basename "$p"))"
	else
		newver="local:$(basename "$p")"
	fi
	install_file "$tmpbin" "$newver" "local:$p"
	rc=$?
	rm -f "$tmpbin"
	[ $rc -eq 0 ] && delayed_restart
	exit $rc
}

cmd_rollback() {
	last=$(ls -1 "$BK" 2>/dev/null | grep -E '^mihomo-' | sort | tail -1)
	[ -n "$last" ] || { echo "ERROR: 没有可用备份"; exit 1; }
	f="$BK/$last"
	[ -s "$f" ] || { echo "ERROR: 备份文件为空: $f"; exit 1; }
	ver=$(local_ver_from "$f" | awk '{print $3}')
	[ -n "$ver" ] || ver="unknown"
	echo "回滚到: $f"
	install_file "$f" "rollback:$ver" "rollback:$last"
	rc=$?
	[ $rc -eq 0 ] && delayed_restart
	exit $rc
}

cmd_list() {
	if [ ! -d "$BK" ]; then echo '{"backups":[]}'; exit 0; fi
	first=1
	printf '{"backups":['
	for f in "$BK"/mihomo-*; do
		[ -f "$f" ] || continue
		[ $first -eq 1 ] && first=0 || printf ','
		n=$(basename "$f")
		v=$(echo "$n" | sed -E 's/^mihomo-//; s/-[0-9]{8}-[0-9]{6}$//')
		printf '{"name":"%s","version":"%s","size":"%s","mtime":"%s"}' \
			"$(echo "$n" | sed 's/"/\\"/g')" \
			"$(echo "$v" | sed 's/"/\\"/g')" \
			"$(fsize "$f")" \
			"$(date -r "$f" '+%Y-%m-%d %H:%M' 2>/dev/null)"
	done
	printf ']}\n'
}

cmd_clean() {
	rm -rf "$WORK"/.*.mihomo.* 2>/dev/null
	echo "已清理临时文件"
}

# ---------- 入口 ----------

cmd="${1:-info}"
shift 2>/dev/null || true

case "$cmd" in
	info)      cmd_info ;;
	check)     cmd_check ;;
	install|official) cmd_official "${1:-release}" ;;
	mirror)    cmd_mirror "$@" ;;
	local)     cmd_local "${1:-}" ;;
	rollback)  cmd_rollback ;;
	list)      cmd_list ;;
	clean)     cmd_clean ;;
	*)         usage; exit 1 ;;
esac
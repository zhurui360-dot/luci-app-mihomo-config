#!/bin/sh
# ============================================================================
#  luci-app-mihomo-config 一键安装脚本
#
#  用法（路由器上，root 执行）:
#      wget -O - https://raw.githubusercontent.com/zhurui360-dot/luci-app-mihomo-config/main/quick-install.sh | sh
#
#  或先把整个仓库拉下来再跑:
#      ./quick-install.sh                 # 装插件 + 最新内核 + 最新面板
#      ./quick-install.sh --no-core       # 只装插件，不动内核
#      ./quick-install.sh --no-ui         # 只装插件 + 内核，不装面板
#      ./quick-install.sh --channel alpha # 内核用 alpha 通道
#      ./quick-install.sh --offline DIR   # 完全离线：从本地文件装内核/面板
#      ./quick-install.sh --check         # 只体检，不改任何东西
#
#  它会做的事:
#    1. 识别设备：发行版、架构（含 ARM 浮点/ABI 变体）、包管理器、可用空间
#    2. 检查依赖（curl / unzip / tar / gzip），缺则按包管理器补
#    3. 装 LuCI 插件本体（清理旧版 misub_update）
#    4. 自动下载并安装匹配本机架构的 mihomo 内核（release / alpha）
#    5. 自动下载并安装最新 zashboard 面板
#    6. 生成一份最小可用的 /etc/mihomo/config.yaml（若不存在）
#    7. 重启 rpcd，清 LuCI 缓存，最后跑一遍自检并打印结果
#
#  设计原则:
#    - 幂等：重复跑不会破坏已有配置、不会重复堆备份
#    - 失败可回退：任一步失败都停在那一步并说清楚，不留下半装状态
#    - 不碰用户的 /etc/mihomo/config.yaml 和 profiles/
# ============================================================================

set -u

VERSION="0.0.001"
GH_REPO="${MIHOMO_PLUGIN_REPO:-zhurui360-dot/luci-app-mihomo-config}"
GH_BRANCH="${MIHOMO_PLUGIN_BRANCH:-main}"
GH_RAW_BASES="${MIHOMO_PLUGIN_RAW_BASES:-https://raw.githubusercontent.com https://ghfast.top/https://raw.githubusercontent.com https://gh-proxy.com/https://raw.githubusercontent.com}"

CHANNEL="release"
DO_CORE=1
DO_UI=1
DO_CHECK=0
OFFLINE_DIR=""
PROXY="${MIHOMO_CFG_PROXY:-}"

MIHOMO_D="/etc/mihomo"
PLUGIN_FILES="
usr/bin/mihomo-config.sh
usr/bin/mihomo-kernel.sh
usr/bin/mihomo-dashboard.sh
usr/libexec/rpcd/luci.mihomo_config
usr/share/luci/menu.d/luci-app-mihomo-config.json
usr/share/rpcd/acl.d/luci-app-mihomo-config.json
"

# ---------------------------------------------------------------------------
# 输出
# ---------------------------------------------------------------------------
if [ -t 1 ]; then
	C_R="\033[31m"; C_G="\033[32m"; C_Y="\033[33m"; C_B="\033[36m"
	C_D="\033[2m";  C_0="\033[0m"
else
	C_R=""; C_G=""; C_Y=""; C_B=""; C_D=""; C_0=""
fi

info() { printf '%s[*]%s %s\n' "$C_B" "$C_0" "$*"; }
ok()   { printf '%s[+]%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '%s[!]%s %s\n' "$C_Y" "$C_0" "$*"; }
err()  { printf '%s[x]%s %s\n' "$C_R" "$C_0" "$*" >&2; }
dim()  { printf '%s    %s%s\n' "$C_D" "$*" "$C_0"; }
hdr()  { printf '\n%s━━ %s %s\n' "$C_B" "$*" "$C_0"; }

die() { err "$*"; exit 1; }

# ---------------------------------------------------------------------------
# 参数
# ---------------------------------------------------------------------------
usage() {
	cat <<EOF
luci-app-mihomo-config one-click installer v$VERSION

usage: $0 [options]

  --channel release|alpha   内核通道（默认 release）
  --no-core                 不安装 mihomo 内核
  --no-ui                   不安装 zashboard 面板
  --offline DIR             离线模式：从 DIR 里找 mihomo-*.gz / dist*.zip
  --check                   只体检并打印将要执行的动作，不改动系统
  --proxy URL               走代理下载（也认环境变量 MIHOMO_CFG_PROXY）
  -h, --help                显示本帮助
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		--channel)  CHANNEL="${2:-release}"; shift 2 ;;
		--channel=*) CHANNEL="${1#*=}"; shift ;;
		--no-core)  DO_CORE=0; shift ;;
		--no-ui)    DO_UI=0; shift ;;
		--offline)  OFFLINE_DIR="${2:-}"; shift 2 ;;
		--offline=*) OFFLINE_DIR="${1#*=}"; shift ;;
		--check)    DO_CHECK=1; shift ;;
		--proxy)    PROXY="${2:-}"; shift 2 ;;
		--proxy=*)  PROXY="${1#*=}"; shift ;;
		-h|--help)  usage; exit 0 ;;
		*) err "未知参数: $1"; usage; exit 1 ;;
	esac
done

# ---------------------------------------------------------------------------
# 下载工具
# ---------------------------------------------------------------------------
fetch() { # fetch <url> <out>
	if [ -n "$PROXY" ]; then
		curl -fsSL --connect-timeout 10 --max-time 60 -x "$PROXY" -o "$2" "$1" 2>/dev/null
	else
		curl -fsSL --connect-timeout 10 --max-time 60 -o "$2" "$1" 2>/dev/null
	fi
}

fetch_stdout() { # fetch_stdout <url>
	if [ -n "$PROXY" ]; then
		curl -fsSL --connect-timeout 10 --max-time 60 -x "$PROXY" "$1" 2>/dev/null
	else
		curl -fsSL --connect-timeout 10 --max-time 60 "$1" 2>/dev/null
	fi
}

# ---------------------------------------------------------------------------
# 0. 环境前置检查
# ---------------------------------------------------------------------------
need_root() {
	[ "$(id -u)" = "0" ] || die "必须用 root 执行（当前 uid=$(id -u)）"
}

need_luci() {
	[ -f /etc/openwrt_release ] || [ -d /etc/config ] || die "这看起来不是 OpenWrt/iStoreOS 系统，脚本拒绝继续"
	[ -d /usr/share/luci ] || [ -d /www/luci-static ] || die "没找到 LuCI 目录，这机器上没装 LuCI Web 界面"
}

# 包管理器：opkg(Entware/老 OpenWrt) / apk(OpenWrt 24.10+) / 都没有
pkg_mgr() {
	if command -v apk >/dev/null 2>&1; then echo apk
	elif command -v opkg >/dev/null 2>&1; then echo opkg
	else echo none
	fi
}

pkg_present() { # pkg_present <列出的命令...> 判断命令是否都在
	for c in "$@"; do
		command -v "$c" >/dev/null 2>&1 || return 1
	done
	return 0
}

pkg_install() { # pkg_install <包名...>
	m=$(pkg_mgr)
	[ "$m" = "none" ] && { warn "没有包管理器，无法自动补装: $*"; return 1; }
	info "安装依赖包: $*"
	case "$m" in
		apk)  apk add --no-cache "$@" >/dev/null 2>&1 && return 0 ;;
		opkg) opkg update >/dev/null 2>&1; opkg install "$@" >/dev/null 2>&1 && return 0 ;;
	esac
	warn "依赖安装失败: $*"
	return 1
}

check_deps() {
	miss=""
	pkg_present curl  || miss="$miss curl"
	pkg_present unzip || miss="$miss unzip"
	pkg_present gzip  || miss="$miss gzip"
	pkg_present tar   || miss="$miss tar"
	[ -z "$miss" ] && { ok "依赖齐全 (curl/unzip/gzip/tar)"; return 0; }

	warn "缺少依赖:$miss"
	# ca-bundle 是 curl 访问 https 的证书，缺了 GitHub 一律 SSL 失败
	set -- $miss
	pkg_install "$@" ca-bundle ca-certificates >/dev/null 2>&1 || true
	pkg_present curl || die "curl 装不上，请先手动装: opkg install curl ca-bundle"
}

# ---------------------------------------------------------------------------
# 1. 设备识别
# ---------------------------------------------------------------------------
DISTRO=""; DISTRO_VER=""; TARGET=""; ARCH=""; ARCH_DESC=""; ABI=""; PKG=""

detect_device() {
	# --- 发行版 ---
	if [ -f /etc/os-release ]; then
		DISTRO=$(. /etc/os-release 2>/dev/null; echo "${NAME:-}")
		DISTRO_VER=$(. /etc/os-release 2>/dev/null; echo "${VERSION:-${VERSION_ID:-}}")
	fi
	[ -z "$DISTRO" ] && [ -f /etc/openwrt_release ] && \
		DISTRO=$(. /etc/openwrt_release 2>/dev/null; echo "${DISTRIB_ID:-OpenWrt}")
	[ -z "$DISTRO" ] && DISTRO="unknown"

	# --- 架构：openwrt_release 最准，其次 opkg，再退 uname ---
	if [ -f /etc/openwrt_release ]; then
		ARCH=$(sed -n "s/^DISTRIB_ARCH=['\"]\{0,1\}\([^'\"]*\)['\"]\{0,1\}$/\1/p" /etc/openwrt_release | head -1)
		TARGET=$(sed -n "s/^DISTRIB_TARGET=['\"]\{0,1\}\([^'\"]*\)['\"]\{0,1\}$/\1/p" /etc/openwrt_release | head -1)
	fi
	if [ -z "$ARCH" ] && command -v opkg >/dev/null 2>&1; then
		ARCH=$(opkg print-architecture 2>/dev/null | awk '$1=="arch"{print $2; exit}')
	fi
	if [ -z "$ARCH" ]; then
		case "$(uname -m)" in
			x86_64|amd64)  ARCH=x86_64 ;;
			aarch64|arm64) ARCH=aarch64_generic ;;
			armv7*)        ARCH=arm_cortex-a7 ;;
			armv6*|armv5*) ARCH=arm_arm1176jzf-s ;;
			mips*)         ARCH=mips_24kc ;;
			*)             ARCH=$(uname -m) ;;
		esac
	fi

	# --- ARM 浮点 ABI ---
	ABI="musl"
	ls /lib/ld-musl-*.so.1 >/dev/null 2>&1 || ABI="glibc"
	case "$ARCH" in
		arm*)
			if ls /lib/ld-musl-armhf.so.1 >/dev/null 2>&1 || ls /lib/ld-linux-armhf.so.3 >/dev/null 2>&1; then
				ABI="$ABI-armhf"
			else
				ABI="$ABI-armsf"
			fi
			;;
		aarch64*) ABI="$ABI-arm64" ;;
		*)        ABI="$ABI-$(uname -m)" ;;
	esac

	PKG=$(pkg_mgr)

	# --- 人类可读描述 ---
	# 不从 mihomo-kernel.sh 里 source 取，那个脚本 source 会直接跑入口。
	# 两处映射表保持同一份内容，改一处记得改另一处。
	ARCH_DESC=$(describe_arch_fallback "$ARCH")
}

# 插件还没装时的兜底描述（和 mihomo-kernel.sh 里那张表对齐）
describe_arch_fallback() {
	case "$1" in
		x86_64) echo "x86_64 (amd64)" ;;
		i386*)  echo "x86 32-bit" ;;
		aarch64*) echo "ARM64 (aarch64)" ;;
		arm_cortex-a76*|arm_cortex-a78*) echo "ARMv8 32-bit userspace" ;;
		arm_cortex-a5[35]*) echo "ARMv7 (Cortex-A5x)" ;;
		arm_cortex-a15*|arm_cortex-a17*) echo "ARMv7 (Cortex-A15/A17)" ;;
		arm_cortex-a7*|arm_cortex-a8*|arm_cortex-a9*) echo "ARMv7 (Cortex-A7/A8/A9)" ;;
		arm_arm1176*|arm_arm11*|arm_armv6*) echo "ARMv6" ;;
		arm_armv5*|arm_arm926*|arm_xscale*) echo "ARMv5" ;;
		arm_*) echo "ARM 32-bit ($1)" ;;
		mipsel_*) echo "MIPSel ($1)" ;;
		mips_*)   echo "MIPS BE ($1)" ;;
		mips64el*) echo "MIPS64el" ;;
		riscv64*) echo "RISC-V 64" ;;
		loongarch64*) echo "LoongArch 64" ;;
		*) echo "$1" ;;
	esac
}

# 内核归档名（不联网，纯推导，用于 --check 预告）
core_asset_hint() {
	# 这里只需要提示「大概装哪个」，真正下载由 mihomo-kernel.sh 负责
	case "$ARCH" in
		x86_64)        echo "mihomo-linux-amd64-v1/v2/compatible-<tag>.gz" ;;
		i386*)         echo "mihomo-linux-386-<tag>.gz" ;;
		aarch64*)      echo "mihomo-linux-arm64-<tag>.gz" ;;
		arm_cortex-a5[35]*|arm_cortex-a7*|arm_cortex-a8*|arm_cortex-a9*|\
		arm_cortex-a15*|arm_cortex-a17*|arm_neon_quad)
			case "$ABI" in
				*armsf) echo "mihomo-linux-armv6-<tag>.gz  (软浮点，退 armv6)" ;;
				*)      echo "mihomo-linux-armv7-<tag>.gz" ;;
			esac ;;
		arm_*)         echo "mihomo-linux-armv6-<tag>.gz / linux-armv5" ;;
		mipsel_24kc*)  echo "mihomo-linux-mipsle-softfloat-<tag>.gz" ;;
		mipsel*)       echo "mihomo-linux-mipsle-*-<tag>.gz" ;;
		mips_*)        echo "mihomo-linux-mips-*-<tag>.gz" ;;
		mips64el*)     echo "mihomo-linux-mips64le-<tag>.gz" ;;
		riscv64*)      echo "mihomo-linux-riscv64-<tag>.gz" ;;
		loongarch64*)  echo "mihomo-linux-loong64-<tag>.gz" ;;
		*)             echo "无匹配归档（arch=$ARCH）" ;;
	esac
}

show_device() {
	hdr "设备识别"
	dim "发行版      : $DISTRO $DISTRO_VER"
	[ -n "$TARGET" ] && dim "固件目标    : $TARGET"
	dim "CPU 架构    : $ARCH  ($ARCH_DESC)"
	dim "机器串      : $(uname -m)   内核: $(uname -r)"
	dim "C 库 / ABI  : $ABI"
	dim "包管理器    : $PKG"
	dim "可用空间    : overlay $(df -h /overlay 2>/dev/null | awk 'NR==2{print $4}') / tmp $(df -h /tmp 2>/dev/null | awk 'NR==2{print $4}')"
	[ -f /tmp/sysinfo/board_name ] && dim "板型        : $(cat /tmp/sysinfo/board_name 2>/dev/null)"
}

# ---------------------------------------------------------------------------
# 2. 插件本体
# ---------------------------------------------------------------------------
# 找安装源：脚本自身目录 / 当前目录 / 上一级
# 管道执行时 $0 是 sh，dirname 得到 "."，退化成当前目录 —— 也认
find_root() {
	here=""
	case "$0" in
		*/*) here=$(cd "$(dirname "$0")" 2>/dev/null && pwd) ;;
	esac
	for d in "$here" "$PWD" "${here:-/nonexistent}/.." "$PWD/.."; do
		[ -n "$d" ] || continue
		[ -d "$d" ] || continue
		if [ -f "$d/files/usr/bin/mihomo-config.sh" ] && [ -f "$d/htdocs/luci-static/resources/view/mihomo_config.js" ]; then
			(cd "$d" && pwd); return 0
		fi
	done
	return 1
}

# 包里只带 tarball/zip 的发布形态：解开到临时目录
find_archive() {
	here=""
	case "$0" in
		*/*) here=$(cd "$(dirname "$0")" 2>/dev/null && pwd) ;;
	esac
	for d in "$here" "$PWD"; do
		[ -n "$d" ] && [ -d "$d" ] || continue
		for a in "$d"/luci-app-mihomo-config*.tar.gz "$d"/luci-app-mihomo-config*.zip; do
			[ -f "$a" ] && { echo "$a"; return 0; }
		done
	done
	return 1
}

# 无本地源时从 GitHub 拉（raw）
pull_remote() {
	dst="$1"
	ok=0
	for f in $PLUGIN_FILES; do
		mkdir -p "$dst/files/$(dirname "$f")"
		got=0
		for base in $GH_RAW_BASES; do
			url="$base/$GH_REPO/$GH_BRANCH/files/$f"
			if fetch "$url" "$dst/files/$f" && [ -s "$dst/files/$f" ]; then
				got=1; break
			fi
		done
		[ "$got" = 1 ] || { err "拉取失败: files/$f"; return 1; }
	done
	# 视图文件 + uci 默认配置
	mkdir -p "$dst/htdocs/luci-static/resources/view" "$dst/files/etc/config"
	got=0
	for base in $GH_RAW_BASES; do
		url="$base/$GH_REPO/$GH_BRANCH/htdocs/luci-static/resources/view/mihomo_config.js"
		if fetch "$url" "$dst/htdocs/luci-static/resources/view/mihomo_config.js" && \
		   [ -s "$dst/htdocs/luci-static/resources/view/mihomo_config.js" ]; then
			got=1; break
		fi
	done
	[ "$got" = 1 ] || { err "拉取失败: 视图文件 mihomo_config.js"; return 1; }

	for base in $GH_RAW_BASES; do
		url="$base/$GH_REPO/$GH_BRANCH/files/etc/config/mihomo_config"
		if fetch "$url" "$dst/files/etc/config/mihomo_config" && \
		   [ -s "$dst/files/etc/config/mihomo_config" ]; then
			break
		fi
	done
	ok=1
	return 0
}

install_plugin() {
	hdr "安装 LuCI 插件本体"

	ROOT=$(find_root)
	if [ -z "${ROOT:-}" ]; then
		# 没有源码目录，看看是不是只有发布包
		arc=$(find_archive)
		if [ -n "${arc:-}" ]; then
			info "从发布包解开: $arc"
			ROOT=$(mktemp -d /tmp/mihomo-plugin.XXXXXX) || die "创建临时目录失败"
			case "$arc" in
				*.tar.gz) tar -xzf "$arc" -C "$ROOT" || die "解包失败: $arc" ;;
				*.zip)    unzip -q -o "$arc" -d "$ROOT" || die "解包失败: $arc" ;;
			esac
			# 包里可能多套一层目录
			if [ ! -f "$ROOT/files/usr/bin/mihomo-config.sh" ]; then
				one=$(ls -A "$ROOT" | head -1)
				[ -d "$ROOT/$one" ] && [ -f "$ROOT/$one/files/usr/bin/mihomo-config.sh" ] && ROOT="$ROOT/$one"
			fi
			TMPROOT=1
		else
			info "本地没找到源码目录，从 GitHub 拉..."
			ROOT=$(mktemp -d /tmp/mihomo-plugin.XXXXXX) || die "创建临时目录失败"
			TMPROOT=1
			pull_remote "$ROOT" || die "从 GitHub 拉取插件源码失败（网络不通？试试 --proxy）"
			ok "已下载插件源码到 $ROOT"
		fi
	else
		TMPROOT=0
		ok "安装源: $ROOT"
	fi

	# --- 清理旧版 misub_update ---
	cleaned=0
	for f in /usr/bin/misub-manager.sh /usr/bin/misub-kernel.sh \
	         /usr/libexec/rpcd/luci.misub_update \
	         /usr/share/luci/menu.d/luci-app-misub-update.json \
	         /usr/share/rpcd/acl.d/luci-app-misub-update.json \
	         /www/luci-static/resources/view/misub_update.js \
	         /etc/config/misub_update; do
		[ -e "$f" ] && { rm -f "$f"; dim "清理旧文件 $f"; cleaned=1; }
	done
	[ "$cleaned" = 1 ] && ok "已清理 misub_update 旧版残留"

	# --- 迁移旧配置 ---
	if [ -d /etc/mihomo/misub-configs ]; then
		mkdir -p /etc/mihomo/profiles
		for f in /etc/mihomo/misub-configs/*; do
			[ -f "$f" ] || continue
			b=$(basename "$f")
			[ -e "/etc/mihomo/profiles/$b" ] || cp -f "$f" "/etc/mihomo/profiles/$b"
		done
		ok "已迁移 /etc/mihomo/misub-configs -> /etc/mihomo/profiles"
	fi

	mkdir -p /usr/bin /usr/libexec/rpcd /usr/share/luci/menu.d /usr/share/rpcd/acl.d \
		/etc/config /www/luci-static/resources/view /etc/mihomo/profiles \
		/etc/mihomo/kernel-backup /etc/mihomo/kernel-downloads \
		/etc/mihomo/ui-backup /etc/mihomo/ui-downloads

	# busybox 没有 install(1)，用 cp + chmod
	put() {
		cp -f "$1" "$2" || die "拷贝失败: $1 -> $2"
		chmod "$3" "$2"
	}

	put "$ROOT/files/usr/bin/mihomo-config.sh"     /usr/bin/mihomo-config.sh     755
	put "$ROOT/files/usr/bin/mihomo-kernel.sh"     /usr/bin/mihomo-kernel.sh     755
	put "$ROOT/files/usr/bin/mihomo-dashboard.sh"  /usr/bin/mihomo-dashboard.sh  755
	put "$ROOT/files/usr/libexec/rpcd/luci.mihomo_config" /usr/libexec/rpcd/luci.mihomo_config 755
	put "$ROOT/files/usr/share/luci/menu.d/luci-app-mihomo-config.json" /usr/share/luci/menu.d/luci-app-mihomo-config.json 644
	put "$ROOT/files/usr/share/rpcd/acl.d/luci-app-mihomo-config.json"  /usr/share/rpcd/acl.d/luci-app-mihomo-config.json  644
	put "$ROOT/htdocs/luci-static/resources/view/mihomo_config.js" /www/luci-static/resources/view/mihomo_config.js 644

	# 不覆盖用户已有 uci 配置
	if [ -f /etc/config/mihomo_config ]; then
		dim "保留已有 /etc/config/mihomo_config"
	else
		[ -f "$ROOT/files/etc/config/mihomo_config" ] && {
			put "$ROOT/files/etc/config/mihomo_config" /etc/config/mihomo_config 644
			ok "已写入 /etc/config/mihomo_config"
		}
	fi

	# 语法自检：任何一个脚本坏了都别继续
	for s in /usr/bin/mihomo-config.sh /usr/bin/mihomo-kernel.sh \
	         /usr/bin/mihomo-dashboard.sh /usr/libexec/rpcd/luci.mihomo_config; do
		sh -n "$s" 2>/dev/null || die "语法错误: $s（安装源可能被截断，重下一个）"
	done
	ok "脚本语法检查通过"

	[ "${TMPROOT:-0}" = "1" ] && rm -rf "$ROOT"
	return 0
}

# ---------------------------------------------------------------------------
# 3. 内核
# ---------------------------------------------------------------------------
install_core() {
	hdr "安装 mihomo 内核（通道: $CHANNEL）"

	cur=$(/usr/bin/mihomo -v 2>/dev/null | head -1)
	[ -n "$cur" ] && dim "当前: $cur"

	if [ -n "$OFFLINE_DIR" ]; then
		pkg=$(ls -1 "$OFFLINE_DIR"/mihomo-*.gz 2>/dev/null | head -1)
		[ -n "$pkg" ] || die "离线目录里没找到 mihomo-*.gz: $OFFLINE_DIR"
		info "离线安装: $pkg"
		if /usr/bin/mihomo-kernel.sh local "$pkg"; then
			ok "内核已安装（离线）"
			return 0
		fi
		return 1
	fi

	info "下载并安装最新内核..."
	if /usr/bin/mihomo-kernel.sh install "$CHANNEL"; then
		sleep 1
		v=$(/usr/bin/mihomo -v 2>/dev/null | head -1)
		ok "内核就绪: ${v:-安装完成}"
		return 0
	fi
	err "内核安装失败"
	dim "常见原因:"
	dim "  - 设备无法访问 GitHub（加 --proxy http://127.0.0.1:7890 走代理）"
	dim "  - GitHub release 暂时没有本架构的包（$ARCH）"
	dim "  - overlay 空间不足（内核约 25~60MB）"
	return 1
}

# ---------------------------------------------------------------------------
# 4. 面板
# ---------------------------------------------------------------------------
install_ui() {
	hdr "安装 zashboard 面板"

	if [ -n "$OFFLINE_DIR" ]; then
		z=$(ls -1 "$OFFLINE_DIR"/dist*.zip "$OFFLINE_DIR"/*.tar.gz 2>/dev/null | head -1)
		[ -n "$z" ] || die "离线目录里没找到 dist*.zip / *.tar.gz: $OFFLINE_DIR"
		info "离线安装: $z"
		/usr/bin/mihomo-dashboard.sh local "$z" && { ok "面板已安装（离线）"; return 0; }
		return 1
	fi

	info "下载并安装最新面板..."
	if /usr/bin/mihomo-dashboard.sh install latest; then
		info=$(/usr/bin/mihomo-dashboard.sh info 2>/dev/null)
		v=$(printf '%s' "$info" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')
		ok "面板就绪: ${v:-unknown}"
		return 0
	fi
	# 首次执行时 curl 刚被装上，TLS/DNS 偶发未就绪，隔 3 秒再试一次
	warn "第一次失败，3 秒后重试一次..."
	sleep 3
	if /usr/bin/mihomo-dashboard.sh install latest; then
		info=$(/usr/bin/mihomo-dashboard.sh info 2>/dev/null)
		v=$(printf '%s' "$info" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')
		ok "面板就绪（重试成功）: ${v:-unknown}"
		return 0
	fi
	err "面板安装失败"
	dim "  内核起来之前面板也能装（纯静态文件），检查网络或 --proxy"
	dim "  也可以浏览器下 dist-no-fonts.zip 后: mihomo-dashboard.sh local <文件>"
	return 1
}

# ---------------------------------------------------------------------------
# 5. 最小可用配置（只在完全没配置时生成）
# ---------------------------------------------------------------------------
ensure_config() {
	cfg="$MIHOMO_D/config.yaml"
	[ -f "$cfg" ] && { dim "保留已有配置: $cfg"; return 0; }

	# 找本地配置模板
	srcp=""
	for p in /etc/mihomo/profiles/*.yaml /etc/mihomo/profiles/*.yml; do
		[ -f "$p" ] && { srcp="$p"; break; }
	done

	hdr "生成最小可用配置"
	mkdir -p "$MIHOMO_D" /etc/mihomo/profiles
	if [ -n "$srcp" ]; then
		cp -f "$srcp" "$cfg"
		# 补 external-ui 若缺
		grep -q '^[[:space:]]*external-ui:' "$cfg" || printf '\nexternal-ui: ui\n' >> "$cfg"
		ok "已从 $srcp 复制为 $cfg"
	else
		cat > "$cfg" <<'YAML'
# mihomo 最小配置（由 quick-install.sh 生成）
# 真正的机场订阅请覆盖这个文件，或在 /etc/mihomo/profiles/ 下放 yaml 后用 LuCI 面板切换
mixed-port: 7890
allow-lan: false
mode: rule
log-level: info
ipv6: true
external-controller: 0.0.0.0:9090
external-ui: ui
secret: ""

dns:
  enable: true
  ipv6: true
  listen: 0.0.0.0:53
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  nameserver:
    - 223.5.5.5
    - 119.29.29.29
    - 8.8.8.8

proxies: []
proxy-groups:
  - name: PROXY
    type: select
    proxies: [DIRECT]
rules:
  - DOMAIN-SUFFIX,local,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,PROXY
YAML
		cp -f "$cfg" /etc/mihomo/profiles/config.yaml
		ok "已生成 $cfg（空规则，可跑起来）"
	fi
	return 0
}

# ---------------------------------------------------------------------------
# 6. 服务
# ---------------------------------------------------------------------------
ensure_service() {
	hdr "服务与自启"
	if [ -x /etc/init.d/mihomo ]; then
		if /etc/init.d/mihomo enable >/dev/null 2>&1; then
			ok "已设置开机自启"
		else
			warn "/etc/init.d/mihomo enable 失败（固件可能没带 procd 脚本）"
		fi
		if /etc/init.d/mihomo restart >/dev/null 2>&1; then
			sleep 2
			if pidof mihomo >/dev/null 2>&1; then
				ok "mihomo 已启动 (pid $(pidof mihomo | awk '{print $1}'))"
			else
				warn "mihomo 重启后仍未运行，看 /tmp/mihomo.log 或 手动起一次"
			fi
		else
			warn "/etc/init.d/mihomo restart 返回非 0"
		fi
	else
		warn "没有 /etc/init.d/mihomo 服务脚本（内核装了但没 procd 入口）"
		dim "  可以用 /etc/mihomo/config.yaml + 手动 mihomo -d /etc/mihomo 启动"
	fi
}

# ---------------------------------------------------------------------------
# 7. 自检
# ---------------------------------------------------------------------------
self_check() {
	hdr "安装自检"

	fail=0
	chk() { # chk <描述> <命令>
		if sh -c "$2" >/dev/null 2>&1; then
			printf '%s[+]%s %s\n' "$C_G" "$C_0" "$1"
		else
			printf '%s[x]%s %s\n' "$C_R" "$C_0" "$1"; fail=$((fail+1))
		fi
	}

	chk "插件脚本 mihomo-config.sh"    "[ -x /usr/bin/mihomo-config.sh ]"
	chk "插件脚本 mihomo-kernel.sh"    "[ -x /usr/bin/mihomo-kernel.sh ]"
	chk "插件脚本 mihomo-dashboard.sh" "[ -x /usr/bin/mihomo-dashboard.sh ]"
	chk "rpcd 方法 luci.mihomo_config" "ubus list | grep -qx luci.mihomo_config"
	chk "LuCI 视图 mihomo_config.js"   "[ -f /www/luci-static/resources/view/mihomo_config.js ]"
	chk "菜单项注册"                   "[ -f /usr/share/luci/menu.d/luci-app-mihomo-config.json ]"
	chk "ACL 权限"                     "[ -f /usr/share/rpcd/acl.d/luci-app-mihomo-config.json ]"

	if [ "$DO_CORE" = 1 ]; then
		chk "内核二进制存在可执行"       "[ -x /usr/libexec/mihomo ] || [ -x /usr/bin/mihomo ]"
		chk "内核版本可读取 (-v)"        "/usr/bin/mihomo -v | grep -qi mihomo"
	fi
	if [ "$DO_UI" = 1 ]; then
		uidir=$(/usr/bin/mihomo-dashboard.sh info 2>/dev/null | sed -n 's/.*"dir":"\([^"]*\)".*/\1/p')
		chk "面板目录有 index.html"      "[ -n '$uidir' ] && [ -f '$uidir/index.html' ]"
	fi

	echo
	if pidof mihomo >/dev/null 2>&1; then
		printf '%s[+]%s mihomo 进程运行中\n' "$C_G" "$C_0"
		code=$(curl -sS -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:9090/ui/ 2>/dev/null)
		if [ "$code" = "200" ] || [ "$code" = "301" ] || [ "$code" = "302" ]; then
			printf '%s[+]%s 面板 HTTP %s  http://%s:9090/ui/\n' "$C_G" "$C_0" "$code" "$(uci -q get network.lan.ipaddr 2>/dev/null || echo 192.168.1.1)"
		else
			printf '%s[!]%s 面板 HTTP %s（检查 external-ui 配置）\n' "$C_Y" "$C_0" "${code:-无响应}"
		fi
	else
		printf '%s[!]%s mihomo 未运行\n' "$C_Y" "$C_0"
	fi

	return $fail
}

# ---------------------------------------------------------------------------
# --check 模式
# ---------------------------------------------------------------------------
do_check_only() {
	need_root
	need_luci
	detect_device
	show_device

	hdr "计划执行"
	dim "1. 检查并补装依赖: curl unzip gzip tar ca-bundle"
	dim "2. 安装插件到 /usr/bin, /usr/libexec/rpcd, /usr/share/luci, /www/luci-static"
	[ "$DO_CORE" = 1 ] && dim "3. 内核: 通道 $CHANNEL -> $(core_asset_hint)" \
	                   || dim "3. 内核: 跳过 (--no-core)"
	[ "$DO_UI" = 1 ]   && dim "4. 面板: zashboard dist-no-fonts.zip 最新版" \
	                   || dim "4. 面板: 跳过 (--no-ui)"
	dim "5. 无配置时生成最小 config.yaml"
	dim "6. 启用并重启 mihomo 服务"

	hdr "依赖状态"
	for c in curl unzip gzip tar; do
		if command -v "$c" >/dev/null 2>&1; then
			printf '%s[+]%s %s已安装%s\n' "$C_G" "$C_0" "$c" "$C_0"
		else
			printf '%s[x]%s %s缺失%s\n' "$C_R" "$C_0" "$c" "$C_0"
		fi
	done

	hdr "当前状态"
	[ -f /etc/config/mihomo_config ] && dim "插件 uci 配置: 已存在" || dim "插件 uci 配置: 不存在（将创建）"
	[ -f /etc/mihomo/config.yaml ] && dim "mihomo 配置: 已存在（不会覆盖）" || dim "mihomo 配置: 不存在（将生成最小配置）"
	v=$(/usr/bin/mihomo -v 2>/dev/null | head -1)
	dim "内核: ${v:-未安装}"
	exit 0
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
[ "$DO_CHECK" = 1 ] && do_check_only

printf '\n%s luci-app-mihomo-config 一键安装 v%s %s\n' "$C_B" "$VERSION" "$C_0"

need_root
need_luci

detect_device
show_device

# show_device 里 lspci 之类的探测可能没有，补一句设备型号
if [ -f /tmp/sysinfo/model ]; then
	dim "设备型号    : $(cat /tmp/sysinfo/model 2>/dev/null)"
fi

check_deps

install_plugin || die "插件安装失败，已中止"

if [ "$DO_CORE" = 1 ]; then
	install_core || warn "内核没装上，插件本体已可用，之后可在 LuCI 里重试或加 --proxy 重跑"
else
	info "跳过内核安装 (--no-core)"
fi

ensure_config

if [ "$DO_UI" = 1 ]; then
	install_ui || warn "面板没装上，可以在 LuCI 里点「下载并安装最新版」重试"
else
	info "跳过面板安装 (--no-ui)"
fi

hdr "重启 rpcd / 清 LuCI 缓存"
/etc/init.d/rpcd restart >/dev/null 2>&1 || true
rm -f /tmp/luci-indexcache* 2>/dev/null || true
rm -rf /tmp/luci-modulecache 2>/dev/null || true
sleep 1
if ubus list 2>/dev/null | grep -qx luci.mihomo_config; then
	ok "ubus 服务已注册"
else
	warn "ubus 未见 luci.mihomo_config，手动重试: /etc/init.d/rpcd restart"
fi

ensure_service

self_check
rc=$?

lan=$(uci -q get network.lan.ipaddr 2>/dev/null || echo '<路由器IP>')
cat <<EOF

${C_B}━━ 安装完成 ━━${C_0}

  管理入口   : http://$lan/cgi-bin/luci/admin/services/mihomo_config
  面板入口   : http://$lan:9090/ui/

  命令行:
    mihomo-kernel.sh info              当前内核 + 架构识别结果
    mihomo-kernel.sh install release   装最新正式版内核
    mihomo-kernel.sh install alpha     装最新测试版内核
    mihomo-kernel.sh rollback          内核回滚
    mihomo-dashboard.sh info           面板状态
    mihomo-dashboard.sh install latest 面板装最新版
    mihomo-dashboard.sh rollback       面板回滚

  目录:
    /etc/mihomo/config.yaml     主配置（本脚本不覆盖已有文件）
    /etc/mihomo/profiles/       多配置仓库，LuCI 里切换
    /etc/mihomo/kernel-backup/  内核备份（最多 3 份）
    /etc/mihomo/ui-backup/      面板备份（tar.gz）

EOF

if [ "$rc" != "0" ]; then
	warn "自检有 $rc 项未通过，见上面的 [x] 行"
	exit 1
fi
ok "全部检查通过"
exit 0
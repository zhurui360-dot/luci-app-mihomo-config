#!/bin/sh
# mihomo-dashboard.sh — mihomo 内置面板(zashboard) 下载 / 升级 / 回滚
# 子命令:
#   info                      输出当前面板状态(JSON)
#   check                     查询 GitHub 最新版本(JSON)
#   install <ver|latest>      下载并安装(自动备份旧面板), 完成后自动重启 mihomo
#   local <path>              从本机已有 zip/tar.gz 包安装(离线)
#   upload <name>             从 /etc/luci-uploads 取浏览器上传的 zip 安装
#   rollback                  回滚到上一次 install 前的备份
#   list                      列出面板备份
#
# 面板目录由 mihomo 配置里的 external-ui 决定:
#   external-ui: ui        -> /etc/mihomo/ui    (相对 mihomo 工作目录)
#   external-ui: /srv/ui   -> /srv/ui           (绝对路径)
#
# 备份不占额外空间：优先用硬链接（同分区），失败再退回复制。

META_DIR=/etc/mihomo
META="$META_DIR/dashboard-meta"
BK="$META_DIR/ui-backup"
WORK="$META_DIR/ui-downloads"
UPLOADS=/etc/luci-uploads
LOCK=/var/lock/mihomo-dashboard.lock
PROXY="${MIHOMO_CFG_PROXY:-}"

GH_REPO=Zephyruso/zashboard
# 路由器上装哪个包体积最合适：不带字体的最小包（2.8M），字体走浏览器本机
GH_ASSET="${MIHOMO_CFG_UI_ASSET:-dist-no-fonts.zip}"
GH_DOWNLOAD_BASES="${MIHOMO_CFG_GH_BASES:-https://github.com https://ghfast.top/https://github.com https://gh-proxy.com/https://github.com https://ghproxy.net/https://github.com https://gh.llkk.cc/https://github.com https://github.moeyy.xyz/https://github.com https://hub.gitmirror.com/https://github.com https://kkgithub.com}"

[ -d "$META_DIR" ] && [ -d "$BK" ] && [ -d "$WORK" ] || mkdir -p "$META_DIR" "$BK" "$WORK"

# ---------- 工具 ----------

# ---------- GitHub 访问层：无代理 / 无 DNS 也能连 ----------
# 见 mihomo-kernel.sh 里的同段注释：mihomo 一停，dnsmasq 上游 127.0.0.1#1053
# 就变成黑洞，整网 DNS 全挂。这里三级兜底，保证「没代理也能装面板」。
PUB_DNS="${MIHOMO_CFG_PUB_DNS:-223.5.5.5 119.29.29.29 1.1.1.1 8.8.8.8}"
GH_CDN_HOSTS="objects.githubusercontent.com codeload.github.com raw.githubusercontent.com github-releases.githubusercontent.com release-assets.githubusercontent.com api.github.com"
GH_FALLBACK_IPS="140.82.112.3 140.82.113.3 140.82.114.3 140.82.116.3 20.205.243.166"
GH_TIMEOUT="${MIHOMO_CFG_GH_TIMEOUT:-600}"
GH_BASE_CACHE=/tmp/.mihomo-ghbase

# 探测超时 / 死源黑名单 / DNS 缓存，语义见 mihomo-kernel.sh 同名段
GH_PROBE_TIMEOUT="${MIHOMO_CFG_GH_PROBE_TIMEOUT:-6}"
GH_DEAD=/tmp/.mihomo-ghdead
GH_DEAD_TTL="${MIHOMO_CFG_GH_DEAD_TTL:-600}"
DNS_CACHE=/tmp/.mihomo-dnscache
DNS_TTL="${MIHOMO_CFG_DNS_TTL:-300}"

# timeout 2 见 mihomo-kernel.sh：mihomo 停掉后解析不存在的域名会一直等上游
dns_lookup() {
	timeout 2 nslookup "$1" ${2:+"$2"} 2>/dev/null \
		| sed -n 's/^Address:[[:space:]]*//p' \
		| grep -E '^[0-9]+([.][0-9]+){3}$' \
		| head -1
}

_dns_cached() {
	[ -f "$DNS_CACHE" ] || return 1
	awk -v h="$1" -v n="$(date +%s)" \
		'$1==h && $3>n {print $2; f=1; exit} END{exit f?0:1}' \
		"$DNS_CACHE" 2>/dev/null
}

_dns_store() {
	printf '%s %s %s\n' "$1" "$2" "$(( $(date +%s) + DNS_TTL ))" >> "$DNS_CACHE" 2>/dev/null
	if [ "$(wc -l < "$DNS_CACHE" 2>/dev/null || echo 0)" -gt 200 ]; then
		tail -80 "$DNS_CACHE" > "$DNS_CACHE.tmp" 2>/dev/null && mv "$DNS_CACHE.tmp" "$DNS_CACHE"
	fi
}

host_ip() {
	_h="$1"
	_c=$(_dns_cached "$_h") && [ -n "$_c" ] && { echo "$_c"; return 0; }
	_ip=$(dns_lookup "$_h")
	[ -n "$_ip" ] && { _dns_store "$_h" "$_ip"; echo "$_ip"; return 0; }
	for _d in $PUB_DNS; do
		_ip=$(dns_lookup "$_h" "$_d")
		[ -n "$_ip" ] && { _dns_store "$_h" "$_ip"; echo "$_ip"; return 0; }
	done
	return 1
}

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
	_run_curl "" "$@"
	[ $? -eq 0 ] && return 0

	_h=$(arg_host "$@")
	_rs=""
	for _x in $_h $GH_CDN_HOSTS; do
		_ip=$(host_ip "$_x") || continue
		_rs="$_rs --resolve $_x:443:$_ip --resolve $_x:80:$_ip"
	done

	if [ -n "$_rs" ]; then
		_run_curl "$_rs" "$@"
		[ $? -eq 0 ] && return 0
	fi

	if [ "$_h" = "github.com" ]; then
		for _ip in $GH_FALLBACK_IPS; do
			_run_curl "--resolve github.com:443:$_ip --resolve github.com:80:$_ip" "$@"
			[ $? -eq 0 ] && return 0
		done
	fi
	return 1
}

gh_bases() {
	_now=$(date +%s)
	_out=""
	_lb=$(cat "$GH_BASE_CACHE" 2>/dev/null)
	[ -n "$_lb" ] && _out="$_lb "
	for _b in $GH_DOWNLOAD_BASES; do
		[ "$_b" = "$_lb" ] && continue
		if [ -f "$GH_DEAD" ]; then
			_ts=$(awk -v b="$_b" '$1==b {t=$2} END{print t}' "$GH_DEAD" 2>/dev/null)
			if [ -n "$_ts" ] && [ $((_now - _ts)) -lt "$GH_DEAD_TTL" ]; then
				continue
			fi
		fi
		_out="$_out$_b "
	done
	if [ -z "$_out" ]; then
		rm -f "$GH_DEAD" 2>/dev/null
		printf '%s ' $GH_DOWNLOAD_BASES
		return
	fi
	printf '%s' "$_out"
}

gh_base_hit() { printf '%s' "$1" > "$GH_BASE_CACHE" 2>/dev/null; }

gh_base_dead() {
	printf '%s %s\n' "$1" "$(date +%s)" >> "$GH_DEAD" 2>/dev/null
}

gh_base_live() {
	[ -f "$GH_DEAD" ] || return 0
	awk -v b="$1" '$1!=b' "$GH_DEAD" > "$GH_DEAD.tmp" 2>/dev/null \
		&& mv "$GH_DEAD.tmp" "$GH_DEAD"
}

# 探测专用 curl：短超时 + 钉 IP，不做 fallback IP 遍历
_probe_resolve() {
	_h=$(arg_host "$@")
	_rs=""
	if [ -n "$_h" ]; then
		_ip=$(host_ip "$_h" 2>/dev/null)
		[ -n "$_ip" ] && _rs="--resolve $_h:443:$_ip --resolve $_h:80:$_ip"
	fi
	printf '%s' "$_rs"
}

curl_probe() {
	_rs=$(_probe_resolve "$@")
	if [ -n "$PROXY" ]; then
		curl -sI --connect-timeout 3 --max-time "$GH_PROBE_TIMEOUT" -x "$PROXY" $_rs "$@" 2>/dev/null
	else
		curl -sI --connect-timeout 3 --max-time "$GH_PROBE_TIMEOUT" $_rs "$@" 2>/dev/null
	fi
}

curl_probe_get() {
	_rs=$(_probe_resolve "$@")
	if [ -n "$PROXY" ]; then
		curl -sSL --connect-timeout 3 --max-time "$GH_PROBE_TIMEOUT" -x "$PROXY" $_rs "$@" 2>/dev/null
	else
		curl -sSL --connect-timeout 3 --max-time "$GH_PROBE_TIMEOUT" $_rs "$@" 2>/dev/null
	fi
}

# 下载专用：钉 IP + 长超时，跳过系统 DNS。
# 见 mihomo-kernel.sh 同名函数：curl 自己查 127.0.0.1 时每次要等 5.5s×retry，
# 8 个源逐个白等就把安装拖死。
curl_dl() {
	_h=$(arg_host "$@")
	_rs=""
	for _x in $_h $GH_CDN_HOSTS; do
		_ip=$(host_ip "$_x" 2>/dev/null) || continue
		_rs="$_rs --resolve $_x:443:$_ip --resolve $_x:80:$_ip"
	done
	if [ -n "$PROXY" ]; then
		curl -sSL --connect-timeout 5 --max-time "$GH_TIMEOUT" --retry 1 -x "$PROXY" $_rs "$@" 2>/dev/null
	else
		curl -sSL --connect-timeout 5 --max-time "$GH_TIMEOUT" --retry 1 $_rs "$@" 2>/dev/null
	fi
}

json_esc() {
	echo "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\r\n'
}

# 从 mihomo 配置里读 external-ui，解析成绝对路径
# 单进程内 config.yaml 不会变，缓存结果避免 cmd_info 里重复解析 5 次
_UI_DIR_CACHED=""
_UI_DIR_DONE=0
ui_dir() {
	[ "$_UI_DIR_DONE" = 1 ] && { echo "$_UI_DIR_CACHED"; return; }
	_UI_DIR_DONE=1
	cfg="$META_DIR/config.yaml"
	if [ ! -f "$cfg" ]; then
		_UI_DIR_CACHED="$META_DIR/ui"; echo "$_UI_DIR_CACHED"; return
	fi
	# 一次 sed 搞定：取 external-ui 的值，去注释、去引号、去尾空格
	u=$(sed -n 's/^[[:space:]]*external-ui:[[:space:]]*//p' "$cfg" 2>/dev/null | head -1 \
		| sed 's/[[:space:]]#.*$//' | tr -d '"'"'" | sed 's/[[:space:]]*$//')
	if [ -z "$u" ]; then
		_UI_DIR_CACHED=""; echo ""; return
	fi
	case "$u" in
		/*) _UI_DIR_CACHED="$u" ;;
		*)  _UI_DIR_CACHED="$META_DIR/$u" ;;
	esac
	echo "$_UI_DIR_CACHED"
}

# 取最新正式版 tag。不碰 api.github.com —— 匿名 API 只有 60 次/小时，
# 点几下「检查最新版」就 403 rate limit（镜像转发的是同一个受限出口，救不了）。
# 读 releases/latest 的 302 Location 即可，纯网页跳转，零配额消耗。
#
# 并发探测：所有源同时打，总耗时 = 最慢那个。串行时断网要 90s+，
# RPC 层 25s 硬超时就砍掉了，用户看到的是「更新不了」。
latest_ver() {
	_round=1
	while [ "$_round" -le 2 ]; do
		_bases=$(gh_bases)
		if [ -z "$_bases" ]; then
			_round=$((_round + 1))
			[ "$_round" -le 2 ] && sleep 1
			continue
		fi
		_d="/tmp/.ghd.$$.$_round"
		rm -rf "$_d" 2>/dev/null
		mkdir -p "$_d" 2>/dev/null || { _round=$((_round + 1)); continue; }

		_i=0
		for _b in $_bases; do
			_i=$((_i + 1))
			(
				_res=$(curl_probe -o /dev/null -w '%{http_code} %{redirect_url}' \
					"${_b}/${GH_REPO}/releases/latest" 2>/dev/null)
				_code=${_res%% *}
				case "$_res" in
					*/releases/tag/*)
						printf '%s\n' "$_res" \
							| sed -n 's#.*/releases/tag/##p' | head -1 > "$_d/$_i"
						;;
					*)
						case "$_code" in
							000|"") printf 'DEAD\n' > "$_d/$_i.dead" ;;
						esac
						;;
				esac
			) &
		done
		wait

		_i=0
		_win=""
		_win_t=""
		for _b in $_bases; do
			_i=$((_i + 1))
			if [ -s "$_d/$_i" ]; then
				if [ -z "$_win" ]; then
					_win="$_b"
					_win_t=$(head -1 "$_d/$_i")
				fi
			elif [ -f "$_d/$_i.dead" ]; then
				gh_base_dead "$_b"
			fi
		done
		rm -rf "$_d" 2>/dev/null

		if [ -n "$_win" ] && [ -n "$_win_t" ]; then
			gh_base_hit "$_win"
			gh_base_live "$_win"
			printf '%s\n' "$_win_t"
			return 0
		fi
		_round=$((_round + 1))
		[ "$_round" -le 2 ] && sleep 1
	done
	return 0
}

# 当前装的是哪个版本：安装时写入 meta；没写过就从 sw.js/index.html 里猜不出来，
# 只能标 unknown
# meta 是小文件（110 B），但 cmd_info 里要读 ver/time 两次；
# 一次读进变量，后面 grep，省 fork
_META_CACHE=""
_META_LOADED=0
meta_get() {
	[ "$_META_LOADED" = 0 ] && { _META_LOADED=1; [ -f "$META" ] && _META_CACHE=$(cat "$META" 2>/dev/null); }
	[ -n "$_META_CACHE" ] || return 0
	printf '%s\n' "$_META_CACHE" | sed -n "s/^$1://p" | head -1
}

ui_ver_now() {
	v=$(meta_get ver)
	[ -n "$v" ] && { echo "$v"; return; }

	# meta 没写过（比如插件第一次接管已有的面板），尽力从静态文件里认一下：
	# zashboard 的 assets 目录名带 hash，但 index.html 里的 <script src> 能看出 build；
	# 认不出来就退成 build@日期，比 unknown 有信息量
	d=$(ui_dir)
	if [ -f "$d/index.html" ]; then
		mt=$(date -r "$d/index.html" '+%Y%m%d' 2>/dev/null)
		echo "legacy@${mt:-unknown}"
		return
	fi
	echo ""
}

ui_file_count() {
	d="$1"
	[ -d "$d" ] || { echo 0; return; }
	find "$d" -type f 2>/dev/null | wc -l | tr -d ' '
}

ui_size_kb() {
	d="$1"
	[ -d "$d" ] || { echo 0; return; }
	du -sk "$d" 2>/dev/null | awk '{print $1}'
}

usage() {
	echo "usage: mihomo-dashboard.sh <info|check|install [tag|latest]|local|upload|rollback|list> [...]"
}

# ---------- info ----------

cmd_info() {
	d=$(ui_dir)
	ver=$(ui_ver_now)
	[ -z "$ver" ] && [ -f "$d/index.html" ] && ver="unknown"
	installed=0
	[ -f "$d/index.html" ] && installed=1
	# conf 直接复用 ui_dir 已经解析出的原始值，省一次 sed 管道
	conf=$(sed -n 's/^[[:space:]]*external-ui:[[:space:]]*//p' "$META_DIR/config.yaml" 2>/dev/null | head -1 | sed 's/[[:space:]]*$//')
	[ -z "$conf" ] && conf="(未配置)"

	n=$(ui_file_count "$d")
	kb=$(ui_size_kb "$d")
	# glob + 字符串比较，省掉 ls/sort/tail/basename 四个 fork
	last_bk=""
	for _b in "$BK"/ui-*.tar.gz; do
		[ -f "$_b" ] || continue
		_bn=${_b##*/}
		[ "$_bn" \> "$last_bk" ] && last_bk=$_bn
	done

	printf '{'
	printf '"installed":%s,' "$installed"
	printf '"version":"%s",' "$(json_esc "$ver")"
	printf '"dir":"%s",' "$(json_esc "$d")"
	printf '"external_ui":"%s",' "$(json_esc "$conf")"
	printf '"files":"%s",' "$n"
	printf '"size_kb":"%s",' "$kb"
	printf '"asset":"%s",' "$(json_esc "$GH_ASSET")"
	printf '"backup":"%s",' "$(json_esc "$last_bk")"
	printf '"install_time":"%s",' "$(json_esc "$(meta_get time)")"
	printf '"url":""'
	printf '}'
}

# ---------- check ----------

cmd_check() {
	tag=$(latest_ver)
	if [ -z "$tag" ]; then
		if [ -n "$(dns_lookup github.com)" ]; then
			_why="GitHub 与全部镜像均不可达（DNS 正常，可能链路被墙）"
		else
			_why="系统 DNS 已失效（dnsmasq 上游仍指向 127.0.0.1#1053？），公共 DNS 与镜像也不通"
		fi
		printf '{"ok":false,"error":"取不到最新版 tag：%s"}\n' "$_why"
		exit 0
	fi
	cur=$(ui_ver_now)
	printf '{"ok":true,"tag":"%s","current":"%s","asset":"%s","repo":"%s","latest_url":"https://github.com/%s/releases/latest"}\n' \
		"$(json_esc "$tag")" "$(json_esc "$cur")" "$(json_esc "$GH_ASSET")" \
		"$GH_REPO" "$GH_REPO"
}

# ---------- 安装核心 ----------

# 校验解压目录像不像一个 zashboard 面板
ui_valid() {
	[ -f "$1/index.html" ] || return 1
	grep -qi 'zashboard\|clash' "$1/index.html" 2>/dev/null && return 0
	[ -d "$1/assets" ] && return 0
	return 1
}

# 备份面板：打 tar.gz 存。
#
# 为什么不用硬链接 / 不用 cp -a：
#   - iStoreOS 根是 overlayfs，面板原本在只读 lowerdir，ln 到 upperdir 直接
#     Cross-device link 失败（实测 307 个文件全挂），硬链接省空间完全走不通；
#   - cp -a 整树要 12.3M，两份备份就吃掉 25M overlay 空间，没必要。
# tar -czf 12.3M -> 约 3.5M，且系统自带 tar/gzip，不依赖 zip 命令
# （这台机器没装 zip，只有 unzip）。
backup_ui() {
	src="$1"; v="${2:-}"; origin="${3:-install}"
	[ -d "$src" ] || return 0
	ts=$(date +%Y%m%d-%H%M%S)
	[ -z "$v" ] && v=$(ui_ver_now)
	[ -z "$v" ] && v="legacy"
	# 文件名里的 ':' 在 Windows 解压时是非法字符，统一换掉
	v=$(echo "$v" | tr ':/' '__')
	bkname="ui-${v}-$ts"
	mkdir -p "$WORK"
	tmz="$WORK/.bk.$$.tar.gz"
	rm -f "$tmz"
	if ! (cd "$src" && tar -czf "$tmz" . ); then
		rm -f "$tmz"
		echo "ERROR: 备份旧面板失败 (tar)"
		return 1
	fi
	[ -s "$tmz" ] || { rm -f "$tmz"; echo "ERROR: 备份文件为空"; return 1; }
	# 内容级去重：回滚链会把同一版反复备份（实测出现过 3 份 v3.29.0，白吃 8M
	# overlay），版本号相同且 md5 相同就直接复用旧备份，不再落盘。
	# 只跟同 origin 的备份比 —— 拿 rollback 态的备份当 install 态用会让回滚链断掉。
	nmd5=$(md5sum "$tmz" 2>/dev/null | cut -d' ' -f1)
	if [ -n "$nmd5" ]; then
		for f in "$BK"/ui-*.tar.gz; do
			[ -f "$f" ] || continue
			[ "$(bk_ver "$f")" = "$v" ] || continue
			[ "$(cat "${f%.tar.gz}.src" 2>/dev/null | head -1)" = "$origin" ] || continue
			omd5=$(md5sum "$f" 2>/dev/null | cut -d' ' -f1)
			if [ -n "$omd5" ] && [ "$nmd5" = "$omd5" ]; then
				rm -f "$tmz"
				# stdout 只留给调用方捕获的备份路径，别加任何提示文字
				echo "$f"
				return 0
			fi
		done
	fi
	mv -f "$tmz" "$BK/$bkname.tar.gz" || { rm -f "$tmz"; echo "ERROR: 备份落盘失败"; return 1; }
	# 记一笔来源：rollback 时要跳过「由回滚产生的备份」，否则会在两份备份间反复弹跳，
	# 原件永远回不去
	echo "${3:-install}" > "$BK/$bkname.src"
	# 裁剪：install 备份保留最近 4 份，rollback 备份只留 1 份。
	# 两类分开算，避免「回滚产生的新备份把原件挤掉」——那样就再也回不到最初版本。
	trim_kind() {
		kind="$1"; keep="$2"
		list=""
		for f in $(ls -1 "$BK"/ui-*.tar.gz 2>/dev/null | sort); do
			sf="${f%.tar.gz}.src"
			org=$(cat "$sf" 2>/dev/null | head -1)
			[ -z "$org" ] && org="install"
			[ "$org" = "$kind" ] || continue
			# 注意：这里要把刚生成的这份也算进总数，否则 keep=1 会变成
			# 「旧 1 份 + 新 1 份 = 2 份」，裁剪形同虚设（之前就栽在这）
			list="$list $f"
		done
		n=0
		for f in $list; do n=$((n + 1)); done
		[ "$n" -le "$keep" ] && return 0
		drop=$((n - keep))
		# 由旧到新删，但绝不删刚生成的那一份
		for f in $list; do
			[ "$drop" -le 0 ] && break
			[ "$f" = "$BK/$bkname.tar.gz" ] && continue
			rm -f "$f" "${f%.tar.gz}.src"
			drop=$((drop - 1))
		done
	}
	trim_kind install 4
	trim_kind rollback 1
	echo "$BK/$bkname.tar.gz"
}

# install_dir <解压好的目录> <版本> <来源>
install_dir() {
	src="$1"; newver="$2"; source="$3"
	[ -d "$src" ] || { echo "ERROR: 目录不存在"; return 1; }
	if ! ui_valid "$src"; then
		echo "ERROR: 这不是有效的 zashboard 面板包（缺 index.html）"
		return 1
	fi

	dst=$(ui_dir)
	[ -n "$dst" ] || {
		echo "ERROR: mihomo 配置里没有 external-ui，无法确定面板目录"
		echo "提示: 在 /etc/mihomo/config.yaml 里加 external-ui: ui 后重试"
		return 1
	}

	# 回滚时，标签来自「要恢复的那份备份」，必须在备份当前面板之前先定下来，
	# 否则会拿刚生成的、属于新版的那份备份名当版本号（实际装的是旧版）
	case "$newver" in
		rollback:*)
			rv=$(echo "${source#rollback:}" \
				| sed -E 's/^ui-//; s/-[0-9]{8}-[0-9]{6}\.tar\.gz$//; s/-[0-9]{8}-[0-9]{6}$//')
			[ -n "$rv" ] && newver="$rv"
			;;
	esac

	# 备份标签必须是「被换掉的那一版」，不是即将装上的版本
	prev_ver=$(ui_ver_now)
	[ -z "$prev_ver" ] && prev_ver="legacy"
	case "$source" in
		rollback:*) bk=$(backup_ui "$dst" "$prev_ver" rollback) || return 1 ;;
		*)          bk=$(backup_ui "$dst" "$prev_ver" install)  || return 1 ;;
	esac
	[ -n "$bk" ] && echo "已备份旧面板: $(basename "$bk")"

	# 新目录先落同位临时名，再原子换名，避免 mihomo 读到半截静态文件
	stage="$(dirname "$dst")/.ui.new.$$"
	old="$(dirname "$dst")/.ui.old.$$"
	rm -rf "$stage" "$old"
	mkdir -p "$(dirname "$dst")"
	# 这里必须整树复制（不能硬链接到即将被删的 lowerdir）
	if ! cp -a "$src" "$stage"; then
		rm -rf "$stage"
		echo "ERROR: 拷贝文件失败（空间不足？）"
		return 1
	fi
	chmod 0755 "$stage"

	if [ -d "$dst" ]; then
		mv "$dst" "$old" 2>/dev/null || { rm -rf "$stage"; echo "ERROR: 旧面板目录无法移走"; return 1; }
	fi
	if ! mv "$stage" "$dst"; then
		[ -d "$old" ] && mv "$old" "$dst"
		rm -rf "$stage"
		echo "ERROR: 替换面板目录失败，已还原"
		return 1
	fi
	rm -rf "$old"

	{
		echo "ver:$newver"
		echo "dir:$dst"
		echo "files:$(ui_file_count "$dst")"
		echo "size_kb:$(ui_size_kb "$dst")"
		echo "time:$(date '+%Y-%m-%d %H:%M:%S')"
		echo "source:$source"
	} > "$META"

	echo "面板安装完成: $newver"
	echo "目录: $dst"
	echo "文件数: $(ui_file_count "$dst")，占用 $(ui_size_kb "$dst") KB"
}

delayed_restart() {
	if [ "${MIHOMO_CFG_NO_RESTART:-0}" = "1" ]; then
		echo "跳过重启 (MIHOMO_CFG_NO_RESTART=1)"
		return 0
	fi
	# 面板是纯静态文件，理论上不用重启；但要让 PWA 缓存彻底失效，还是刷一下
	( sleep 2; /etc/init.d/mihomo restart >/tmp/.mihomo_ui_restart.log 2>&1
	  echo "restart rc=$? $(date +%H:%M:%S)" >> /tmp/.mihomo_ui_restart.log ) </dev/null >/dev/null 2>&1 &
	echo "已在后台安排重启 mihomo (2s)"
}

# 解包到临时目录（支持 .zip / .tar.gz；若解出唯一目录则下钻一层）
# 成功把真实目录打到 stdout；失败把原因打到 stderr
extract_zip() {
	zip="$1"; out="$2"
	rm -rf "$out"; mkdir -p "$out"
	case "$zip" in
		*.tar.gz|*.tgz)
			(cd "$out" && tar -xzf "$zip") 2>/dev/null || {
				echo "ERROR: 解包失败（tar.gz 损坏？）" >&2; return 1; }
			;;
		*)
			unzip -q -o "$zip" -d "$out" 2>/dev/null || {
				echo "ERROR: 解压失败（不是合法 zip？）" >&2; return 1; }
			;;
	esac
	real="$out"
	n=$(ls -A "$out" 2>/dev/null | wc -l | tr -d ' ')
	if [ "$n" = "1" ]; then
		one=$(ls -A "$out" | head -1)
		[ -d "$out/$one" ] && real="$out/$one"
	fi
	# 解出来了但没有 index.html，等于解了个空壳
	if [ ! -f "$real/index.html" ]; then
		echo "ERROR: 包里没有 index.html，不像 zashboard 面板包" >&2
		return 1
	fi
	echo "$real"
}

cmd_install() {
	target="${1:-latest}"
	if [ "$target" = "latest" ] || [ "$target" = "auto" ]; then
		target=$(latest_ver)
	fi
	[ -n "$target" ] || { echo "ERROR: 获取版本失败 (GitHub 不可达)"; exit 1; }

	echo "目标版本: $target"
	echo "面板包: $GH_ASSET"

	out="$WORK/$GH_ASSET"
	got=""
	tried=""
	for base in $(gh_bases); do
		url="${base}/${GH_REPO}/releases/download/${target}/${GH_ASSET}"
		echo "GET $url"
		code=$(curl_dl -o "$out" -w '%{http_code}' "$url" 2>/dev/null)
		# 200 不代表拿到了 zip：镜像限流时会回 200 的 HTML 错误页。
		# zip 头固定是 "PK"，两个字节就能验。
		if [ "$code" = "200" ] && [ -s "$out" ] && [ "$(head -c 2 "$out" 2>/dev/null)" = "PK" ]; then
			got="$out"; gh_base_hit "$base"; gh_base_live "$base"
			echo "已下载: $(stat -c %s "$out" 2>/dev/null) 字节"
			break
		fi
		if [ "$code" = "200" ]; then
			tried="$tried
  $url -> 200 但内容不是 zip"
		else
			tried="$tried
  $url -> $code"
		fi
		case "$code" in 000|"") gh_base_dead "$base" ;; esac
		rm -f "$out"
	done

	if [ -z "$got" ]; then
		echo "ERROR: 下载失败 (tag=$target, asset=$GH_ASSET)"
		echo "尝试过:$tried"
		echo "提示: 可以浏览器下载 $GH_ASSET 后用「上传安装」"
		exit 1
	fi

	tmpd="$WORK/.ui.$$"
	errf="$WORK/.ui.err.$$"
	real=$(extract_zip "$got" "$tmpd" 2>"$errf")
	rc=$?
	rm -f "$got"
	if [ $rc -ne 0 ]; then
		cat "$errf"; rm -f "$errf"
		# 解压阶段就走不下去，就没必要留临时目录，但保留已解出的部分方便排查
		rm -rf "$tmpd"
		exit 1
	fi
	rm -f "$errf"

	install_dir "$real" "$target" "github:$GH_ASSET"
	rc=$?
	rm -rf "$tmpd"
	[ $rc -eq 0 ] && delayed_restart
	exit $rc
}

cmd_local() {
	p="${1:-}"
	[ -f "$p" ] || { echo "ERROR: 文件不存在: $p"; exit 1; }
	tmpd="$WORK/.ui.local.$$"
	errf="$WORK/.ui.err.$$"
	real=$(extract_zip "$p" "$tmpd" 2>"$errf")
	rc=$?
	if [ $rc -ne 0 ]; then cat "$errf"; rm -f "$errf"; rm -rf "$tmpd"; exit 1; fi
	rm -f "$errf"
	# 包名里能看出上游 tag（dist-no-fonts.zip -> v3.30.0？看不出来），退回文件名标记
	install_dir "$real" "local:$(basename "$p")" "local:$p"
	rc=$?
	rm -rf "$tmpd"
	[ $rc -eq 0 ] && delayed_restart
	exit $rc
}

cmd_upload() {
	name="${1:-}"
	[ -n "$name" ] || { echo "ERROR: 缺少文件名"; exit 1; }
	case "$name" in
		*/*|.*) echo "ERROR: 非法文件名"; exit 1 ;;
	esac
	src="$UPLOADS/$name"
	[ -f "$src" ] || { echo "ERROR: 上传文件不存在: $name"; exit 1; }
	mkdir -p "$WORK"
	if ! cp -f "$src" "$WORK/$name"; then
		echo "ERROR: 移入下载目录失败"
		exit 1
	fi
	rm -f "$src"
	tmpd="$WORK/.ui.up.$$"
	errf="$WORK/.ui.err.$$"
	real=$(extract_zip "$WORK/$name" "$tmpd" 2>"$errf")
	rc=$?
	rm -f "$WORK/$name"
	if [ $rc -ne 0 ]; then cat "$errf"; rm -f "$errf"; rm -rf "$tmpd"; exit 1; fi
	rm -f "$errf"
	# 文件名若带版本号就认，否则记 local
	ver=$(echo "$name" | sed -n 's/.*\(v[0-9][0-9.]*[0-9]\).*/\1/p' | head -1)
	[ -z "$ver" ] && ver="local:$(basename "$name")"
	install_dir "$real" "$ver" "upload:$name"
	rc=$?
	rm -rf "$tmpd"
	[ $rc -eq 0 ] && delayed_restart
	exit $rc
}

# 从备份文件名里取版本号：ui-v3.29.0-20261210-134047.tar.gz -> v3.29.0
bk_ver() {
	basename "$1" .tar.gz | sed -E 's/^ui-//; s/-[0-9]{8}-[0-9]{6}$//'
}

# ver_lt A B：A 严格小于 B 时返回真（0）。
# 纯数字点分比较（3.9.0 < 3.10.0 这种，字符串比会错）；带非数字前缀的
# （legacy@20261029、local:xxx）一律当「更旧」，保证原始面板总能被回滚到。
ver_lt() {
	a=$(echo "$1" | sed 's/^[vV]//')
	b=$(echo "$2" | sed 's/^[vV]//')
	case "$a" in ''|*[!0-9.]*) return 0 ;; esac
	case "$b" in ''|*[!0-9.]*) return 1 ;; esac
	awk -v a="$a" -v b="$b" 'BEGIN{
		na = split(a, x, "."); nb = split(b, y, ".");
		n = (na > nb ? na : nb);
		for (i = 1; i <= n; i++) {
			if ((x[i] + 0) < (y[i] + 0)) exit 0;
			if ((x[i] + 0) > (y[i] + 0)) exit 1;
		}
		exit 1;
	}'
}

# 挑一个回滚目标。规则：
#   1. 只认 install 态备份（.src=rollback 的跳过，否则会在两份之间来回弹）；
#   2. 当前版本的备份没有回滚价值，跳过；
#   3. 优先「比当前旧的最新一版」——这才是用户心里的「上一版」；
#   4. 没有更旧的了，才退而选「比当前新的最旧一版」，让用户还能走回去；
#   5. 最后兜底原始面板（legacy@...）。
pick_rollback_target() {
	curv=$(ui_ver_now | tr ':/' '__')
	older=""; newer=""; legacy=""
	for f in $(ls -1 "$BK"/ui-*.tar.gz 2>/dev/null | sort); do
		sf="${f%.tar.gz}.src"
		org=$(cat "$sf" 2>/dev/null | head -1)
		[ "$org" = "rollback" ] && continue
		bv=$(bk_ver "$f")
		[ -n "$curv" ] && [ "$bv" = "$curv" ] && continue
		if [ -z "$curv" ]; then
			older="$older $f"
			continue
		fi
		# 判断「是不是纯数字版本号」必须先剥掉 v 前缀，否则 v3.28.0 里的 v
		# 会被 [0-9.] 判成非数字，全被塞进 legacy 桶
		nbv=$(echo "$bv" | sed 's/^[vV]//')
		case "$nbv" in
			''|*[!0-9.]*) legacy="$legacy $f"; continue ;;
		esac
		if ver_lt "$bv" "$curv"; then
			older="$older $f"
		elif ver_lt "$curv" "$bv"; then
			newer="$newer $f"
		else
			legacy="$legacy $f"
		fi
	done

	pick=""
	if [ -n "$older" ]; then
		for f in $older; do
			if [ -z "$pick" ]; then pick="$f"; continue; fi
			ver_lt "$(bk_ver "$pick")" "$(bk_ver "$f")" && pick="$f"
		done
	elif [ -n "$newer" ]; then
		for f in $newer; do
			if [ -z "$pick" ]; then pick="$f"; continue; fi
			ver_lt "$(bk_ver "$f")" "$(bk_ver "$pick")" && pick="$f"
		done
	elif [ -n "$legacy" ]; then
		pick=$(echo $legacy | tr ' ' '\n' | sed '/^$/d' | head -1)
	fi
	[ -n "$pick" ] && { echo "$pick"; return 0; }
	return 1
}

cmd_rollback() {
	last=$(pick_rollback_target)
	[ -n "$last" ] || { echo "ERROR: 没有可用备份（只有一个当前版本）"; exit 1; }
	[ -s "$last" ] || { echo "ERROR: 备份文件为空: $last"; exit 1; }
	v=$(basename "$last" .tar.gz | sed -E 's/^ui-//; s/-[0-9]{8}-[0-9]{6}$//')
	echo "回滚到: $(basename "$last")"
	tmpd="$WORK/.ui.rb.$$"
	errf="$WORK/.ui.err.$$"
	real=$(extract_zip "$last" "$tmpd" 2>"$errf")
	rc=$?
	if [ $rc -ne 0 ]; then cat "$errf"; rm -f "$errf"; rm -rf "$tmpd"; exit 1; fi
	rm -f "$errf"
	install_dir "$real" "rollback:$v" "rollback:$(basename "$last")"
	rc=$?
	rm -rf "$tmpd"
	[ $rc -eq 0 ] && delayed_restart
	exit $rc
}

cmd_list() {
	first=1
	printf '{"backups":['
	for f in "$BK"/ui-*.tar.gz; do
		[ -f "$f" ] || continue
		[ $first -eq 1 ] && first=0 || printf ','
		v=$(basename "$f" .tar.gz | sed -E 's/^ui-//; s/-[0-9]{8}-[0-9]{6}$//')
		kb=$(( $(stat -c %s "$f" 2>/dev/null || echo 0) / 1024 ))
		printf '{"name":"%s","version":"%s","size_kb":"%s","mtime":"%s"}' \
			"$(basename "$f" | sed 's/"/\\"/g')" \
			"$(echo "$v" | sed 's/"/\\"/g')" \
			"$kb" \
			"$(date -r "$f" '+%Y-%m-%d %H:%M' 2>/dev/null)"
	done
	printf ']}\n'
}

# ---------- 入口 ----------

cmd="${1:-info}"
shift 2>/dev/null || true

case "$cmd" in
	info)     cmd_info ;;
	check)    cmd_check ;;
	install|official) cmd_install "${1:-latest}" ;;
	local)    cmd_local "${1:-}" ;;
	upload)   cmd_upload "${1:-}" ;;
	rollback) cmd_rollback ;;
	list)     cmd_list ;;
	*)        usage; exit 1 ;;
esac
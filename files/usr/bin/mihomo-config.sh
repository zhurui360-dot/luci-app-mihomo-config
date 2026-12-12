#!/bin/sh
# mihomo-config.sh — mihomo clash 配置文件管理器
# 子命令: list / read / write / apply / delete / fetch
# 配置目录: /etc/mihomo/profiles/
# 用法(LuCI RPC / cron / 手动均可)

DIR=/etc/mihomo/profiles
mkdir -p "$DIR"

RUNTIME=/etc/mihomo/config.yaml

API=$(uci -q get mihomo_config.@mihomo_config[0].api)
SECRET=$(uci -q get mihomo_config.@mihomo_config[0].secret)
[ -z "$API" ] && API="http://127.0.0.1:9090/configs?force=true"

# secret 未配置时，从正在运行的 mihomo 配置里自动探测，免得用户手抄
detect_secret() {
    [ -f "$RUNTIME" ] || return 0
    sed -n 's/^secret:[[:space:]]*//p' "$RUNTIME" | head -1 | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'\$//"
}

[ -z "$SECRET" ] && SECRET=$(detect_secret)

# clash 配置校验：proxies / proxy-providers / proxy-groups 任一顶层段即可
is_clash() {
    grep -qE '^(proxies|proxy-providers|proxy-groups):' "$1" 2>/dev/null
}

# 自动修掉「订阅拉不到节点」的两个常见坑。两条都幂等，重复执行不会叠加。
#
#   1) global-ua —— 机场订阅按 User-Agent 协商格式：默认 UA 回 base64 的
#      v2ray 分享链接（trojan://... 一串），带 Clash UA 才回 Clash YAML。
#      没有这一行，provider 拉回来是 base64 文本，一个节点都解析不出来。
#
#   2) nameserver —— 配置里只写 https://1.1.1.1/dns-query 这类被墙 DoH 时，
#      mihomo 自己解析不了订阅域名，provider 更新报
#      "dns resolve failed / all DNS requests failed"。补两条国内 DNS 在最前面。
sanitize() {
    _f="$1"
    _tmp="$_f.sanitize.$$"
    cp "$_f" "$_tmp" || return 1

    # 1) 全局 UA（mihomo 1.18+ 支持，一次覆盖所有 proxy-providers）
    if ! grep -qE '^global-ua:' "$_tmp"; then
        { printf 'global-ua: "clash-verge/v1.7.7"\n'; cat "$_tmp"; } > "$_tmp.n"
        mv "$_tmp.n" "$_tmp"
    fi

    # 2) DNS 兜底：只处理块形式的 nameserver:，行内 [..] 形式不动。
    #    注意必须只看 nameserver 段内部 —— default-nameserver / proxy-server-nameserver
    #    通常已经配了国内 DNS，拿全文件 grep 会误判成「已经配好」而跳过。
    if grep -qE '^[[:space:]]*nameserver:[[:space:]]*$' "$_tmp" \
       && ! awk '
            /^[[:space:]]*nameserver:[[:space:]]*$/ { inblk = 1; next }
            inblk && /^[[:space:]]*[A-Za-z0-9_-]+:/ { inblk = 0 }
            inblk && /^[[:space:]]*-[[:space:]]*(223\.5\.5\.5|119\.29\.29\.29)/ { found = 1 }
            END { exit found ? 0 : 1 }
          ' "$_tmp"; then
        sed -i '/^[[:space:]]*nameserver:[[:space:]]*$/a\    - 223.5.5.5\n    - 119.29.29.29' "$_tmp"
    fi

    # 3) Web 面板 / API 兜底。
    #    机场订阅给的配置基本都只有 proxies / proxy-groups / rules，
    #    没有 external-ui，也没有 external-controller。切过去之后：
    #      - /etc/mihomo/ui 明明装着 31 个文件，面板却打不开（external-ui 空）
    #      - 插件自己的 RPC 也调不到 API（external-controller 空）
    #    缺哪条补哪条，已有的行原样保留。
    _add=""
    if ! grep -qE '^[[:space:]]*external-controller:' "$_tmp"; then
        _add="${_add}external-controller: 127.0.0.1:9090
"
    fi
    if ! grep -qE '^[[:space:]]*external-ui:' "$_tmp"; then
        _add="${_add}external-ui: ui
"
    fi
    if [ -n "$SECRET" ] && ! grep -qE '^[[:space:]]*secret:' "$_tmp"; then
        _add="${_add}secret: \"${SECRET}\"
"
    fi
    if [ -n "$_add" ]; then
        printf '%s' "$_add" > "$_tmp.n"
        cat "$_tmp" >> "$_tmp.n"
        mv "$_tmp.n" "$_tmp"
    fi

    mv "$_tmp" "$_f"
    return 0
}

# 文件名白名单：允许 UTF-8（中文/emoji/空格），只挡路径穿越、隐藏文件、控制字符。
# 别改回 grep '[A-Za-z0-9._-]' —— 机场订阅名基本带中文，那样全被拒成"非法文件名"。
valid_name() {
    case "$1" in
        ''|.*|*/*|*\\*|*\"*|*..*) return 1 ;;
    esac
    case "$1" in
        *.[yY][aA][mM][lL]|*.[yY][mM][lL]) return 0 ;;
    esac
    return 1
}

cmd="${1:-}"
shift 2>/dev/null || true

case "$cmd" in
    list)
        for f in "$DIR"/*; do
            [ -f "$f" ] || continue
            printf '%s\t%s bytes\n' "${f##*/}" "$(stat -c %s "$f" 2>/dev/null)"
        done
        ;;

    read)
        name="${1:-}"
        if ! valid_name "$name"; then echo "bad name"; exit 1; fi
        [ -f "$DIR/$name" ] || { echo "no such file"; exit 1; }
        cat "$DIR/$name"
        ;;

    write)
        # write <name> <content-file>
        name="${1:-}"
        src="${2:-}"
        if ! valid_name "$name"; then echo "bad name"; exit 1; fi
        [ -f "$src" ] || { echo "no content file"; exit 1; }
        cp "$src" "$DIR/$name" && echo "saved $name ($(stat -c %s "$DIR/$name" 2>/dev/null) bytes)"
        ;;

    apply)
        # 校验后热加载：PUT /configs?force=true，body 必须是 JSON {"path": "..."}
        # （mihomo 1.19.x 不收裸 YAML，会回 400 Body invalid）
        name="${1:-}"
        if ! valid_name "$name"; then echo "bad name"; exit 1; fi
        f="$DIR/$name"
        [ -f "$f" ] || { echo "no such file"; exit 1; }
        is_clash "$f" || { echo "not clash yaml"; exit 1; }
        # 先修 UA / DNS 两个坑，否则订阅拉回来是 base64 或者直接 EOF
        sanitize "$f"
        set -- -H 'Content-Type: application/json'
        [ -n "$SECRET" ] && set -- "$@" -H "Authorization: Bearer $SECRET"
        body=$(printf '{"path":"%s"}' "$f")
        code=$(curl -sS -o /tmp/.mihomo_apply_resp -w '%{http_code}' --max-time 30 -X PUT "$API" \
            "$@" -d "$body")
        if [ "$code" = "204" ] || [ "$code" = "200" ]; then
            # 落盘：init 脚本固定 procd -d /etc/mihomo，mihomo 只会读
            # /etc/mihomo/config.yaml。PUT /configs 只是热加载，不写盘，
            # 所以「只热加载不落盘」的话一重启就回到旧配置，切换等于白做。
            # 原 config.yaml 先留一份 .bak，免得用户手工改过的内容直接没了。
            if [ -f /etc/mihomo/config.yaml ] && ! cmp -s "$f" /etc/mihomo/config.yaml; then
                cp -f /etc/mihomo/config.yaml /etc/mihomo/config.yaml.bak 2>/dev/null
            fi
            cp -f "$f" /etc/mihomo/config.yaml 2>/dev/null
            # 记录当前生效配置，供列表区分「使用中 / 未使用」。
            # 同时记下 mihomo PID：进程重启后运行时配置会回到 config.yaml，
            # 标记里的 PID 跟当前对不上就说明标记已失效，列表那边会自动回退。
            printf '%s %s\n' "$name" "$(pidof mihomo 2>/dev/null | awk '{print $1}')" > "$DIR/.active" 2>/dev/null
            echo "applied $name (HTTP $code)"
            rm -f /tmp/.mihomo_apply_resp
        else
            echo "apply FAILED (HTTP $code): $(head -c 200 /tmp/.mihomo_apply_resp 2>/dev/null)"
            rm -f /tmp/.mihomo_apply_resp
            exit 1
        fi
        ;;

    delete)
        name="${1:-}"
        if ! valid_name "$name"; then echo "bad name"; exit 1; fi
        [ -f "$DIR/$name" ] || { echo "no such file"; exit 1; }
        rm -f "$DIR/$name" && echo "deleted $name"
        # 删掉的正是当前生效的那份，标记一并清掉
        if [ -f "$DIR/.active" ]; then
            read -r _an _ap < "$DIR/.active" 2>/dev/null
            [ "$_an" = "$name" ] && rm -f "$DIR/.active"
        fi
        ;;

    fetch)
        # fetch <name> <url> [--apply]  —— 仅命令行用，插件已不再暴露
        name="${1:-}"
        url="${2:-}"
        want_apply="${3:-}"
        if ! valid_name "$name"; then echo "bad name"; exit 1; fi
        [ -n "$url" ] || { echo "no url"; exit 1; }
        curl -sS --max-time 30 "$url" -o "$DIR/$name"
        is_clash "$DIR/$name" || { echo "fetch: not clash yaml"; rm -f "$DIR/$name"; exit 1; }
        echo "fetched $name ($(stat -c %s "$DIR/$name" 2>/dev/null) bytes)"
        [ "$want_apply" = "--apply" ] && exec "$0" apply "$name"
        ;;

    sanitize)
        # 只修配置不动运行状态，方便先看效果再 apply
        name="${1:-}"
        if ! valid_name "$name"; then echo "bad name"; exit 1; fi
        [ -f "$DIR/$name" ] || { echo "no such file"; exit 1; }
        sanitize "$DIR/$name" && echo "sanitized $name"
        ;;

    *)
        echo "usage: mihomo-config.sh list|read <name>|write <name> <file>|apply <name>|delete <name>|sanitize <name>"
        exit 1
        ;;
esac

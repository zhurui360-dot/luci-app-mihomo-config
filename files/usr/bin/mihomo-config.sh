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
        set -- -H 'Content-Type: application/json'
        [ -n "$SECRET" ] && set -- "$@" -H "Authorization: Bearer $SECRET"
        body=$(printf '{"path":"%s"}' "$f")
        code=$(curl -sS -o /tmp/.mihomo_apply_resp -w '%{http_code}' --max-time 30 -X PUT "$API" \
            "$@" -d "$body")
        if [ "$code" = "204" ] || [ "$code" = "200" ]; then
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

    *)
        echo "usage: mihomo-config.sh list|read <name>|write <name> <file>|apply <name>|delete <name>"
        exit 1
        ;;
esac

#!/bin/sh
# install.sh — 一键安装 luci-app-mihomo-config（mihomo 配置管理 + 内核下载）
#
# 用法（路由器上执行）:
#   sh install.sh
# 或者解压后进入目录执行:
#   ./install.sh
#
# 会做的事:
#   1. 清理旧版本（如果装过 misub_update 那套，一并移除）
#   2. 迁移旧的 /etc/mihomo/misub-configs 到 /etc/mihomo/profiles
#   3. 拷贝 rpcd 插件 / 脚本 / LuCI 视图 / menu / acl / uci 默认配置
#   4. 重启 rpcd，清 LuCI 索引与模块缓存
#   5. 不动 /etc/mihomo/config.yaml，不动现有内核
#
# 卸载:
#   见文件末尾注释

set -e

HERE=$(cd "$(dirname "$0")" && pwd)

# 支持两种布局: 当前目录就是包根(含 files/ htdocs/) 或上一级是包根
if [ -d "$HERE/files" ]; then
	ROOT="$HERE"
elif [ -d "$HERE/../files" ]; then
	ROOT=$(cd "$HERE/.." && pwd)
else
	echo "ERROR: 找不到 files/ 目录，请在解压后的包目录里执行" >&2
	exit 1
fi

echo "== 安装源: $ROOT"

need() { [ -e "$1" ] || { echo "ERROR: 缺少 $1" >&2; exit 1; }; }
need "$ROOT/files/usr/bin/mihomo-config.sh"
need "$ROOT/files/usr/bin/mihomo-kernel.sh"
need "$ROOT/files/usr/bin/mihomo-dashboard.sh"
need "$ROOT/files/usr/libexec/rpcd/luci.mihomo_config"
need "$ROOT/files/usr/share/luci/menu.d/luci-app-mihomo-config.json"
need "$ROOT/files/usr/share/rpcd/acl.d/luci-app-mihomo-config.json"
need "$ROOT/htdocs/luci-static/resources/view/mihomo_config.js"

# ---- 清理旧版（misub_update 时代）----
OLD=0
for f in /usr/bin/misub-manager.sh /usr/bin/misub-kernel.sh \
         /usr/libexec/rpcd/luci.misub_update \
         /usr/share/luci/menu.d/luci-app-misub-update.json \
         /usr/share/rpcd/acl.d/luci-app-misub-update.json \
         /www/luci-static/resources/view/misub_update.js \
         /etc/config/misub_update; do
	if [ -e "$f" ]; then
		rm -f "$f"
		OLD=1
		echo "   移除旧文件 $f"
	fi
done
if [ "$OLD" = "1" ]; then
	echo "== 已清理旧版本"
else
	echo "== 无旧版本残留"
fi

# ---- 迁移旧配置目录 ----
if [ -d /etc/mihomo/misub-configs ]; then
	mkdir -p /etc/mihomo/profiles
	for f in /etc/mihomo/misub-configs/*; do
		[ -f "$f" ] || continue
		b=$(basename "$f")
		[ -e "/etc/mihomo/profiles/$b" ] || cp -f "$f" "/etc/mihomo/profiles/$b"
	done
	echo "== 已迁移 /etc/mihomo/misub-configs -> /etc/mihomo/profiles"
	echo "   旧目录保留着，确认没问题后可 rm -rf /etc/mihomo/misub-configs"
fi

mkdir -p /usr/bin /usr/libexec/rpcd /usr/share/luci/menu.d /usr/share/rpcd/acl.d \
	/etc/config /www/luci-static/resources/view /etc/mihomo/profiles

# busybox 没有 install 命令，用 cp + chmod
put() { # put <src> <dst> <mode>
	cp -f "$1" "$2" || { echo "ERROR: 拷贝 $1 失败" >&2; exit 1; }
	chmod "$3" "$2"
}

echo "== 拷贝文件"
put "$ROOT/files/usr/bin/mihomo-config.sh"  /usr/bin/mihomo-config.sh  755
put "$ROOT/files/usr/bin/mihomo-kernel.sh"  /usr/bin/mihomo-kernel.sh  755
put "$ROOT/files/usr/bin/mihomo-dashboard.sh" /usr/bin/mihomo-dashboard.sh 755
put "$ROOT/files/usr/libexec/rpcd/luci.mihomo_config" /usr/libexec/rpcd/luci.mihomo_config 755
put "$ROOT/files/usr/share/luci/menu.d/luci-app-mihomo-config.json" /usr/share/luci/menu.d/luci-app-mihomo-config.json 644
put "$ROOT/files/usr/share/rpcd/acl.d/luci-app-mihomo-config.json"  /usr/share/rpcd/acl.d/luci-app-mihomo-config.json  644
put "$ROOT/htdocs/luci-static/resources/view/mihomo_config.js" /www/luci-static/resources/view/mihomo_config.js 644

# 不覆盖用户已有 uci 配置
if [ -f /etc/config/mihomo_config ]; then
	echo "== /etc/config/mihomo_config 已存在，保留"
else
	put "$ROOT/files/etc/config/mihomo_config" /etc/config/mihomo_config 644
	echo "== 已写入 /etc/config/mihomo_config"
fi

echo "== 语法检查"
sh -n /usr/libexec/rpcd/luci.mihomo_config && echo "   rpcd 插件 OK"
sh -n /usr/bin/mihomo-config.sh && echo "   config 脚本 OK"
sh -n /usr/bin/mihomo-kernel.sh && echo "   kernel 脚本 OK"
sh -n /usr/bin/mihomo-dashboard.sh && echo "   dashboard 脚本 OK"

echo "== 重启 rpcd，清 LuCI 缓存"
/etc/init.d/rpcd restart >/dev/null 2>&1 || true
rm -f /tmp/luci-indexcache* 2>/dev/null || true
rm -rf /tmp/luci-modulecache 2>/dev/null || true

sleep 1
if ubus list 2>/dev/null | grep -q '^luci.mihomo_config$'; then
	echo "== ubus 服务已注册"
else
	echo "WARN: ubus 未看到 luci.mihomo_config，试试手动: /etc/init.d/rpcd restart" >&2
fi

cat <<EOF

== 安装完成
   入口: 服务 → mihomo 管理   (或 /cgi-bin/luci/admin/services/mihomo_config)

   命令行:
     /usr/bin/mihomo-kernel.sh info              # 当前内核 + 架构
     /usr/bin/mihomo-kernel.sh check             # 最新正式版
     /usr/bin/mihomo-kernel.sh install release   # 装最新正式版内核
     /usr/bin/mihomo-kernel.sh install alpha     # 装最新测试版(alpha)
     /usr/bin/mihomo-kernel.sh mirror <url>      # 从镜像装
     /usr/bin/mihomo-kernel.sh rollback          # 回滚

     /usr/bin/mihomo-dashboard.sh info           # 当前面板版本
     /usr/bin/mihomo-dashboard.sh check          # 最新面板版本
     /usr/bin/mihomo-dashboard.sh install latest # 下载并安装最新面板
     /usr/bin/mihomo-dashboard.sh rollback       # 面板回滚
     /usr/bin/mihomo-dashboard.sh list           # 面板备份列表
     (面板界面只有「检查最新版 / 下载并安装最新版 / 回滚面板」;
      install <tag> / upload / local 属命令行兜底, GitHub 不可达时才用)

   目录:
     配置文件: /etc/mihomo/profiles/
     内核备份: /etc/mihomo/kernel-backup/
     下载缓存: /etc/mihomo/kernel-downloads/
     面板目录: /etc/mihomo/ui/          (由 config.yaml 的 external-ui 决定)
     面板备份: /etc/mihomo/ui-backup/   (tar.gz)
     面板记录: /etc/mihomo/dashboard-meta

   卸载:
     rm -f /usr/bin/mihomo-config.sh /usr/bin/mihomo-kernel.sh \\
           /usr/bin/mihomo-dashboard.sh \\
           /usr/libexec/rpcd/luci.mihomo_config \\
           /usr/share/luci/menu.d/luci-app-mihomo-config.json \\
           /usr/share/rpcd/acl.d/luci-app-mihomo-config.json \\
           /www/luci-static/resources/view/mihomo_config.js \\
           /etc/config/mihomo_config
     /etc/init.d/rpcd restart

EOF

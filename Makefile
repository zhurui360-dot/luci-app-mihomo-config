include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-mihomo-config
PKG_VERSION:=0.0.004
PKG_RELEASE:=1
PKG_LICENSE:=MIT
PKG_MAINTAINER:=zhurui360
PKG_URL:=https://github.com/zhurui360-dot/luci-app-mihomo-config

include $(INCLUDE_DIR)/package.mk

define Package/$(PKG_NAME)
  SECTION:=luci
  CATEGORY:=LuCI
  TITLE:=LuCI Support - mihomo Config Manager
  DEPENDS:=+curl +ca-bundle
endef

define Package/$(PKG_NAME)/description
  LuCI app: manage multiple local mihomo clash config files -
  view, edit, upload, delete, and switch between them with
  zero-downtime hot reload (PUT /configs via REST API).
  Also provides mihomo start/stop/restart and autostart toggles,
  plus one-click online download / upgrade / rollback of the
  mihomo core binary from GitHub releases (auto architecture
  detection, mirror fallback, backup before replacing). The core
  picker only chooses a channel - release (latest tag) or alpha
  (rolling prerelease) - no version list.
  Also manages the zashboard web panel: latest-version check,
  download / upgrade of the newest release, backup and rollback
  of the external-ui directory.
  Architecture detection is hardened for ARM: it reads
  DISTRIB_ARCH from /etc/openwrt_release (iStoreOS/OpenWrt), falls
  back to opkg, board name and uname, then inspects VFP/NEON
  capability and the musl loader name to pick between linux-arm64,
  linux-armv7 and softfloat linux-armv6, so armv7 boxes without VFP
  no longer get an illegal-instruction binary. x86_64 archives are
  also filtered by AVX2/AVX512 support.
  quick-install.sh ships alongside: one command detects the device,
  installs the plugin, then pulls the right mihomo core and the
  newest zashboard panel automatically.
endef

define Build/Prepare
endef

define Package/$(PKG_NAME)/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) ./files/usr/bin/mihomo-config.sh $(1)/usr/bin/
	$(INSTALL_BIN) ./files/usr/bin/mihomo-kernel.sh $(1)/usr/bin/
	$(INSTALL_BIN) ./files/usr/bin/mihomo-dashboard.sh $(1)/usr/bin/

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/etc/config/mihomo_config $(1)/etc/config/mihomo_config

	$(INSTALL_DIR) $(1)/usr/libexec/rpcd
	$(INSTALL_BIN) ./files/usr/libexec/rpcd/luci.mihomo_config $(1)/usr/libexec/rpcd/luci.mihomo_config

	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d
	$(INSTALL_CONF) ./files/usr/share/luci/menu.d/luci-app-$(PKG_NAME).json $(1)/usr/share/luci/menu.d/luci-app-$(PKG_NAME).json

	$(INSTALL_DIR) $(1)/usr/share/rpcd/acl.d
	$(INSTALL_CONF) ./files/usr/share/rpcd/acl.d/luci-app-$(PKG_NAME).json $(1)/usr/share/rpcd/acl.d/luci-app-$(PKG_NAME).json

	$(INSTALL_DIR) $(1)/www/luci-static/resources/view
	$(INSTALL_DATA) ./htdocs/luci-static/resources/view/mihomo_config.js $(1)/www/luci-static/resources/view/mihomo_config.js
endef

define Package/$(PKG_NAME)/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	/etc/init.d/rpcd restart >/dev/null 2>&1
	rm -f /tmp/luci-indexcache* 2>/dev/null
	rm -rf /tmp/luci-modulecache 2>/dev/null

	# 让浏览器重新加载前端资源。
	# LuCI 给每个 view 的 URL 拼的是 ?v=<resource_version>，而这个版本串取自
	# 主题目录下的 js-version 静态文件（argon 主题就是 /www/luci-static/argon/js-version）。
	# 覆盖 mihomo_config.js 本身不会改变它，用户装完新版本还会看到旧页面，
	# 所以这里把各主题的 js-version 一起刷新，强制浏览器重新拉资源。
	for _jv in /www/luci-static/*/js-version; do
		[ -f "$$_jv" ] && printf '%s' "$$(date +%s)" > "$$_jv" 2>/dev/null
	done
}
exit 0
endef

$(eval $(call BuildPackage,$(PKG_NAME)))

luci-app-mihomo-config 0.0.001
==============================

一键安装(推荐):
  wget -O - https://raw.githubusercontent.com/zhurui360-dot/luci-app-mihomo-config/main/quick-install.sh | sh

  或者拉下仓库后本地跑:
    ./quick-install.sh                 # 插件 + 最新内核 + 最新面板，一步到位
    ./quick-install.sh --check         # 只体检，不改系统
    ./quick-install.sh --channel alpha # 内核走测试版通道
    ./quick-install.sh --no-core       # 只装插件
    ./quick-install.sh --offline DIR   # 离线：从 DIR 里的 .gz/.zip 装
    ./quick-install.sh --proxy http://127.0.0.1:7890

  quick-install.sh 会:
    1. 识别设备(发行版 / 架构 / ARM 浮点 ABI / 包管理器 / 剩余空间)
    2. 检查并补装依赖(curl unzip gzip tar ca-bundle)
    3. 装插件本体，顺手清理旧版 misub_update 并迁移旧配置
    4. 自动下载安装匹配本机架构的 mihomo 内核(release / alpha)
    5. 自动下载安装最新 zashboard 面板
    6. 只在完全没有配置时生成一份最小 config.yaml
    7. 重启 rpcd、清 LuCI 缓存、跑完整自检

  幂等：重复执行不会覆盖你的 config.yaml / profiles/，不会堆重复备份。

只装插件(不想让它动内核):
  解压后进入目录执行  sh install.sh

安装包(dist/ 下, 按系统包管理器选):
  luci-app-mihomo-config_0.0.001-r1_all.ipk   opkg   (OpenWrt 24.10 及更早 / 老 iStoreOS)
  luci-app-mihomo-config-0.0.001-r1.apk      apk    (OpenWrt 25.12+ / iStoreOS apk 分支)

  判断自己属于哪种:
    command -v apk >/dev/null && echo apk || echo opkg

  装(推荐 Release 直链, 固定版本 + sha256, 不受 main 后续提交影响):
    Release: https://github.com/zhurui360-dot/luci-app-mihomo-config/releases/tag/v0.0.001

    # opkg
    wget -O /tmp/a.ipk https://github.com/zhurui360-dot/luci-app-mihomo-config/releases/download/v0.0.001/luci-app-mihomo-config_0.0.001-r1_all.ipk
    opkg install /tmp/a.ipk

    # apk
    wget -O /tmp/a.apk https://github.com/zhurui360-dot/luci-app-mihomo-config/releases/download/v0.0.001/luci-app-mihomo-config-0.0.001-r1.apk
    apk add --allow-untrusted /tmp/a.apk

  或者走 raw(dist/ 下留了同样的文件):
    https://raw.githubusercontent.com/zhurui360-dot/luci-app-mihomo-config/main/dist/luci-app-mihomo-config_0.0.001-r1_all.ipk
    https://raw.githubusercontent.com/zhurui360-dot/luci-app-mihomo-config/main/dist/luci-app-mihomo-config-0.0.001-r1.apk

  --allow-untrusted 必须加: 本包没用 OpenWrt 官方私钥签名。

  包是纯 shell + JS, 架构无关(ipk 记 all, apk 记 noarch), 不用挑架构。
  包只带插件本体; 内核和面板仍然:
    mihomo-kernel.sh install release
    mihomo-dashboard.sh install latest

  apk 格式没有 conffiles, apk del 会连 /etc/config/mihomo_config 一起删;
  opkg 会保留。

入口:
  服务 -> mihomo 管理
  /cgi-bin/luci/admin/services/mihomo_config

功能:
  - 多份 mihomo YAML 的查看 / 编辑 / 上传 / 一键切换(PUT /configs 热加载不断流)
  - mihomo 启停 / 重启 / 开机自启
  - 内核在线下载 / 升级 / 回滚
      * 下拉只选通道: 正式版(release)= 最新 vX.Y.Z, 测试版(alpha)= 滚动预发布
      * 不列出具体版本号, 点一次就是该通道当前最新
      * 也可直接上传本机内核文件(.gz 或裸二进制)离线安装
      * 自动识别架构, GitHub + 镜像兜底, 安装前自动备份
  - zashboard 面板(Web 控制台)在线下载 / 升级 / 回滚
      * 只装 GitHub 最新正式版, 没有版本下拉, 也不支持本地上传
      * 取 dist-no-fonts.zip(不带字体, 体积最小, 字体走浏览器)
      * 装前自动备份旧面板(tar.gz), 回滚按版本号往下走, 不会来回弹
      * 同版本同内容(md5)的备份自动复用, 不重复吃 overlay
      * 面板目录由 config.yaml 的 external-ui 决定, 默认 /etc/mihomo/ui
  - 查版本不碰 api.github.com
      * 匿名 API 只有 60 次/小时, 点几下就 403 rate limit, 镜像救不了
      * 改用 releases/latest 的 302 Location 取 tag,
        releases/expanded_assets/<tag> 的 HTML 取资源名, 零配额

架构支持(0.0.001 强化 ARM):
  识别顺序: /etc/openwrt_release 的 DISTRIB_ARCH
         -> opkg print-architecture
         -> /tmp/sysinfo/board_name 关键词
         -> uname -m

  映射到 mihomo release 归档:

    x86_64     linux-amd64-v1 / v2 / compatible（按 CPU 的 AVX2/AVX512 能力裁剪，
               老 Atom 不会误装 v3 包然后 SIGILL）
    i386       linux-386

    aarch64*   linux-arm64
               （arm64 ABI 强制硬浮点，无浮点变体）

    armv7 系   linux-armv7，退 linux-armv6
               arm_cortex-a5/a7/a8/a9/a12/a15/a17、arm_mpcore、
               以及 arm_cortex-a53/a55/a72/a73/a76/a78（64 位核跑 32 位系统）
               软浮点设备（无 VFP / ld-musl-arm.so.1）自动改走 linux-armv6

    armv6 系   linux-armv6，退 linux-armv5
               arm_arm1176*、arm_arm11*、arm_bcm2708/2835、arm_armv6*

    armv5 系   linux-armv6 / linux-armv5
               arm_arm926*、arm_xscale、arm_920t/926t、arm_armeb

    其它 arm_ linux-armv7（软浮点则 armv6）

    MIPS       linux-mipsle-softfloat / hardfloat、linux-mips-*、
               linux-mips64le、linux-mips64
    RISC-V     linux-riscv64
    LoongArch  linux-loong64-abi1 / abi2

  浮点能力判定: /proc/cpuinfo 的 Features(vfp/vfpv3/vfpv4/neon)
              -> /lib/ld-musl-armhf.so.1(硬) vs ld-musl-arm.so.1(软)
              -> /lib/ld-linux-armhf.so.3

  自查命令: mihomo-kernel.sh info   (含 arch / arch_desc / candidates)
            sh tools/arm_matrix_test.sh  (26 条架构映射断言，离线可跑)

命令行:
  /usr/bin/mihomo-kernel.sh info                 # 架构识别 + 内核状态
  /usr/bin/mihomo-kernel.sh check
  /usr/bin/mihomo-kernel.sh install release      # 装最新正式版
  /usr/bin/mihomo-kernel.sh install alpha        # 装最新测试版(alpha)
  /usr/bin/mihomo-kernel.sh install v1.19.33     # 也可指定具体 tag
  /usr/bin/mihomo-kernel.sh mirror <ver> <url>
  /usr/bin/mihomo-kernel.sh local /path/to/mihomo.gz
  /usr/bin/mihomo-kernel.sh rollback
  /usr/bin/mihomo-kernel.sh list

  /usr/bin/mihomo-dashboard.sh info              # 当前面板版本 + 目录
  /usr/bin/mihomo-dashboard.sh check             # 最新面板版本
  /usr/bin/mihomo-dashboard.sh install latest    # 装最新面板(界面走这条)
  /usr/bin/mihomo-dashboard.sh install v3.29.0   # 命令行装指定版本
  /usr/bin/mihomo-dashboard.sh upload dist.zip   # 装 /etc/luci-uploads 里的包(仅命令行)
  /usr/bin/mihomo-dashboard.sh local /path/x.zip # 装本地路径的包(仅命令行)
  /usr/bin/mihomo-dashboard.sh rollback          # 回滚到上一版面板
  /usr/bin/mihomo-dashboard.sh list              # 备份列表(JSON)
  注: 面板界面只提供「检查最新版 / 下载并安装最新版 / 回滚面板」三个动作,
      指定版本和本地上传只在命令行留作 GitHub 不可达时的兜底。

目录:
  主配置:   /etc/mihomo/config.yaml  (quick-install 不覆盖已有文件)
  配置文件: /etc/mihomo/profiles/
  内核备份: /etc/mihomo/kernel-backup/  (59MB/份, 同 md5 自动复用, 最多留 3 份)
  下载缓存: /etc/mihomo/kernel-downloads/
  上传中转: /etc/luci-uploads/  (cgi-io 唯一可写目录, 装完即删)
  面板目录: /etc/mihomo/ui/          (config.yaml 里 external-ui: ui)
  面板备份: /etc/mihomo/ui-backup/   (tar.gz, install 留 4 份 / rollback 留 1 份)
  面板记录: /etc/mihomo/dashboard-meta
  面板缓存: /etc/mihomo/ui-downloads/

文件名(0.0.002 起允许中文):
  允许: 中文 / 空格 / emoji, 例如 定制4机场-nikki-core.yaml
  拒绝: ../x.yaml  /etc/x.yaml  a\b.yaml   路径穿越
        .hidden.yaml  a..b.yaml            隐藏文件, 列表不显示
        x"y.yaml                           双引号会破坏 apply 的 JSON body
  校验: valid_name() 在 luci.mihomo_config 和 mihomo-config.sh 各一份, 必须同步改
  历史坑: 0.0.001 用 grep -Eq '^[A-Za-z0-9._-]+\.ya?ml$', 中文名直接报
          "上传失败: 非法文件名"。机场订阅名基本带中文, 别改回去。
          现在用 shell case: 少一次 fork, 且逐字节匹配不看 locale。

性能(0.0.001 已优化, 别改回去):
  现象: LuCI 页面首屏要 1.7 秒
  根因: busybox 的 `wc -c < file` 会流式读完整个文件。
        stat -c %s 是 0.00s, wc -c < 62MB内核 是 1.03s。
        kernel_backups 对每份 62MB 备份都 wc 一遍 -> 2.03s
        kernel_info 额外 md5sum 整份内核           -> 1.67s
  修复:
    1. 所有 wc -c < "$f" 换成 stat -c %s "$f"  (mihomo-kernel.sh 里有 fsize() 助手)
    2. bin_md5s 用 路径|size|mtime 做 key 缓存到 /tmp/.mihomo-md5cache
    3. 版本号优先读 /etc/mihomo/kernel-backup/last-install, 不 exec 内核跑 -v
    4. 顶层 mkdir -p 先判断目录存在; last_bk 用 glob 代替 ls|sort|tail
  效果: 首屏 1.7s -> 0.11s (冷启动 0.52s)
  排查: ubus call luci.mihomo_config <method> '{}' 配 /usr/bin/time -f "%e s" 逐项量

卸载:
  rm -f /usr/bin/mihomo-config.sh /usr/bin/mihomo-kernel.sh \
        /usr/bin/mihomo-dashboard.sh \
        /usr/libexec/rpcd/luci.mihomo_config \
        /usr/share/luci/menu.d/luci-app-mihomo-config.json \
        /usr/share/rpcd/acl.d/luci-app-mihomo-config.json \
        /www/luci-static/resources/view/mihomo_config.js \
        /etc/config/mihomo_config
  /etc/init.d/rpcd restart
  (内核、面板、/etc/mihomo 下的配置与备份不会自动删，需要的话自行 rm -rf)
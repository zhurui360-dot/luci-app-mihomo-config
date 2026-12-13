# luci-app-mihomo-config

OpenWrt / iStoreOS 上的 mihomo（Clash.Meta）管理插件。装完之后在 LuCI 里能管理多份配置、启停内核、在线升级内核、在线升级 Web 面板。

配置不会写？配套一个网页生成器 <https://seagull.985.us.ci>，填个订阅链接出 `config.yaml`，
下载后拖进插件就完事 —— 见「[配置从哪来：配合 Seagull YAML Studio](#配置从哪来配合-seagull-yaml-studio)」。

## 界面

一屏四块，从上到下按「你现在要看什么」排：

| 区块 | 内容 |
|---|---|
| 状态条 | 运行状态、PID、内核版本、启动 / 停止 / 重启、开机自启开关 |
| **配置文件**（首屏第一位） | 当前生效配置、拖拽上传、文件列表（编辑 / 下载 / 切换 / 删除）、内置编辑器 |
| 内核 | 版本、架构、在线升级、本地上传、回滚 |
| Web 面板 | zashboard 版本、在线升级、回滚 |

配置文件是唯一每天都要碰的东西，所以放在最前面 —— 进页面不用滚、不用切 tab，
当前跑的是哪份、还有哪几份、想换哪份，一眼看完。内核和面板是低频操作，宽屏下并排沉到下面。

编辑器带行号槽，`Ctrl+S` 保存、`Ctrl+Shift+S` 保存并热加载、`Esc` 关闭；
文件名下面用 `≡` 标出「内容与哪份配置相同」（重启后 mihomo 只认 `config.yaml`，来源会丢）。

每行都有「下载」，点了直接把配置存到本机，文件名原样保留（含中文）。实现上走
`blob` 这个 ubus 方法拿 base64 再在浏览器里拼 Blob —— 配置文件在
`/etc/mihomo/profiles/` 下，不在 uhttpd 文档根里，没法直接给个链接点开；
走 ubus 也就顺带复用了已有的 ACL，不用另起一个 CGI。

> 编码器是三级兜底：`base64` 命令 → `openssl base64 -A` → 纯 awk 实现。
> iStoreOS 上实测 `base64` 命令没装、busybox 也没编这个 applet，只有 openssl。

## 配置从哪来：配合 Seagull YAML Studio

`config.yaml` 不用一行行手写。配套的生成器在这：

**<https://seagull.985.us.ci>** —— Seagull YAML Studio

纯前端单页，不用装、不用登录、不用把订阅交给任何人：所有解析和 YAML 生成都在你浏览器里跑，
订阅地址只存在本地 `localStorage`，页脚原话「不上传任何订阅」。

### 从订阅到跑起来，五步

1. 打开 <https://seagull.985.us.ci>，右上角点 **⚡ 一键生成**
2. 填机场订阅地址，拉取方式选 **provider**（理由见下），「生成配置 →」
3. 点 **下载 config.yaml**
4. 回到 LuCI「服务 → Mihomo」→ 配置文件 → 把 `config.yaml` 拖进拖拽区
   （或点上传区选文件）。**「保存为」留空就用原文件名**
5. 列表里点这份配置的 **切换**

「切换」是先 `PUT /configs` 热加载（不断流），成功后把文件拷成 `/etc/mihomo/config.yaml` ——
所以重启后还是它，不会变回老配置。原来那份不会被删，点它的「切换」随时换回来。

> 上传同名文件会**直接覆盖**，没有二次确认。profiles 里已经有 `config.yaml` 的话，
> 建议在第 4 步的「保存为」里改成能认出来的名字，比如 `seagull-花云.yaml`。
> 中文、空格、emoji 都合法，只挡路径穿越和双引号（见「文件名规则」）。

### provider 还是 inline

| 模式 | 谁去拉订阅 | 什么时候用 |
|---|---|---|
| **provider** | mihomo 核心自己拉，按 `interval` 定时更新 | 路由器上的默认选择。节点跟着机场更新走，不用隔几天重新生成一遍 |
| inline | 浏览器拉下来解析，节点写死进 `proxies` | 想在生成器里先看到节点列表、挑节点、改名时用；机场按 UA 拦或没给 CORS 头就拉不动 |

选 provider 之后，生成的 YAML 里 **`proxies` 段是空的**，这是正常的 ——
节点由 `proxy-providers` 运行时拉取。别以为生成失败，又去重下一遍。

### 生成器管不到的，插件在切换时补上

生成器只管出一份「能跑」的 YAML，跟路由器环境相关的那几行由插件在 `apply` 里补
（`mihomo-config.sh` 的 `sanitize`，幂等：缺哪补哪，已有的行原样不动）：

| 补什么 | 不补会怎样 |
|---|---|
| `global-ua: "clash-verge/v1.7.7"` | 机场按 User-Agent 协商格式，默认 UA 回 base64 的 v2ray 链接，provider 一个节点都解析不出来 |
| `external-controller: 127.0.0.1:9090` | 插件调不到 mihomo 的 API，切配置、查状态、看流量全废 |
| `external-ui: ui` | `/etc/mihomo/ui` 里面板文件装着，页面照样 404 |
| `nameserver` 里补 `223.5.5.5` / `119.29.29.29` | DNS 段只有被墙的 DoH 时，mihomo 自己解析不了订阅域名，provider 更新报 `dns resolve failed` |

`secret` 只在你 UCI 里配了才补，没配就不动 —— 补一个空 secret 反而会跟面板对不上。

### 路由器上要复查的两个默认值

生成器的默认值是按**桌面端 TUN** 调的，搬到 OpenWrt 上这两处按你的用法看一眼：

| 位置 | 默认 | 路由器上怎么办 |
|---|---|---|
| 08 高级 / TUN | 开启 | 用 `redirect` / `tproxy` 透明代理、或者只想让 LAN 设备手动指代理的话，**关掉**。开着 TUN 又没配好路由，容易跟 `fw4` 打架 |
| 06 DNS / 监听 | `0.0.0.0:1053` | 跟你 `dnsmasq` 上游指过来的地址保持一致（常见是 `127.0.0.1:1053`）。别改成 `:53` 去跟 dnsmasq 抢端口 |

拿不准就照默认往下跑，不会炸，只是不一定最优。改完记得重新生成、重新下载、重新上传。

### 工程怎么存

生成器把设置全放浏览器本地，换设备或清缓存就没了。三条路：

- **导出工程** → `seagull-project.json`，最稳，换机器导回去就行
- **分享链接** → 把整份工程编码进 URL 的 `#c=` 后面，粘到别的浏览器打开就是同一套配置；
  超过 8000 字符页面会提示链接可能被截断，那种情况改走导出工程
- 配置文件本身也在 `profiles/` 里躺着，插件页每行都有「下载」，可以随手存一份到电脑

> 工程文件和分享链接里**含订阅地址**，别往公开的地方贴。

## 一键安装

```sh
wget -O - https://raw.githubusercontent.com/zhurui360-dot/luci-app-mihomo-config/main/quick-install.sh | sh
```

它会自己做完这些事：

1. **识别设备** —— 发行版、CPU 架构（含 ARM 浮点 ABI 变体）、包管理器、剩余空间
2. **补依赖** —— `curl unzip gzip tar ca-bundle`，按 `apk` / `opkg` 自动选
3. **装插件** —— 顺手清理旧版 `misub_update`，迁移旧配置目录
4. **装内核** —— 自动下载匹配本机架构的 mihomo 二进制
5. **装面板** —— 自动下载 zashboard 最新版
6. **生成配置** —— 只在完全没有 `config.yaml` 时生成一份能跑的最小配置
7. **自检** —— 逐项检查并打印结果

幂等，重复跑不会覆盖你的 `config.yaml` / `profiles/`，也不会堆重复备份。

### 参数

```sh
./quick-install.sh                 # 插件 + 内核 + 面板
./quick-install.sh --check         # 只体检，不改系统
./quick-install.sh --channel alpha # 内核走测试版通道
./quick-install.sh --no-core       # 只装插件
./quick-install.sh --no-ui         # 不装面板
./quick-install.sh --offline DIR   # 离线：从 DIR 里的 .gz/.zip 装
./quick-install.sh --proxy URL     # 走代理下载
```

## 安装包

两种格式，按你系统的包管理器选。**推荐走 Release 直链**（带 sha256 校验，不会被 main 分支的后续提交影响）：

```sh
# apk 系统
wget -O /tmp/a.apk https://github.com/zhurui360-dot/luci-app-mihomo-config/releases/download/v0.0.009/luci-app-mihomo-config-0.0.009-r1.apk
apk add --allow-untrusted /tmp/a.apk

# opkg 系统
wget -O /tmp/a.ipk https://github.com/zhurui360-dot/luci-app-mihomo-config/releases/download/v0.0.009/luci-app-mihomo-config_0.0.009-r1_all.ipk
opkg install /tmp/a.ipk
```

Release 页：https://github.com/zhurui360-dot/luci-app-mihomo-config/releases/tag/v0.0.009

仓库 `dist/` 下也留了一份同样的文件，可以直接 raw 下载：

| 文件 | 适用 | 安装 |
|---|---|---|
| `luci-app-mihomo-config_0.0.009-r1_all.ipk` | opkg（OpenWrt 24.10 及更早、老 iStoreOS） | `opkg install` |
| `luci-app-mihomo-config-0.0.009-r1.apk` | apk-tools v3（OpenWrt 25.12+、iStoreOS apk 分支） | `apk add` |

怎么判断自己是哪种：

```sh
command -v apk >/dev/null && echo apk || echo opkg
```

装之前先看架构，本包是纯 shell + JS，架构无关（ipk 记 `all`，apk 记 `noarch`），不用挑。

```sh
# opkg
wget -O /tmp/luci-app-mihomo-config.ipk \
  https://raw.githubusercontent.com/zhurui360-dot/luci-app-mihomo-config/main/dist/luci-app-mihomo-config_0.0.009-r1_all.ipk
opkg install /tmp/luci-app-mihomo-config.ipk

# apk
wget -O /tmp/luci-app-mihomo-config.apk \
  https://raw.githubusercontent.com/zhurui360-dot/luci-app-mihomo-config/main/dist/luci-app-mihomo-config-0.0.009-r1.apk
apk add --allow-untrusted /tmp/luci-app-mihomo-config.apk
```

`--allow-untrusted` 是必须的：本包没有用 OpenWrt 官方私钥签名，apk 只认它 `keys/` 里的公钥，未签名包必须显式放行。

装完 `/etc/init.d/rpcd restart`（post-install 已经做了），刷新 LuCI 就能看到「服务 → Mihomo」。

包只带插件本体，内核和面板仍然用脚本装：

```sh
mihomo-kernel.sh install release
mihomo-dashboard.sh install latest
```

注意 apk 格式没有 `conffiles` 概念，`apk del` 会把 `/etc/config/mihomo_config` 一起删掉；opkg 则会保留。

## 功能

- 多份 mihomo YAML 的查看 / 编辑 / 上传 / 下载 / 一键切换（`PUT /configs` 热加载不断流）
- 切换时自动补 `global-ua` / `external-controller` / `external-ui` / 国内 DNS，机场订阅直接能用
- 配套网页生成器 [Seagull YAML Studio](https://seagull.985.us.ci)，订阅链接一键出配置
- mihomo 启停 / 重启 / 开机自启
- 内核在线下载 / 升级 / 回滚，只选通道：`release`（最新 `vX.Y.Z`）或 `alpha`（滚动预发布）
- zashboard 面板在线下载 / 升级 / 回滚，只装最新正式版
- 查版本不碰 `api.github.com`（匿名只有 60 次/小时），改读 302 Location 和 expanded_assets HTML，零配额

## 架构支持

`mihomo` 官方只发 `linux-amd64` / `linux-arm64` / `linux-armv7` / `linux-armv6` / `linux-armv5` 等固定几种包。插件按下面的顺序识别设备再映射：

```
/etc/openwrt_release 的 DISTRIB_ARCH
  → opkg print-architecture
    → /tmp/sysinfo/board_name 关键词
      → uname -m
```

| 设备架构 | 装的包 | 备注 |
|---|---|---|
| `x86_64` | `linux-amd64-v1/v2/compatible` | 按 CPU 的 AVX2/AVX512 能力裁剪，老 Atom 不会误装 v3 然后 SIGILL |
| `i386` | `linux-386` | |
| `aarch64*` | `linux-arm64` | arm64 ABI 强制硬浮点，无浮点变体 |
| `arm_cortex-a5/a7/a8/a9/a12/a15/a17`、`arm_mpcore` | `linux-armv7` → `linux-armv6` | |
| `arm_cortex-a53/a55/a72/a73/a76/a78` | `linux-armv7` → `linux-armv6` | 64 位核跑 32 位系统（如 rk3328 32 位固件） |
| `arm_arm1176*`、`arm_arm11*`、`arm_bcm2708/2835`、`arm_armv6*` | `linux-armv6` → `linux-armv5` | |
| `arm_arm926*`、`arm_xscale`、`arm_920t/926t`、`arm_armeb` | `linux-armv6` → `linux-armv5` | |
| 其它 `arm_*` | `linux-armv7` → `linux-armv6` | 软浮点则直接走 `armv6` |
| `mipsel_*` / `mips_*` | `linux-mipsle-*` / `linux-mips-*` | softfloat / hardfloat 都列 |
| `mips64el_*` / `mips64_*` | `linux-mips64le` / `linux-mips64` | |
| `riscv64*` | `linux-riscv64` | |
| `loongarch64*` | `linux-loong64-abi1/abi2` | |

浮点能力判定（决定 armv7 还是软浮点 armv6）：

```
/proc/cpuinfo 的 Features（vfp / vfpv3 / vfpv4 / neon）
  → /lib/ld-musl-armhf.so.1（硬）vs /lib/ld-musl-arm.so.1（软）
    → /lib/ld-linux-armhf.so.3
```

自查：

```sh
mihomo-kernel.sh info      # arch / arch_desc / candidates
sh tools/arm_matrix_test.sh   # 26 条架构映射断言，离线可跑
GITHUB_TOKEN=ghp_xxx python tools/make_release.py   # 建 Release 并上传 dist/ 下的包
```

## 命令行

```sh
# 内核
mihomo-kernel.sh info
mihomo-kernel.sh check
mihomo-kernel.sh install release      # 最新正式版
mihomo-kernel.sh install alpha        # 最新测试版
mihomo-kernel.sh install v1.19.33     # 指定 tag
mihomo-kernel.sh mirror <ver> <url>
mihomo-kernel.sh local /path/mihomo.gz
mihomo-kernel.sh rollback
mihomo-kernel.sh list

# 面板
mihomo-dashboard.sh info
mihomo-dashboard.sh check
mihomo-dashboard.sh install latest
mihomo-dashboard.sh install v3.29.0
mihomo-dashboard.sh upload dist.zip
mihomo-dashboard.sh local /path/x.zip
mihomo-dashboard.sh rollback
mihomo-dashboard.sh list
```

## 目录

| 路径 | 说明 |
|---|---|
| `/etc/mihomo/config.yaml` | 主配置（安装脚本不覆盖已有文件） |
| `/etc/mihomo/profiles/` | 多配置仓库，LuCI 里切换 |
| `/etc/mihomo/kernel-backup/` | 内核备份，同 md5 自动复用，最多 3 份 |
| `/etc/mihomo/kernel-downloads/` | 内核下载缓存 |
| `/etc/mihomo/ui/` | 面板目录（由 `external-ui` 决定） |
| `/etc/mihomo/ui-backup/` | 面板备份（tar.gz，install 留 4 份 / rollback 留 1 份） |
| `/etc/mihomo/dashboard-meta` | 面板版本记录 |

## 文件名规则

配置文件名允许中文、空格、emoji（`定制4机场-nikki-core.yaml` 这种就是正常场景），只挡这四类：

| 拒绝 | 原因 |
|---|---|
| `../x.yaml`、`/etc/x.yaml`、`a\b.yaml` | 路径穿越 |
| `.hidden.yaml` | 隐藏文件，页面列表不显示 |
| `a..b.yaml` | 含 `..`，同上 |
| `x"y.yaml` | 双引号会破坏 `apply` 时拼的 JSON body |

校验在 `valid_name()` 里，`luci.mihomo_config`（rpcd）和 `mihomo-config.sh`（命令行）各一份，
**必须保持一致**，改一处就得改另一处。

> 历史坑：0.0.001 用的是 `grep -Eq '^[A-Za-z0-9._-]+\.ya?ml$'`，中文名直接报「上传失败：非法文件名」。
> 机场订阅名基本都带中文，这个白名单等于把主场景堵死，别改回去。
> 现在用 shell `case` 而不是 `grep`：少一次 fork，且 ash 的 `case` 是逐字节匹配，
> 不会因为 locale 把多字节字符误判成非打印字符。

## 性能

LuCI 页面首屏会并发调 4 个 RPC（`status` / `files` / `kernel_info` / `ui_info`），
整体耗时 = 最慢那个。曾经首屏要 1.7 秒，根因不是网络也不是 LuCI，是 **busybox 的 `wc -c`**：

```sh
stat -c %s /usr/libexec/mihomo   # 0.00 s   ← 一次 lstat
wc -c < /usr/libexec/mihomo      # 1.03 s   ← 流式读完 62 MB
```

内核备份目录里两份 62 MB 二进制，`kernel_backups` 每个都 `wc -c` 一遍 → **2.03 s**。
`kernel_info` 还要额外 `md5sum` 整份内核 → **1.67 s**。

修改后（iStoreOS 25.12.6 / Celeron N5105 实测）：

| 方法 | 优化前 | 优化后（热） |
|---|---|---|
| `kernel_info` | 1.67 s | 0.04 s |
| `kernel_backups` | 2.03 s | 0.04 s |
| `status` | 0.05 s | 0.03 s |
| 首屏合计（4 个并发） | **≈1.7 s** | **0.11 s** |

具体做了四件事，改回去会重新变慢：

1. **所有 `wc -c < "$f"` 换成 `stat -c %s "$f"`**。`mihomo-kernel.sh` 里有 `fsize()` 助手统一走这个。
2. **`bin_md5s` 加缓存**：以 `路径|size|mtime` 为 key 写 `/tmp/.mihomo-md5cache`，文件没变就不重算 62 MB。
3. **版本号优先读 `/etc/mihomo/kernel-backup/last-install`**，不再每次 exec 62 MB 内核跑 `mihomo -v`。
4. **顶层 `mkdir -p` 加目录存在判断**，`last_bk` 用 glob + 字符串比较代替 `ls | sort | tail`。

前端 `load()` 里每个 RPC 单独 `.catch` 兜底：`kernel_info` / `ui_info` 任一失败只影响对应卡片，
不再整页白屏。

> 排查手法：`ubus call luci.mihomo_config <method> '{}'` 配 `/usr/bin/time -f "%e s"` 逐项量。
> 别看 `system load`，这类问题全是 IO 等待，load 上看不出来。

## 内核停止时的超时兜底

现象：**mihomo 停止状态下打开插件页，配置文件列表报 `XHR request timed out`，点「刷新」也救不回来。**

根因是三个东西叠在一起，跟「列表读取」本身一点关系都没有：

1. mihomo 停 → `dnsmasq` 的上游 `127.0.0.1#1053` 失效 → **整个 LAN 的 DNS 变砖**（`nslookup github.com` 直接 `can't connect to remote host`）
2. 页面首屏会自动跑 `kernel_check` / `ui_check` 查 GitHub 最新版，DNS 黑洞下 `gh_latest_tag` 要逐个镜源试探，**各卡 30 秒+**
3. uhttpd 配置是 **`max_requests '3'`** —— 只有 3 个 worker。两个 check 各占一个 30 秒，池子直接吃满，后面 `files` 请求只能排队，浏览器侧 `XHR timeout`

改了两处，缺一不可：

**前端**（`mihomo_config.js`）—— 首屏只在 `st.running` 为真时才自动联网查版本；停止时留空，显示「内核未运行，点「检查最新版」联网查询」。

```js
if (st.running) doKCheck();
else kLatest.textContent = '内核未运行，点「检查最新版」联网查询';
```

**后端**（`luci.mihomo_config`）—— 两个 check 套硬超时，超时返回友好 JSON 而不是被 rpcd 的 `-t 30` 生硬截断：

```sh
out=$(timeout -k 3 25 "$KERNEL" check 2>&1)
[ $? -eq 124 ] && out='{"ok":false,"error":"查询超时（网络不可达时请先启动 mihomo）"}'
```

实测（iStoreOS 25.12.6，mihomo 停止 + DNS 黑洞）：

| RPC | 修复前 | 修复后 |
|---|---|---|
| `files` | 排队超时 | **0 s** |
| `status` | 正常 | 0 s |
| `kernel_info` | 正常 | 1 s |
| `ui_info` | 正常 | 0 s |
| `kernel_check` | 30 s（被 rpcd 截断，前端报错） | **25 s**（干净返回「查询超时」） |
| `ui_check` | 30 s（同上） | **25 s**（同上） |

> 只要 `uhttpd` 还是 `max_requests 3`，任何单个 RPC 都不能长阻塞。
> 改 RPC 时先问自己：这玩意儿在断网时会卡多久？
>
> 上面那版的 25 s 只是「不拖死面板」，体验上还是转半天才报错。
> 0.0.007 把探测本身做到了 6 s 以内，见下一节。

## 没开代理时「更新不了内核」到底慢在哪

现象：mihomo 停着（= 没科学上网），点「检查最新版」转很久，最后报失败。

先量了一下，`mihomo-kernel.sh check` 单独跑 **91 秒**才返回 —— 而 RPC 层有
`timeout -k 3 25` 硬超时，**必然被杀**。所以「连不上」是假象，真相是「太慢」。

三个串行放大器叠在一起：

1. `gh_latest_tag` 遍历 8 个下载源，每个都跑一遍三级兜底（常规 → 钉 IP → 内置 IP）
2. curl 的「常规」那步要读 `/etc/resolv.conf` = `127.0.0.1`，而 dnsmasq 上游
   `127.0.0.1#1053` 已经没人应答 —— **每次 name lookup 等 5.5 s，`--retry 1` 再翻倍 = 11 s**
3. github.com 直连不通时还要把 5 个内置 IP 各试一遍

改法（`mihomo-kernel.sh` 和 `mihomo-dashboard.sh` 同构）：

| 改动 | 作用 |
|---|---|
| **并发探测** | 8 个源同时发 HEAD，总耗时 = 最慢那个，不再累加 |
| **`curl_probe`** | 探测时钉 IP + 3 s 连接超时，跳过系统 DNS |
| **`curl_dl`** | 下载时钉 IP + 长超时，同样不碰 `/etc/resolv.conf` |
| **DNS 缓存** | `/tmp/.mihomo-dnscache`，300 s TTL |
| **死源黑名单** | `/tmp/.mihomo-ghdead`，连不上的源 10 分钟内跳过 |
| **`timeout 2 nslookup`** | 解析失败的域名不再无限等上游 |

实测（iStoreOS 25.12.6，mihomo 停止 + DNS 黑洞）：

| 操作 | 修复前 | 修复后 |
|---|---|---|
| `mihomo-kernel.sh check` | 91 s（RPC 25 s 截断 → 失败） | **5.2 s** |
| 同上，热态 | — | **0.97 s** |
| `mihomo-dashboard.sh check` | 同量级 | **1.5 s** |
| `install release` 全流程（22 MB 下载 + 校验 + 替换） | 200 s 跑不完 | **18 s** |
| RPC `kernel_check` 冷启动 | 25 s 超时 | **6.2 s** |

两个坑值得记：

**1. 只有 HTTP 000 才算死源。** `gh-proxy.com` 请求 `releases/latest` 会回 200
（它自己首页 —— 这个镜像只代理文件，不代理页面），但下载
`releases/download/*.gz` 完全正常（实测 22.7 MB，gzip 有效）。按「拿不到 tag
就是失败」一刀切会把它误拉黑，少一个能用的下载源。

**2. 200 不代表拿到了文件。** `ghproxy.net` 限流时回 200 的 HTML 错误页（16 MB）。
所以下载后要验内容：内核用 `gzip -t`，面板用文件头 `PK`，不通过就换下一个源，
否则会拿一个 HTML 页面去替换内核。

## 首屏为什么只发一个 RPC（`overview`）

LuCI 每个 RPC 都是一次独立 HTTP，每次都要新起一个 lua CGI 进程。uhttpd 只有 3 个
worker，4 个并发请求 + `render()` 里又补一次 `files` = 5 个请求挤 3 个口子，
手机上就是「配置文件列表加载太慢」。

现在首屏只发 **1 个** `overview`，一次拿回 `status + files + kernel_info + ui_info`：

```sh
m_overview() {   # rpcd 侧：四个字段拼一个对象
	json_init; json_add_object "result"
	_status_fields; _files_fields; _kernel_info_field; _ui_info_field
	json_close_object; json_dump
}
```

`overview` 失败（例如装了旧版 rpcd）时前端自动退回原来的 4 个并发请求，不会白屏。

| 场景 | 修复前 | 修复后 |
|---|---|---|
| 首屏 RPC 数 | 5 | **1** |
| `overview` 耗时 | — | 0.20 s（含传输） |
| `files` / `status` | 0.1 s / 0.05 s | 不变 |

## 切换配置后重启又变回去了

**这是最坑的一个。** 现象：在插件里切到 B 配置，热加载生效；一旦「停止 → 启动」，
又跑回 A 配置了，列表里「使用中」标记也没了。

根因是 `PUT /configs` **只热加载，不写盘**。而 `/etc/init.d/mihomo` 固定
`procd -d /etc/mihomo`，进程只会读 `/etc/mihomo/config.yaml`。
所以「切换」只改了内存里的运行时，磁盘上那份还是老配置。

修法：`apply` 在热加载成功后把选中的文件**同步拷贝**到 `/etc/mihomo/config.yaml`
（原来那份先存成 `config.yaml.bak`）：

```sh
if [ -f /etc/mihomo/config.yaml ] && ! cmp -s "$f" /etc/mihomo/config.yaml; then
    cp -f /etc/mihomo/config.yaml /etc/mihomo/config.yaml.bak
fi
cp -f "$f" /etc/mihomo/config.yaml
```

「使用中」标记分三层兜底：

1. `.active` 里记 `<文件名> <PID>`，PID 对得上就直接用（0 次 md5）；
2. PID 对不上（说明 mihomo 重启过）就用 `config.yaml` 的 **md5 反查**是哪一份，
   查完把当前 PID 写回 `.active`，下次刷新不再重扫；
3. 反查时如果发现**另一份文件内容也和 `config.yaml` 相同**，把它记成「来源」写进
   `.active` 第三列，页面上在 `config.yaml` 下面显示 `≡ 定制2机场-nikki-core.yaml`。
   否则重启后只剩一个 `config.yaml`，用户根本看不出自己切的是哪家机场。

因为第 1 步已经把选中文件拷成 `config.yaml` 了，md5 必然匹配得上，重启后标记不会丢。
来源那一列每次读都会用 md5 复核，手改过 `config.yaml` 就自动摘掉，不会挂着过期信息骗人。

## 装完新版浏览器还是旧页面

LuCI 给每个 view 的 URL 拼 `?v=<resource_version>`，而这个版本串的取法是
**「最后一个赢」**：

```js
document.querySelectorAll('script[src*="/luci.js"]')
    .forEach(s => setenv.resource_version = /* 该 script 的 ?v= */);
```

iStoreOS 的 argon 主题页面上 `luci.js` 被加载了**两次**：

| # | 来源 | 版本串 |
|---|---|---|
| 1 | `themes/argon/head.ut` | `<luciversion>-argon-<argon/js-version>` |
| 2 | `template/header.ut` | `<luciversion>-<pkgs_update_time>` |

第二次在后面，所以**真正生效的是 `pkgs_update_time`**，也就是
`/lib/apk/db/installed` 的 mtime。只改 `argon/js-version` 完全无效。

postinst / post-upgrade 两条都要动：

```sh
for _db in /lib/apk/db/installed /usr/lib/opkg/status; do
	[ -f "$_db" ] && touch "$_db"
done
for _jv in /www/luci-static/*/js-version; do
	[ -f "$_jv" ] && printf '%s' "$(date +%s)" > "$_jv"
done
```

> 验证方法：`curl -s http://127.0.0.1/cgi-bin/luci/admin/services/<page> | grep luci.js`
> 看第二个 `?v=` 有没有变。变了就说明浏览器一定会重取 view JS。

## 切机场配置后 Web 面板打不开

机场订阅给的 YAML 基本只有 `proxies` / `proxy-groups` / `rules`，没有
`external-ui` 和 `external-controller`。切过去之后：

- `/etc/mihomo/ui` 明明装着 31 个文件，面板却 404（`external-ui` 空）
- 插件自己的 RPC 也调不到 API（`external-controller` 空）

`sanitize` 现在缺哪条补哪条，已有的行原样保留，重复执行不会叠加：

```sh
if ! grep -qE '^[[:space:]]*external-controller:' "$_tmp"; then
    _add="${_add}external-controller: 127.0.0.1:9090
"
fi
if ! grep -qE '^[[:space:]]*external-ui:' "$_tmp"; then
    _add="${_add}external-ui: ui
"
fi
```

注意 `external-ui` 改了必须**重启** mihomo 才挂载，热加载不生效。

## 从源码编译

```sh
# 把本仓库放到 OpenWrt SDK 的 package/luci-app-mihomo-config
make menuconfig   # LuCI -> Applications -> luci-app-mihomo-config
make package/luci-app-mihomo-config/compile V=s
```

依赖：`+curl +ca-bundle`

不想装 SDK 也行，插件是纯 shell + JS，没有编译产物，直接按格式封包：

```sh
python build-pkgs.py --out dist          # 两种格式都出
python build-pkgs.py --only apk          # 只出 apk
python build-pkgs.py --arch x86_64       # 指定架构（默认 all -> apk 记 noarch）
```

`build-pkgs.py` 不依赖交叉编译工具链：ipk 自己拼 ar + control.tar.gz + data.tar.gz，
apk 走 `adb_writer.py` 直接序列化 apk-tools v3 的 ADB 容器。

两个自查工具：

```sh
python tools/check_apk.py dist/xxx.apk   # 遍历块链，校验 size 语义与 8 字节对齐
python tools/adb_dump.py dist/xxx.apk    # 解出 info / paths / scripts 对象树
```

## 卸载

```sh
rm -f /usr/bin/mihomo-config.sh /usr/bin/mihomo-kernel.sh \
      /usr/bin/mihomo-dashboard.sh \
      /usr/libexec/rpcd/luci.mihomo_config \
      /usr/share/luci/menu.d/luci-app-mihomo-config.json \
      /usr/share/rpcd/acl.d/luci-app-mihomo-config.json \
      /www/luci-static/resources/view/mihomo_config.js \
      /etc/config/mihomo_config
/etc/init.d/rpcd restart
```

内核、面板、`/etc/mihomo` 下的配置与备份不会自动删。

## License

MIT
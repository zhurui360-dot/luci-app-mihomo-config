'use strict';'require view';'require rpc';'require ui';'require request';

var callStatus = rpc.declare({ object: 'luci.mihomo_config', method: 'status',  expect: { result: {} } });
var callFiles  = rpc.declare({ object: 'luci.mihomo_config', method: 'files',   expect: { result: {} } });
/* 首屏一次拿全（status + files + kernel_info + ui_info）。
 * LuCI 每个 RPC 都是一次独立 HTTP，要新起一个 lua CGI 进程；
 * 4 个并发在 uhttpd max_requests=3 下必然排队，首屏肉眼可见地卡。
 * 合并成 1 个请求后只占 1 个 worker。 */
var callOverview = rpc.declare({ object: 'luci.mihomo_config', method: 'overview', expect: { result: {} } });
var callRead   = rpc.declare({ object: 'luci.mihomo_config', method: 'read',    params: [ 'name' ], expect: { result: {} } });
var callWrite  = rpc.declare({ object: 'luci.mihomo_config', method: 'write',   params: [ 'name', 'content' ], expect: { result: {} } });
var callApply  = rpc.declare({ object: 'luci.mihomo_config', method: 'apply',   params: [ 'name' ], expect: { result: {} } });
var callDel    = rpc.declare({ object: 'luci.mihomo_config', method: 'del',     params: [ 'name' ], expect: { result: {} } });
var callSvc    = rpc.declare({ object: 'luci.mihomo_config', method: 'svc',     params: [ 'action' ], expect: { result: {} } });
var callKInfo    = rpc.declare({ object: 'luci.mihomo_config', method: 'kernel_info',     expect: { result: {} } });
var callKCheck   = rpc.declare({ object: 'luci.mihomo_config', method: 'kernel_check',    expect: { result: {} } });
var callKInstall = rpc.declare({ object: 'luci.mihomo_config', method: 'kernel_install',  params: [ 'ver', 'mode', 'url', 'file' ], expect: { result: {} } });
var callKBackups = rpc.declare({ object: 'luci.mihomo_config', method: 'kernel_backups',  expect: { result: {} } });
var callKRollback= rpc.declare({ object: 'luci.mihomo_config', method: 'kernel_rollback', expect: { result: {} } });
var callUInfo    = rpc.declare({ object: 'luci.mihomo_config', method: 'ui_info',       expect: { result: {} } });
var callUCheck   = rpc.declare({ object: 'luci.mihomo_config', method: 'ui_check',      expect: { result: {} } });
var callUInstall = rpc.declare({ object: 'luci.mihomo_config', method: 'ui_install',    expect: { result: {} } });
var callURollback= rpc.declare({ object: 'luci.mihomo_config', method: 'ui_rollback',   expect: { result: {} } });

/* ---------------------------------------------------------------- 样式
 * 全部走 LuCI 主题变量（--main-color / --background-color / --text-color …），
 * 深浅色由主题自己切，本文件不写死任何颜色值。
 * 每处 color-mix 都留了一条 rgba 兜底声明，老浏览器丢掉第二条也不至于没背景。
 */
var MC_CSS = '\
.mc-root{\
--mc-r:12px;\
--mc-line:var(--border-color-low,rgba(128,128,128,.22));\
--mc-line2:var(--border-color,rgba(128,128,128,.4));\
--mc-panel:var(--background-color,#fff);\
--mc-panel2:rgba(128,128,128,.06);\
--mc-panel2:color-mix(in srgb,var(--mc-text) 5%,var(--mc-panel));\
--mc-text:var(--text-color,#2b2b2b);\
--mc-dim:var(--text-color-low,#8a8a8a);\
--mc-accent:var(--main-color,#4f7cff);\
--mc-accent2:var(--main-color-high,#3358e0);\
--mc-ok:var(--success-color,#22a06b);\
--mc-err:var(--error-color,#d64545);\
--mc-warn:var(--warning-color,#d99516);\
--mc-mono:ui-monospace,SFMono-Regular,Menlo,Consolas,"Liberation Mono",monospace;\
font-size:13px;color:var(--mc-text);}\
.mc-root *{box-sizing:border-box}\
.mc-root .mc-grow{flex:1 1 auto}\
.mc-root .mc-mono{font-family:var(--mc-mono);font-size:12px;word-break:break-all}\
\
.mc-hero{display:flex;align-items:center;gap:16px;flex-wrap:wrap;padding:18px 20px;margin-bottom:14px;\
border:1px solid var(--mc-line);border-radius:var(--mc-r);background:var(--mc-panel);\
background:radial-gradient(120% 180% at 0% 0%,color-mix(in srgb,var(--mc-accent) 13%,transparent),transparent 62%),var(--mc-panel);}\
.mc-logo{flex:0 0 auto;width:46px;height:46px;border-radius:13px;display:flex;align-items:center;justify-content:center;\
font:700 20px/1 var(--mc-mono);color:#fff;background:linear-gradient(135deg,var(--mc-accent),var(--mc-accent2));\
box-shadow:0 8px 18px -8px var(--mc-accent);}\
.mc-hero-title{font-size:19px;font-weight:600;letter-spacing:-.01em;line-height:1.25}\
.mc-hero-sub{font-size:12px;color:var(--mc-dim);margin-top:3px}\
.mc-hero-side{margin-left:auto;display:flex;flex-direction:column;align-items:flex-end;gap:6px}\
.mc-hero-meta{font:12px/1.5 var(--mc-mono);color:var(--mc-dim);text-align:right}\
\
.mc-pill{display:inline-flex;align-items:center;gap:7px;padding:3px 11px;border-radius:999px;\
font-size:12px;font-weight:600;line-height:1.7;border:1px solid var(--mc-line);background:var(--mc-panel2);color:var(--mc-dim);}\
.mc-dot{width:7px;height:7px;border-radius:50%;background:currentColor;flex:0 0 auto}\
.mc-pill-ok{color:var(--mc-ok);border-color:color-mix(in srgb,var(--mc-ok) 35%,transparent);background:color-mix(in srgb,var(--mc-ok) 10%,transparent)}\
.mc-pill-err{color:var(--mc-err);border-color:color-mix(in srgb,var(--mc-err) 35%,transparent);background:color-mix(in srgb,var(--mc-err) 10%,transparent)}\
.mc-pill-warn{color:var(--mc-warn);border-color:color-mix(in srgb,var(--mc-warn) 35%,transparent);background:color-mix(in srgb,var(--mc-warn) 10%,transparent)}\
.mc-pill-info{color:var(--mc-accent);border-color:color-mix(in srgb,var(--mc-accent) 35%,transparent);background:color-mix(in srgb,var(--mc-accent) 10%,transparent)}\
.mc-pill-ok .mc-dot{animation:mc-pulse 2.4s ease-out infinite}\
@keyframes mc-pulse{0%{box-shadow:0 0 0 0 color-mix(in srgb,var(--mc-ok) 55%,transparent)}\
70%{box-shadow:0 0 0 8px transparent}100%{box-shadow:0 0 0 0 transparent}}\
@media (prefers-reduced-motion:reduce){.mc-pill-ok .mc-dot{animation:none}}\
\
.mc-stats{display:grid;gap:12px;grid-template-columns:repeat(4,minmax(0,1fr));margin-bottom:14px}\
.mc-stat{position:relative;overflow:hidden;padding:13px 16px;border:1px solid var(--mc-line);\
border-radius:var(--mc-r);background:var(--mc-panel)}\
.mc-stat::before{content:"";position:absolute;inset:0 auto 0 0;width:3px;background:var(--mc-accent)}\
.mc-stat[data-tone=ok]::before{background:var(--mc-ok)}\
.mc-stat[data-tone=err]::before{background:var(--mc-err)}\
.mc-stat[data-tone=warn]::before{background:var(--mc-warn)}\
.mc-stat-label{font-size:11px;font-weight:600;letter-spacing:.09em;text-transform:uppercase;color:var(--mc-dim)}\
.mc-stat-value{font:600 19px/1.35 var(--mc-mono);margin-top:5px;word-break:break-all}\
.mc-stat-sub{font-size:12px;color:var(--mc-dim);margin-top:2px}\
@media (max-width:900px){.mc-stats{grid-template-columns:repeat(2,minmax(0,1fr))}}\
@media (max-width:420px){.mc-stats{grid-template-columns:1fr}}\
\
.mc-card{border:1px solid var(--mc-line);border-radius:var(--mc-r);background:var(--mc-panel);\
margin-bottom:14px;overflow:hidden}\
.mc-card-head{display:flex;align-items:center;gap:10px;padding:12px 18px;\
border-bottom:1px solid var(--mc-line);background:var(--mc-panel2)}\
.mc-card-title{font-size:14px;font-weight:600}\
.mc-card-body{padding:16px 18px}\
\
.mc-meta{display:flex;flex-wrap:wrap;gap:6px 18px;font-size:12px;color:var(--mc-dim)}\
.mc-meta b{color:var(--mc-text);font-weight:600;font-family:var(--mc-mono)}\
.mc-tools{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin-top:13px}\
.mc-note{margin-top:11px;font-size:12px;line-height:1.65;color:var(--mc-dim)}\
.mc-divider{height:1px;background:var(--mc-line);margin:15px 0}\
.mc-log{display:none;margin:12px 0 0;padding:10px 13px;border-radius:9px;max-height:220px;\
overflow:auto;border:1px solid var(--mc-line);background:rgba(128,128,128,.07);\
background:color-mix(in srgb,var(--mc-text) 6%,var(--mc-panel));\
font:12px/1.6 var(--mc-mono);white-space:pre-wrap;word-break:break-all}\
.mc-field{display:flex;flex-wrap:wrap;gap:8px;align-items:center}\
\
.mc-root .cbi-button{border-radius:8px!important;padding:6px 15px!important;font-size:13px;font-weight:500;\
transition:transform .12s ease,box-shadow .12s ease,filter .12s ease}\
.mc-root .cbi-button:not([disabled]):hover{transform:translateY(-1px);box-shadow:0 5px 14px -8px rgba(0,0,0,.5)}\
.mc-root .cbi-button:focus-visible{outline:2px solid var(--mc-accent);outline-offset:2px}\
.mc-root .cbi-input-select,.mc-root .mc-input{border-radius:8px;border:1px solid var(--mc-line2);\
background:var(--mc-panel);color:var(--mc-text);padding:6px 11px;font-size:13px;\
transition:border-color .15s ease,box-shadow .15s ease}\
.mc-root .cbi-input-select:focus,.mc-root .mc-input:focus{outline:none;border-color:var(--mc-accent);\
box-shadow:0 0 0 3px color-mix(in srgb,var(--mc-accent) 18%,transparent)}\
.mc-root input[type=file]{font-size:12px;color:var(--mc-dim);max-width:100%}\
.mc-root input[type=file]::file-selector-button{margin-right:9px;padding:6px 13px;border-radius:8px;\
cursor:pointer;border:1px solid var(--mc-line2);background:var(--mc-panel2);color:var(--mc-text);\
font-size:12px;transition:background-color .15s ease}\
.mc-root input[type=file]::file-selector-button:hover{background:var(--mc-line)}\
\
.mc-switch{position:relative;display:inline-flex;align-items:center;gap:9px;cursor:pointer;\
user-select:none;font-size:13px}\
.mc-switch input{position:absolute;width:0;height:0;opacity:0}\
.mc-switch-track{position:relative;flex:0 0 auto;width:40px;height:22px;border-radius:999px;\
background:var(--mc-line2);transition:background-color .18s ease}\
.mc-switch-track::after{content:"";position:absolute;top:3px;left:3px;width:16px;height:16px;\
border-radius:50%;background:#fff;box-shadow:0 1px 3px rgba(0,0,0,.35);\
transition:transform .18s cubic-bezier(.4,0,.2,1)}\
.mc-switch input:checked+.mc-switch-track{background:var(--mc-ok)}\
.mc-switch input:checked+.mc-switch-track::after{transform:translateX(18px)}\
.mc-switch input:focus-visible+.mc-switch-track{outline:2px solid var(--mc-accent);outline-offset:2px}\
\
.mc-table-wrap{margin-top:14px;border:1px solid var(--mc-line);border-radius:10px;overflow-x:auto;-webkit-overflow-scrolling:touch}\
.mc-table-wrap table.table{margin:0;border:0;width:100%;table-layout:auto}\
.mc-table-wrap .th,.mc-table-wrap .td{text-align:left;vertical-align:middle;padding:10px 12px}\
.mc-table-wrap .th{font-size:12px;font-weight:600;color:var(--mc-dim);white-space:nowrap}\
/* 文件名列：不允许被挤成竖排。min-width 撑住，超长用省略号，完整名放 title。 */\
.mc-table-wrap .td:first-child,.mc-table-wrap .th:first-child{min-width:9em;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}\
.mc-table-wrap .td:first-child strong{display:inline-block;max-width:14em;overflow:hidden;text-overflow:ellipsis;vertical-align:middle}\
/* 大小 / 时间列也不换行，否则 457px 宽度下会逐字断行 */\
.mc-table-wrap .td:nth-child(2),.mc-table-wrap .th:nth-child(2),\
.mc-table-wrap .td:nth-child(3),.mc-table-wrap .th:nth-child(3){white-space:nowrap}\
.mc-table-wrap .th:last-child,.mc-table-wrap .td:last-child{text-align:right;white-space:nowrap}\
/* 窄屏（手机）收起「修改时间」列，把空间让给文件名和操作按钮 */\
@media (max-width:560px){.mc-table-wrap .td:nth-child(3),.mc-table-wrap .th:nth-child(3){display:none}}\
.mc-table-wrap .td .cbi-button{padding:4px 11px!important;font-size:12px}\
/* 操作按钮组：宽屏一行右对齐；窄屏给操作列固定宽度，按钮两列网格，否则 td 被挤到 60px，flex 每按钮各占一行 */\
.mc-actions{display:flex;flex-wrap:wrap;gap:6px;justify-content:flex-end;align-items:center}\
.mc-actions .cbi-button{margin:0!important}\
@media (max-width:560px){\
.mc-table-wrap .th:last-child,.mc-table-wrap .td:last-child{width:9.5em}\
.mc-actions{display:grid;grid-template-columns:1fr 1fr;gap:6px;justify-items:stretch}\
.mc-actions .cbi-button{width:100%;text-align:center;padding:5px 4px!important;font-size:11px!important}\
/* 3 个按钮：前两个占一行，删除跨两列铺满第二行 */\
.mc-actions .cbi-button-remove{grid-column:1 / -1}\
.mc-table-wrap .td:first-child strong{max-width:7em}\
}\
.mc-table-wrap .mc-badge{display:inline-flex;align-items:center;gap:5px;padding:2px 9px;border-radius:999px;font-size:11px;font-weight:600;vertical-align:middle;margin-left:8px;white-space:nowrap;flex:0 0 auto;color:var(--mc-ok);border:1px solid color-mix(in srgb,var(--mc-ok) 38%,transparent);background:color-mix(in srgb,var(--mc-ok) 10%,transparent)}\
.mc-table-wrap .mc-badge .mc-dot{width:6px;height:6px;border-radius:50%;background:currentColor;animation:mc-pulse 2.4s ease-out infinite}\
.mc-table-wrap tr.mc-active td{background:color-mix(in srgb,var(--mc-ok) 7%,transparent)}\
.mc-table-wrap tr.mc-active .td:first-child{box-shadow:inset 3px 0 0 var(--mc-ok)}\
.mc-table-wrap .mc-origin{display:block;margin-top:3px;font-size:11px;color:var(--mc-dim);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}\
.mc-root .cbi-button[disabled]{opacity:.55;filter:grayscale(1);transform:none!important;box-shadow:none!important;cursor:not-allowed}\
.mc-empty{padding:26px 10px;text-align:center}\
.mc-empty-title{font-size:13px;font-weight:600;margin-bottom:4px}\
.mc-empty-sub{font-size:12px;color:var(--mc-dim)}\
\
.mc-editor{display:none;margin-top:16px;padding-top:16px;border-top:1px solid var(--mc-line)}\
.mc-editor-title{margin:0 0 10px;font-size:13px;font-weight:600;font-family:var(--mc-mono)}\
.mc-code{width:100%;height:440px;padding:12px 14px;border-radius:10px;border:1px solid var(--mc-line2);\
background:rgba(128,128,128,.05);background:color-mix(in srgb,var(--mc-text) 4%,var(--mc-panel));\
color:var(--mc-text);font:12px/1.6 var(--mc-mono);white-space:pre;tab-size:2;resize:vertical}\
.mc-code:focus{outline:none;border-color:var(--mc-accent);\
box-shadow:0 0 0 3px color-mix(in srgb,var(--mc-accent) 18%,transparent)}\
\
@media (max-width:640px){.mc-hero-side{margin-left:0;align-items:flex-start;width:100%}\
.mc-hero-meta{text-align:left}.mc-card-body{padding:14px}}';

function parseJson(txt) {
	try { return JSON.parse(txt); } catch (e) { return null; }
}

function notify(kind, msg) {
	ui.addNotification(null, E('p', {}, msg || ''), kind || 'info');
}

function fmtSize(n) {
	n = parseInt(n || 0, 10);
	if (n > 1048576) return (n / 1048576).toFixed(1) + ' MB';
	if (n > 1024) return (n / 1024).toFixed(1) + ' KB';
	return n + ' B';
}

/* 从 mihomo -v 的整行长文本里抠出版本号：
 *   "Mihomo Meta v1.19.34 linux amd64"     -> v1.19.34
 *   "Mihomo Meta alpha-ffe2bda linux amd64" -> alpha-ffe2bda */
function shortVer(s) {
	s = (s || '').trim();
	if (!s) return '';
	var m = s.match(/\bv\d+(?:\.\d+)*\b/);
	if (m) return m[0];
	m = s.match(/\b(?:alpha|beta)-[0-9a-f]{4,}\b/i);
	if (m) return m[0];
	return s.replace(/^Mihomo\s+Meta\s+/i, '').split(/\s+/)[0] || '';
}

/* mihomo -v 的完整版本行尾巴上挂着编译信息（with go1.26.11 Wed Nov 11 ...），
 * 界面上只留 "Mihomo Meta v1.19.34 linux amd64" 就够，剩下的塞 title 里 */
function trimVer(s) {
	s = (s || '').trim();
	if (!s) return '';
	return s.replace(/\s+with\s+go[\d.]+.*$/i, '');
}

return view.extend({
	load: function() {
		/* 首屏只发 1 个 RPC（overview），一次拿回 status + files + kernel_info + ui_info。
		 * 之前是 4 个并发 + render 里又补一次 files，共 5 个请求；LuCI 每个 RPC 都要
		 * 新起一个 lua CGI 进程，uhttpd max_requests=3 下必然排队，手机上看就是
		 * 「配置文件加载太慢」。
		 * overview 失败时退回老的 4 个并发，保证老版本 rpcd 也能用。 */
		return callOverview().catch(function() {
			function safe(p) {
				return p.catch(function() { return { result: {} }; });
			}
			return Promise.all([
				safe(callStatus()),
				safe(callFiles()),
				safe(callKInfo()),
				safe(callUInfo())
			]).then(function(r) {
				/* 直接返回扁平对象：render 拿到的是 st，别再包一层 result */
				return {
					running: (r[0] && r[0].running) || 0,
					autostart: (r[0] && r[0].autostart) || 0,
					pid: (r[0] && r[0].pid) || '',
					version: (r[0] && r[0].version) || '',
					dir: (r[0] && r[0].dir) || '',
					active: (r[1] && r[1].active) || '',
					active_origin: (r[1] && r[1].active_origin) || '',
					files: (r[1] && r[1].files) || [],
					kernel_info: (r[2] && r[2].info) || '',
					ui_info: (r[3] && r[3].info) || ''
				};
			});
		});
	},

	render: function(data) {
		var self = this;
		var st = data || {};
		var kInfo = parseJson(st.kernel_info || '') || {};
		var uInfo = parseJson(st.ui_info || '') || {};
		var uInstalled = (uInfo.installed == 1);
		var kv = shortVer(kInfo.version);
		var uv = uInfo.version || '';

		/* ---------------- 小组件 ---------------- */
		function pill(text, tone) {
			return E('span', { 'class': 'mc-pill mc-pill-' + (tone || 'idle') }, [
				E('span', { 'class': 'mc-dot' }),
				text
			]);
		}

		function card(title, badge, body) {
			return E('div', { 'class': 'mc-card' }, [
				E('div', { 'class': 'mc-card-head' }, [
					E('div', { 'class': 'mc-card-title' }, title),
					E('div', { 'class': 'mc-grow' }),
					badge || ''
				]),
				E('div', { 'class': 'mc-card-body' }, body)
			]);
		}

		function stat(label, valueEl, subEl, tone) {
			return E('div', { 'class': 'mc-stat', 'data-tone': tone || 'accent' }, [
				E('div', { 'class': 'mc-stat-label' }, label),
				valueEl,
				subEl
			]);
		}

		function metaItem(k, v) {
			return E('span', {}, [ k, E('b', {}, v || '—') ]);
		}

		/* ---------------- Hero ---------------- */
		var hero = E('div', { 'class': 'mc-hero' }, [
			E('div', { 'class': 'mc-logo' }, 'M'),
			E('div', { 'class': 'mc-hero-main' }, [
				E('div', { 'class': 'mc-hero-title' }, 'mihomo'),
				E('div', { 'class': 'mc-hero-sub' }, '代理内核 · Web 面板 · 配置管理')
			]),
			E('div', { 'class': 'mc-hero-side' }, [
				pill(st.running ? '运行中' : '已停止', st.running ? 'ok' : 'err'),
				E('div', { 'class': 'mc-hero-meta' },
					st.running
						? ('PID ' + (st.pid || '-') + (st.version ? ' · ' + shortVer(st.version) : ''))
						: 'mihomo 未运行')
			])
		]);

		/* ---------------- 概览卡 ---------------- */
		var cfgVal = E('div', { 'class': 'mc-stat-value' }, '—');
		var cfgSub = E('div', { 'class': 'mc-stat-sub' }, '统计中');

		var stats = E('div', { 'class': 'mc-stats' }, [
			stat('内核',
				E('div', { 'class': 'mc-stat-value' }, kv || '未检测'),
				E('div', { 'class': 'mc-stat-sub' },
					kv ? ((kInfo.machine || kInfo.arch || '?') + ' · ' + fmtSize(kInfo.size || 0))
						: '没有可执行内核'),
				kv ? 'ok' : 'err'),
			stat('面板',
				E('div', { 'class': 'mc-stat-value' }, uv || '未安装'),
				E('div', { 'class': 'mc-stat-sub' },
					uInstalled
						? ((uInfo.files || 0) + ' 文件 · ' + fmtSize(parseInt(uInfo.size_kb || 0, 10) * 1024))
						: (uInfo.dir || '—')),
				uInstalled ? 'ok' : 'warn'),
			stat('配置文件', cfgVal, cfgSub, 'accent'),
			stat('开机自启',
				E('div', { 'class': 'mc-stat-value' }, st.autostart ? '已启用' : '已禁用'),
				E('div', { 'class': 'mc-stat-sub' }, st.autostart ? '随系统启动' : '需手动启动'),
				st.autostart ? 'ok' : 'warn')
		]);

		/* ---------------- 服务 ---------------- */
		var autoChk = E('input', {
			type: 'checkbox',
			click: ui.createHandlerFn(self, function() {
				return doSvc(autoChk.checked ? 'enable' : 'disable');
			})
		});
		if (st.autostart) autoChk.checked = true;

		function doSvc(action) {
			return callSvc(action).then(function(r) {
				var ok = r && r.ok;
				notify(ok ? 'success' : 'danger',
					action + ' 完成' + ((r && r.msg) ? '：' + r.msg : ''));
				if (ok) {
					window.setTimeout(function() { location.reload(); }, 1200);
				}
				else if (autoChk) {
					/* 失败就把开关拨回去，别让界面撒谎 */
					autoChk.checked = !!st.autostart;
				}
			});
		}

		var svcCard = card('服务',
			pill(st.running ? '运行中' : '已停止', st.running ? 'ok' : 'err'), [
			E('div', { 'class': 'mc-meta' }, [
				metaItem('进程 ', st.pid),
				metaItem('版本 ', shortVer(st.version)),
				metaItem('状态 ', st.running ? 'active' : 'inactive')
			]),
			E('div', { 'class': 'mc-tools' }, [
				E('button', {
					'class': 'cbi-button cbi-button-action',
					disabled: st.running ? true : null,
					click: ui.createHandlerFn(self, function() {
						return st.running ? notify('info', 'mihomo 已在运行') : doSvc('start');
					})
				}, '启动'),
				E('button', {
					'class': 'cbi-button cbi-button-neutral',
					disabled: st.running ? null : true,
					click: ui.createHandlerFn(self, function() {
						return st.running ? doSvc('stop') : notify('info', 'mihomo 未运行');
					})
				}, '停止'),
				E('button', { 'class': 'cbi-button cbi-button-apply', click: ui.createHandlerFn(self, function() {
					return doSvc('restart');
				}) }, '重启')
			]),
			E('div', { 'class': 'mc-divider' }),
			E('label', { 'class': 'mc-switch' }, [
				autoChk,
				E('span', { 'class': 'mc-switch-track' }),
				E('span', {}, '开机自启')
			])
		]);

		/* ---------------- 内核 ---------------- */
		var kLatest = E('div', { 'class': 'mc-note' }, '最新正式版：未查询');
		var kLog = E('pre', { 'class': 'mc-log' });

		function kLogSet(txt) {
			kLog.textContent = txt || '';
			kLog.style.display = txt ? '' : 'none';
		}

		function kRichMsg(txt) {
			return E('div', { style: 'font-size:12px;font-family:monospace;white-space:pre-wrap;max-height:260px;overflow:auto' }, txt || '');
		}

		function kNotify(ok, title, txt) {
			ui.addNotification(null, [
				E('p', {}, title),
				kRichMsg(txt)
			], ok ? 'success' : 'danger');
		}

		function busy(btn, label, work) {
			var old = btn.textContent;
			btn.disabled = true;
			btn.textContent = label;
			return work().then(function(v) { btn.disabled = false; btn.textContent = old; return v; },
				function(e) { btn.disabled = false; btn.textContent = old; throw e; });
		}

		/* 通道下拉只有「正式版 / 测试版」两项，把查到的 tag 贴到正式版那项上 */
		function setChanLabel(tag) {
			var o = kVerSel.firstChild;
			if (o && tag) o.textContent = '正式版（' + tag + '）';
		}

		function doKCheck() {
			kLatest.textContent = '正在查询 GitHub ...';
			return callKCheck().then(function(r) {
				var j = parseJson((r && r.out) || '');
				if (!j || !j.ok) {
					kLatest.textContent = '查询失败：' + ((j && j.error) || (r && r.out) || '未知错误');
					kLatest.style.color = '#c00';
					return;
				}
				var cur = shortVer(kInfo.version);
				kLatest.style.color = '';
				kLatest.textContent = '最新正式版：' + j.tag
					+ (cur ? '（当前 ' + cur + (cur === j.tag ? '，已是最新' : '，可升级') + '）' : '');
				kLatest.title = '将下载：' + j.assets;
				setChanLabel(j.tag);
			});
		}

		function doKInstall(mode, extra) {
			kLogSet('正在准备...');
			var args = { ver: 'release', mode: mode || 'official', url: '', file: '' };
			if (extra && extra.ver) args.ver = extra.ver;
			if (extra && extra.url) args.url = extra.url;
			if (extra && extra.file) args.file = extra.file;
			return callKInstall(args.ver, args.mode, args.url, args.file).then(function(r) {
				kLogSet((r && r.msg) || '');
				kNotify(r && r.ok, r && r.ok ? '内核操作完成' : '内核操作失败', (r && r.msg) || '');
				if (r && r.ok) {
					window.setTimeout(function() { location.reload(); }, 6000);
				}
			});
		}

		var kVerSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:190px' }, [
			E('option', { value: 'release' }, '正式版'),
			E('option', { value: 'alpha' }, '测试版（alpha）')
		]);
		var kFileInput = E('input', { type: 'file', style: 'flex:1;min-width:220px' });

		var kBtnCheck = E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.createHandlerFn(self, function() {
			return busy(this, '查询中...', doKCheck);
		}) }, '检查最新版');

		var kBtnInstall = E('button', { 'class': 'cbi-button cbi-button-action', click: ui.createHandlerFn(self, function() {
			var v = (kVerSel.value || 'release');
			var vn = (v === 'alpha') ? '测试版(alpha)' : '正式版';
			if (!confirm('安装内核 ' + vn + ' 最新版 ?\n\n会先备份当前内核，安装完成后自动重启 mihomo（几秒断流）。')) return Promise.resolve();
			return busy(this, '下载中（约 20MB，耐心等）...', function() { return doKInstall('official', { ver: v }); });
		}) }, '下载并安装');

		var kBtnUpload = E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.createHandlerFn(self, function() {
			var f = (kFileInput.files && kFileInput.files[0]) || null;
			if (!f) { notify('warning', '先选一个内核文件（.gz 或裸二进制）'); return Promise.resolve(); }
			var name = f.name.replace(/[^A-Za-z0-9._-]/g, '_');
			if (!confirm('上传并安装内核？\n' + f.name + '（' + fmtSize(f.size) + '）\n\n会先备份当前内核，安装完成后自动重启 mihomo（几秒断流）。'))
				return Promise.resolve();
			return busy(this, '上传中...', function() {
				var fd = new FormData();
				fd.append('sessionid', rpc.getSessionID());
				/* cgi-io 的 ACL 只允许写 /etc/luci-uploads/，rpcd 那边会搬走 */
				fd.append('filename', '/etc/luci-uploads/' + name);
				fd.append('filedata', f);
				kLogSet('正在上传 ' + f.name + ' ...');
				return request.post(L.env.cgi_base + '/cgi-upload', fd, {
					timeout: 0,
					progress: function(ev) {
						if (ev && ev.total)
							kLogSet('上传 ' + (ev.loaded / ev.total * 100).toFixed(1)
								+ '%  (' + fmtSize(ev.loaded) + ' / ' + fmtSize(ev.total) + ')');
					}
				}).then(function(res) {
					var j = null;
					try { j = res.json(); } catch (e) {}
					if (j && j.failure) throw new Error(j.failure);
					kLogSet('上传完成，开始安装 ' + name + ' ...');
					return doKInstall('upload', { ver: 'local', file: name });
				});
			}).then(null, function(e) {
				kLogSet('上传失败: ' + (e && e.message ? e.message : e));
				kNotify(false, '上传失败', (e && e.message) ? e.message : String(e));
			});
		}) }, '上传并安装');

		var kBtnRollback = E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.createHandlerFn(self, function() {
			if (!confirm('回滚到上一个内核备份？\n\n安装完成后自动重启 mihomo。')) return Promise.resolve();
			return busy(this, '回滚中...', function() {
				return callKRollback().then(function(r) {
					kLogSet((r && r.msg) || '');
					kNotify(r && r.ok, r && r.ok ? '已回滚' : '回滚失败', (r && r.msg) || '');
					if (r && r.ok) window.setTimeout(function() { location.reload(); }, 6000);
				});
			});
		}) }, '回滚内核');

		var kernelCard = card('内核', pill(kv || '未检测', kv ? 'ok' : 'err'), [
			E('div', { 'class': 'mc-mono', title: kInfo.version || '' },
				trimVer(kInfo.version) || '未检测到 mihomo 内核'),
			E('div', { 'class': 'mc-meta', style: 'margin-top:6px' }, [
				metaItem('架构 ', kInfo.machine || kInfo.arch),
				metaItem('体积 ', fmtSize(kInfo.size || 0)),
				metaItem('路径 ', kInfo.path)
			]),
			kLatest,
			E('div', { 'class': 'mc-tools' }, [ kVerSel, kBtnCheck, kBtnInstall ]),
			E('div', { 'class': 'mc-tools' }, [ kFileInput, kBtnUpload ]),
			E('div', { 'class': 'mc-note' },
				'下拉只选通道：正式版取 GitHub 最新 vX.Y.Z，测试版取 alpha 滚动发布'
				+ '（tag 恒定、资源名带 commit 短 sha）。也可上传本机内核文件（.gz 或裸二进制）'
				+ '离线装；安装前自动备份到 /etc/mihomo/kernel-backup/，随时可回滚。'),
			E('div', { 'class': 'mc-tools' }, [ kBtnRollback ]),
			kLog
		]);

		/* ---------------- 面板 (zashboard) ---------------- */
		var uLatest = E('div', { 'class': 'mc-note' }, '最新版本：未查询');
		var uLog = E('pre', { 'class': 'mc-log' });

		function uLogSet(txt) {
			uLog.textContent = txt || '';
			uLog.style.display = txt ? '' : 'none';
		}

		function uNotify(ok, title, txt) {
			ui.addNotification(null, [
				E('p', {}, title),
				kRichMsg(txt)
			], ok ? 'success' : 'danger');
		}

		/* 面板访问地址：mihomo 的 external-controller 默认 0.0.0.0:9090，ui 挂在 /ui/ */
		var uHost = (window.location && window.location.hostname) || '192.168.9.1';
		var uLink = E('a', {
			href: 'http://' + uHost + ':9090/ui/',
			target: '_blank',
			rel: 'noopener',
			style: 'font-size:12px;font-weight:600;text-decoration:none;white-space:nowrap'
		}, '打开面板 ↗');

		function doUCheck() {
			uLatest.textContent = '正在查询 GitHub ...';
			return callUCheck().then(function(r) {
				var j = parseJson((r && r.out) || '');
				if (!j || !j.ok) {
					uLatest.textContent = '查询失败：' + ((j && j.error) || '未知错误');
					uLatest.style.color = '#c00';
					return;
				}
				var cur = j.current || '';
				uLatest.style.color = '';
				uLatest.textContent = '最新版本：' + j.tag
					+ (cur ? '（当前 ' + cur + (cur === j.tag ? '，已是最新' : '，可升级') + '）' : '');
				uLatest.title = '将下载：' + j.asset;
			});
		}

		/* 面板只装 GitHub 上最新那一份：不给版本下拉，也不吃本地上传 —— 少一个选择少一堆坑 */
		function doUInstall() {
			uLogSet('正在准备...');
			return callUInstall().then(function(r) {
				uLogSet((r && r.msg) || '');
				uNotify(r && r.ok, r && r.ok ? '面板安装完成' : '面板安装失败', (r && r.msg) || '');
				if (r && r.ok) window.setTimeout(function() { location.reload(); }, 5000);
			});
		}

		var uBtnCheck = E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.createHandlerFn(self, function() {
			return busy(this, '查询中...', doUCheck);
		}) }, '检查最新版');

		var uBtnInstall = E('button', { 'class': 'cbi-button cbi-button-action', click: ui.createHandlerFn(self, function() {
			if (!confirm('下载并安装 zashboard 最新版 ?\n\n会先把当前面板打包成 tar.gz 存到 /etc/mihomo/ui-backup，装完自动重启 mihomo（几秒断流）。'))
				return Promise.resolve();
			return busy(this, '下载中（约 3MB）...', doUInstall);
		}) }, '下载并安装最新版');

		var uBtnRollback = E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.createHandlerFn(self, function() {
			if (!confirm('回滚到上一个面板备份？')) return Promise.resolve();
			return busy(this, '回滚中...', function() {
				return callURollback().then(function(r) {
					uLogSet((r && r.msg) || '');
					uNotify(r && r.ok, r && r.ok ? '已回滚' : '回滚失败', (r && r.msg) || '');
					if (r && r.ok) window.setTimeout(function() { location.reload(); }, 5000);
				});
			});
		}) }, '回滚面板');

		var uiCard = card('Web 面板', pill(uv || '未安装', uInstalled ? 'ok' : 'warn'), [
			E('div', { 'class': 'mc-field' }, [
				E('span', { 'class': 'mc-mono' },
					uInstalled ? ('zashboard ' + (uv || 'unknown')) : '未安装面板'),
				E('span', { 'class': 'mc-grow' }),
				uInstalled ? uLink : ''
			]),
			E('div', { 'class': 'mc-meta', style: 'margin-top:6px' }, [
				metaItem('目录 ', uInfo.dir),
				metaItem('文件 ', uInstalled ? (uInfo.files || 0) : '—'),
				metaItem('体积 ', uInstalled ? fmtSize(parseInt(uInfo.size_kb || 0, 10) * 1024) : '—'),
				metaItem('安装于 ', uInfo.install_time)
			]),
			uLatest,
			E('div', { 'class': 'mc-tools' }, [ uBtnCheck, uBtnInstall ]),
			E('div', { 'class': 'mc-note' },
				'面板是 mihomo 的 Web 控制台，配置文件 external-ui 指向的目录由本页管理'
				+ '（当前 ' + (uInfo.external_ui || '-') + '）。点「下载并安装最新版」会从 GitHub 拉 '
				+ 'dist-no-fonts 包（约 2.8MB，字体走本机，省空间），装完自动重启 mihomo。'
				+ '装前会把旧面板打包成 tar.gz 存到 /etc/mihomo/ui-backup（约 2.7MB/份，'
				+ 'install 留 4 份、回滚留 1 份，同版本同内容自动复用不重复存）。'),
			E('div', { 'class': 'mc-tools' }, [ uBtnRollback ]),
			uLog
		]);

		/* ---------------- 编辑器 ---------------- */
		var edName = null;
		/* editor 必须在这里先建好空壳：openEditor() 是函数声明（会提升），
		   点“查看/编辑”时可能比下面那行 var editor = ... 更早被调用到，
		   那时 editor 还是 undefined，editor.style 直接抛 TypeError ——
		   表现出来的现象就是点了没反应。先 const 出来再往里面填内容。 */
		var editor = E('div', { 'class': 'mc-editor' });
		var edTitle = E('div', { 'class': 'mc-editor-title' }, '编辑器');
		var edArea = E('textarea', {
			'class': 'mc-code',
			spellcheck: 'false'
		});

		function openEditor(name, content) {
			edName = name;
			edTitle.textContent = '编辑器 — ' + name;
			edArea.value = content || '';
			/* 注意：CSS 里 .mc-editor 就是 display:none，这里置成 '' 等于把内联样式清空、
			   回落到 CSS 的 none，编辑器永远打不开。必须显式写 block。 */
			editor.style.display = 'block';
			/* 每次打开都回到第一行，不继承上次的滚动位置 */
			function toTop() {
				edArea.scrollTop = 0;
				edArea.scrollLeft = 0;
				if (edArea.setSelectionRange) edArea.setSelectionRange(0, 0);
			}
			toTop();
			try { edArea.focus(); } catch (e) {}
			toTop();
			if (window.requestAnimationFrame) {
				window.requestAnimationFrame(toTop);
				window.requestAnimationFrame(function() {
					window.requestAnimationFrame(toTop);
				});
			}
		}

		function saveEditor(apply) {
			if (!edName) return Promise.resolve();
			return callWrite(edName, edArea.value).then(function(r) {
				if (!r || r.error) { notify('danger', '保存失败：' + ((r && r.error) || '未知错误')); return; }
				notify('success', r.msg || '已保存');
				if (apply) {
					return callApply(edName).then(function(a) {
						notify(a && a.ok ? 'success' : 'danger',
							a && a.ok ? '已热加载，不断流' : ('热加载失败：' + ((a && a.msg) || '')));
						refresh();
					});
				}
				refresh();
			});
		}

		editor.appendChild(edTitle);
		editor.appendChild(edArea);
		editor.appendChild(E('div', { 'class': 'mc-tools' }, [
			E('button', { 'class': 'cbi-button cbi-button-save', click: ui.createHandlerFn(self, function() { return saveEditor(false); }) }, '保存'),
			E('button', { 'class': 'cbi-button cbi-button-apply', click: ui.createHandlerFn(self, function() { return saveEditor(true); }) }, '保存并热加载'),
			E('button', { 'class': 'cbi-button cbi-button-reset', click: function() { editor.style.display = 'none'; edName = null; } }, '关闭')
		]));

		/* ---------------- 文件列表 ---------------- */
		var tbody = E('tbody', {});
		var cfgPillText = E('span', {}, '0 份');
		var cfgDirNote = E('div', { 'class': 'mc-note' },
			'配置目录：' + (st.dir || '/etc/mihomo/profiles'));

		/* RPC 失败时别再假装「还没有配置文件」——那会让用户以为文件丢了。
		   明确报错 + 目录路径 + 刷新按钮，一眼能判断是空目录还是接口挂了。 */
		function listError(msg) {
			while (tbody.firstChild) tbody.removeChild(tbody.firstChild);
			tbody.appendChild(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td', colspan: 4 }, [
					E('div', { 'class': 'mc-empty' }, [
						E('div', { 'class': 'mc-empty-title', style: 'color:#c00' }, '配置文件列表读取失败'),
						E('div', { 'class': 'mc-empty-sub' },
							String(msg || '未知错误') + ' —— 点「刷新」重试')
					])
				])
			]));
		}

		/* renderList 只负责画，不发请求。refresh 发请求后调它。
		 * 首屏直接拿 load() 已经取回的 files 数据画，不再多发一次 RPC。 */
		function renderList(r) {
			/* 兼容两种返回形状：r.files（expect 已剥壳）和 r.result.files（裸 JSON-RPC） */
			var files = (r && (r.files || (r.result && r.result.files))) || [];
			var activeName = (r && (r.active || (r.result && r.result.active))) || '';
			/* 重启后 mihomo 只认 config.yaml，真正生效的文件名就丢了；
			 * rpcd 用内容 md5 反查出「来源」，这里顺手提示一句 */
			var activeOrigin = (r && (r.active_origin || (r.result && r.result.active_origin))) || '';
			if (r && r.dir) cfgDirNote.textContent = '配置目录：' + r.dir;
			var total = 0;

			/* 使用中的排最前，方便一眼看出当前跑的是哪份 */
			files.sort(function(a, b) {
				var aa = (a && a.active) ? 1 : 0, bb = (b && b.active) ? 1 : 0;
				return bb - aa;
			});

			files.forEach(function(f) { total += parseInt(f.size || 0, 10); });
			cfgVal.textContent = files.length + ' 份';
			cfgSub.textContent = files.length
				? ('合计 ' + fmtSize(total) + (activeName ? (' · 使用中：' + activeName) : ''))
				: '还没有配置';
			cfgPillText.textContent = files.length + ' 份';

			while (tbody.firstChild) tbody.removeChild(tbody.firstChild);
			if (!files.length) {
				tbody.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td', colspan: 4 }, [
						E('div', { 'class': 'mc-empty' }, [
							E('div', { 'class': 'mc-empty-title' }, '还没有配置文件'),
							E('div', { 'class': 'mc-empty-sub' },
								'往 ' + (r && r.dir ? r.dir : '/etc/mihomo/profiles')
								+ ' 里放 .yaml，或在上面选文件上传')
						])
					])
				]));
				return;
			}
			files.forEach(function(f) {
				var isActive = !!f.active || (!!activeName && f.name === activeName);
				/* title 放完整名：窄屏下文件名会被省略号截断，hover 还能看全 */
				var nameKids = [ E('strong', { title: f.name }, f.name) ];
				if (isActive)
					nameKids.push(E('span', { 'class': 'mc-badge' }, [ E('span', { 'class': 'mc-dot' }), '使用中' ]));
				/* config.yaml 是 apply 拷出来的副本时，把原始文件名带上 */
				if (isActive && activeOrigin && f.name === activeName)
					nameKids.push(E('span', { 'class': 'mc-origin',
						title: '内容与 ' + activeOrigin + ' 完全相同，切换时被拷贝成 ' + f.name }, '≡ ' + activeOrigin));

				/* 当前生效的那份不给「切换」，避免误点；其余正常 */
				var swBtn = isActive
					? E('button', { 'class': 'cbi-button cbi-button-apply', disabled: true, title: '当前正在使用' }, '使用中')
					: E('button', { 'class': 'cbi-button cbi-button-apply', click: ui.createHandlerFn(self, function() {
						return callApply(f.name).then(function(a) {
							notify(a && a.ok ? 'success' : 'danger',
								a && a.ok ? ('已切换到 ' + f.name + '，热加载不断流') : ('切换失败：' + ((a && a.msg) || '')));
							if (a && a.ok) refresh();
						});
					}) }, '切换');

				tbody.appendChild(E('tr', { 'class': 'tr' + (isActive ? ' mc-active' : '') }, [
					E('td', { 'class': 'td' }, nameKids),
					E('td', { 'class': 'td' }, [ fmtSize(f.size) ]),
					E('td', { 'class': 'td' }, [ f.mtime || '-' ]),
					/* 操作列包一层 flex：窄屏下按钮可以折行，不会把表格撑出横向滚动条 */
					E('td', { 'class': 'td' }, [
						E('div', { 'class': 'mc-actions' }, [
							E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.createHandlerFn(self, function() {
								return callRead(f.name).then(function(x) {
									if (!x || x.error) { notify('danger', (x && x.error) || '读取失败'); return; }
									openEditor(x.name, x.content);
								});
							}) }, '查看/编辑'),
							swBtn,
							E('button', { 'class': 'cbi-button cbi-button-remove', click: ui.createHandlerFn(self, function() {
								if (!confirm('确定删除 ' + f.name + ' ?')) return Promise.resolve();
								return callDel(f.name).then(function(d) {
									notify('success', (d && d.msg) || '已删除');
									if (edName === f.name) { editor.style.display = 'none'; edName = null; }
									refresh();
								});
							}) }, '删除')
						])
					])
				]));
			});
		}

		function refresh() {
			return callFiles().then(renderList, function(err) {
				cfgVal.textContent = '—';
				cfgSub.textContent = '读取失败';
				cfgPillText.textContent = '读取失败';
				listError(err && (err.message || err));
			});
		}

		/* ---------------- 上传 ---------------- */
		var upFile = E('input', { type: 'file', accept: '.yaml,.yml' });
		var upName = E('input', { 'class': 'mc-input', style: 'flex:1;min-width:180px', placeholder: '保存为文件名（可留空）' });

		function doUpload() {
			var file = upFile.files && upFile.files[0];
			if (!file) { notify('warning', '先选一个 .yaml 文件'); return Promise.resolve(); }
			var name = (upName.value || file.name || 'config.yaml').trim();
			/* 允许中文名，只把路径分隔符换掉，免得从别处粘了完整路径 */
			name = name.replace(/^.*[\/\\]/, '').replace(/[\/\\]/g, '_').trim();
			if (!name) name = 'config.yaml';
			if (!/\.ya?ml$/i.test(name)) name += '.yaml';
			return file.text().then(function(txt) {
				if (!/^\s*(proxies|proxy-providers|proxy-groups):/m.test(txt)) {
					notify('danger', '不是合法 clash 配置（缺 proxies / proxy-providers / proxy-groups 段）');
					return;
				}
				return callWrite(name, txt).then(function(r) {
					if (!r || r.error) { notify('danger', '上传失败：' + ((r && r.error) || '')); return; }
					notify('success', r.msg || ('已上传 ' + name));
					upName.value = '';
					upFile.value = '';
					refresh();
				});
			});
		}

		var table = E('table', { 'class': 'table' }, [
			E('thead', { 'class': 'thead' }, [
				E('tr', { 'class': 'tr' }, [
					E('th', { 'class': 'th' }, '文件名'),
					E('th', { 'class': 'th' }, '大小'),
					E('th', { 'class': 'th' }, '修改时间'),
					E('th', { 'class': 'th' }, '操作')
				])
			]),
			tbody
		]);

		var cfgCard = card('配置文件',
			E('span', { 'class': 'mc-pill mc-pill-info' }, [
				E('span', { 'class': 'mc-dot' }),
				cfgPillText
			]), [
			E('div', { 'class': 'mc-field' }, [
				upFile,
				upName,
				E('button', { 'class': 'cbi-button cbi-button-action', click: ui.createHandlerFn(self, doUpload) }, '上传'),
				E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.createHandlerFn(self, function() {
					var b = this;
					return busy(b, '刷新中...', function() { return refresh(); });
				}) }, '刷新')
			]),
			cfgDirNote,
			E('div', { 'class': 'mc-table-wrap' }, [ table ]),
			editor
		]);

		/* 首屏直接用 load() 已经取回的 files 画，不再多发一次 RPC。
		 * 之前这里是 refresh()，等于首屏重复请求 files —— 白白多占一个 worker。 */
		renderList(st);
		/* 版本查询要打 GitHub。mihomo 停止时(=DNS 黑洞)这两个 check 各卡 30s+，
		   uhttpd 只有 max_requests 3 个 worker，两个请求就把池子占满，
		   后面「刷新」要读文件列表的请求只能排队 → 浏览器 XHR 超时。
		   所以只在 mihomo 运行时才自动查；停止时留空让用户手动点「检查最新版」。 */
		if (st.running)
			doKCheck();
		else
			kLatest.textContent = '内核未运行，点「检查最新版」联网查询';
		if (st.running)
			doUCheck();
		else
			uLatest.textContent = '内核未运行，点「检查最新版」联网查询';

		/* Lua 兼容模式下 LuCI 会在页面底部塞一个 CBI 页脚（保存并应用/保存/重置），
		   本视图不是 form.Map，那些按钮无意义，直接摘掉 */
		function dropCbiFooter() {
			var acts = document.querySelectorAll('.cbi-page-actions');
			for (var i = 0; i < acts.length; i++)
				if (acts[i].parentNode) acts[i].parentNode.removeChild(acts[i]);
		}
		if (document.addEventListener)
			document.addEventListener('luci-loaded', dropCbiFooter);
		window.setTimeout(dropCbiFooter, 0);
		window.setTimeout(dropCbiFooter, 200);

		return E('div', { 'class': 'mc-root' }, [
			E('style', { type: 'text/css' }, MC_CSS),
			hero,
			stats,
			svcCard,
			kernelCard,
			uiCard,
			cfgCard
		]);
	}
});

'use strict';'require view';'require rpc';'require ui';'require request';

var callStatus = rpc.declare({ object: 'luci.mihomo_config', method: 'status',  expect: { result: {} } });
var callFiles  = rpc.declare({ object: 'luci.mihomo_config', method: 'files',   expect: { result: {} } });
/* 首屏一次拿全（status + files + kernel_info + ui_info）。
 * LuCI 每个 RPC 都是一次独立 HTTP，要新起一个 lua CGI 进程；
 * 4 个并发在 uhttpd max_requests=3 下必然排队，首屏肉眼可见地卡。
 * 合并成 1 个请求后只占 1 个 worker。 */
var callOverview = rpc.declare({ object: 'luci.mihomo_config', method: 'overview', expect: { result: {} } });
var callRead   = rpc.declare({ object: 'luci.mihomo_config', method: 'read',    params: [ 'name' ], expect: { result: {} } });
var callBlob   = rpc.declare({ object: 'luci.mihomo_config', method: 'blob',    params: [ 'name' ], expect: { result: {} } });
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
 *
 * 版式：状态条 -> 配置文件（主角，永远第一屏）-> 内核 / 面板（宽屏并排）。
 * 原来的 4 个统计卡已拆进各卡片标题栏和状态条，省下的竖向空间全给配置表。
 */
var MC_CSS = '\
.mc-root{\
--mc-r:14px;\
--mc-r-sm:10px;\
--mc-line:var(--border-color-low,rgba(128,128,128,.2));\
--mc-line2:var(--border-color,rgba(128,128,128,.38));\
--mc-panel:var(--background-color,#fff);\
--mc-text:var(--text-color,#222);\
--mc-dim:var(--text-color-low,#8a8a8a);\
--mc-accent:var(--main-color,#4f7cff);\
--mc-accent2:var(--main-color-high,#3358e0);\
--mc-ok:var(--success-color,#22a06b);\
--mc-err:var(--error-color,#d64545);\
--mc-warn:var(--warning-color,#d99516);\
--mc-mono:ui-monospace,SFMono-Regular,Menlo,Consolas,"Liberation Mono",monospace;\
--mc-bg2:rgba(128,128,128,.055);\
--mc-bg2:color-mix(in srgb,var(--mc-text) 5%,var(--mc-panel));\
--mc-bg3:rgba(128,128,128,.11);\
--mc-bg3:color-mix(in srgb,var(--mc-text) 9%,var(--mc-panel));\
font-size:13px;line-height:1.5;color:var(--mc-text);}\
.mc-root *{box-sizing:border-box}\
.mc-root .mc-grow{flex:1 1 auto}\
.mc-root .mc-mono{font-family:var(--mc-mono);font-size:12px;word-break:break-all}\
.mc-wrap{display:flex;flex-direction:column;gap:14px}\
\
/* ---------- 顶部状态条 ---------- */\
.mc-hero{display:flex;align-items:center;gap:14px;flex-wrap:wrap;padding:14px 18px;\
border:1px solid var(--mc-line);border-radius:var(--mc-r);background:var(--mc-panel);\
background:radial-gradient(130% 220% at 0% 0%,color-mix(in srgb,var(--mc-accent) 12%,transparent),transparent 58%),var(--mc-panel);\
box-shadow:0 1px 2px rgba(0,0,0,.04)}\
.mc-brand{display:flex;align-items:center;gap:13px;min-width:0}\
.mc-logo{flex:0 0 auto;width:42px;height:42px;border-radius:12px;display:flex;align-items:center;justify-content:center;\
font:700 19px/1 var(--mc-mono);color:#fff;background:linear-gradient(135deg,var(--mc-accent),var(--mc-accent2));\
box-shadow:0 8px 18px -10px var(--mc-accent)}\
.mc-hero-title{font-size:17px;font-weight:650;letter-spacing:-.01em;line-height:1.2}\
.mc-hero-sub{font-size:11.5px;color:var(--mc-dim);margin-top:3px;font-family:var(--mc-mono);\
overflow:hidden;text-overflow:ellipsis;white-space:nowrap}\
.mc-hero-ctl{display:flex;align-items:center;gap:10px;flex-wrap:wrap;margin-left:auto}\
\
/* 分段按钮：启动 / 停止 / 重启 合成一组，不再散落成三个独立按钮 */\
.mc-seg{display:inline-flex;align-items:stretch;border:1px solid var(--mc-line2);border-radius:9px;\
overflow:hidden;background:var(--mc-bg2)}\
.mc-root .mc-seg>.cbi-button{border:0!important;border-radius:0!important;background:transparent!important;\
box-shadow:none!important;padding:6px 13px!important;font-size:12.5px!important;transform:none!important}\
.mc-root .mc-seg>.cbi-button:not([disabled]):hover{background:var(--mc-bg3)!important;transform:none!important;box-shadow:none!important}\
.mc-root .mc-seg>.cbi-button+.cbi-button{border-left:1px solid var(--mc-line)!important}\
\
/* ---------- 药丸 / 圆点 ---------- */\
.mc-pill{display:inline-flex;align-items:center;gap:6px;padding:3px 10px;border-radius:999px;\
font-size:11.5px;font-weight:650;line-height:1.7;border:1px solid var(--mc-line);\
background:var(--mc-bg2);color:var(--mc-dim);white-space:nowrap;flex:0 0 auto}\
.mc-dot{width:6px;height:6px;border-radius:50%;background:currentColor;flex:0 0 auto}\
.mc-pill-ok{color:var(--mc-ok);border-color:color-mix(in srgb,var(--mc-ok) 35%,transparent);background:color-mix(in srgb,var(--mc-ok) 10%,transparent)}\
.mc-pill-err{color:var(--mc-err);border-color:color-mix(in srgb,var(--mc-err) 35%,transparent);background:color-mix(in srgb,var(--mc-err) 10%,transparent)}\
.mc-pill-warn{color:var(--mc-warn);border-color:color-mix(in srgb,var(--mc-warn) 35%,transparent);background:color-mix(in srgb,var(--mc-warn) 10%,transparent)}\
.mc-pill-info{color:var(--mc-accent);border-color:color-mix(in srgb,var(--mc-accent) 35%,transparent);background:color-mix(in srgb,var(--mc-accent) 10%,transparent)}\
.mc-pill-ok .mc-dot{animation:mc-pulse 2.4s ease-out infinite}\
@keyframes mc-pulse{0%{box-shadow:0 0 0 0 color-mix(in srgb,var(--mc-ok) 55%,transparent)}\
70%{box-shadow:0 0 0 7px transparent}100%{box-shadow:0 0 0 0 transparent}}\
@media (prefers-reduced-motion:reduce){.mc-pill-ok .mc-dot{animation:none}}\
\
/* ---------- 卡片 ---------- */\
.mc-card{border:1px solid var(--mc-line);border-radius:var(--mc-r);background:var(--mc-panel);\
overflow:hidden;box-shadow:0 1px 2px rgba(0,0,0,.03)}\
.mc-card-head{display:flex;align-items:center;gap:10px;padding:11px 16px;\
border-bottom:1px solid var(--mc-line);background:var(--mc-bg2)}\
.mc-card-title{font-size:13.5px;font-weight:650;letter-spacing:.01em}\
.mc-card-body{padding:16px}\
.mc-dual{display:grid;gap:14px;grid-template-columns:repeat(auto-fit,minmax(430px,1fr));align-items:start}\
\
/* ---------- 配置文件：当前生效条 ---------- */\
.mc-ab{display:flex;align-items:center;gap:9px;flex-wrap:wrap;padding:10px 14px;margin-bottom:13px;\
border-radius:var(--mc-r-sm);border:1px solid color-mix(in srgb,var(--mc-ok) 32%,transparent);\
background:color-mix(in srgb,var(--mc-ok) 8%,transparent)}\
.mc-ab.is-idle{border-color:var(--mc-line);background:var(--mc-bg2)}\
.mc-ab-key{font-size:10.5px;font-weight:700;letter-spacing:.09em;text-transform:uppercase;\
color:var(--mc-ok);white-space:nowrap}\
.mc-ab.is-idle .mc-ab-key{color:var(--mc-dim)}\
.mc-ab-name{font:600 12.5px/1.4 var(--mc-mono);word-break:break-all;min-width:0}\
.mc-ab-origin{font:11px/1.4 var(--mc-mono);color:var(--mc-dim);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}\
.mc-ab-meta{font-size:11.5px;color:var(--mc-dim);margin-left:auto;white-space:nowrap;font-family:var(--mc-mono)}\
\
/* ---------- 配置文件：拖拽上传区 ---------- */\
.mc-drop{display:flex;align-items:center;gap:12px;flex-wrap:wrap;padding:11px 13px;\
border:1.5px dashed var(--mc-line2);border-radius:var(--mc-r-sm);background:var(--mc-bg2);\
transition:border-color .15s ease,background-color .15s ease}\
.mc-drop.is-over{border-color:var(--mc-accent);background:color-mix(in srgb,var(--mc-accent) 9%,transparent)}\
.mc-drop-main{display:flex;align-items:center;gap:11px;cursor:pointer;min-width:0;flex:1 1 220px}\
.mc-drop-ico{flex:0 0 auto;width:31px;height:31px;border-radius:9px;display:flex;align-items:center;justify-content:center;\
font-size:15px;color:var(--mc-accent);background:color-mix(in srgb,var(--mc-accent) 12%,transparent)}\
.mc-drop-title{font-size:12.5px;font-weight:600}\
.mc-drop-hint{font-size:11px;color:var(--mc-dim);margin-top:2px;word-break:break-all;font-family:var(--mc-mono)}\
.mc-drop-actions{display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-left:auto}\
\
/* ---------- 配置文件：列表 ---------- */\
.mc-table-wrap{margin-top:13px;border:1px solid var(--mc-line);border-radius:var(--mc-r-sm);overflow:hidden}\
.mc-table{width:100%;border-collapse:collapse;margin:0;background:transparent}\
.mc-table th{font-size:10.5px;font-weight:700;letter-spacing:.07em;text-transform:uppercase;color:var(--mc-dim);\
text-align:left;padding:9px 14px!important;background:var(--mc-bg2);border-bottom:1px solid var(--mc-line)!important;white-space:nowrap}\
.mc-table td{padding:10px 14px!important;border-bottom:1px solid var(--mc-line)!important;\
vertical-align:middle!important;text-align:left}\
.mc-table tbody tr:last-child td{border-bottom:0}\
.mc-table tbody tr{transition:background-color .12s ease}\
.mc-table tbody tr:hover{background:var(--mc-bg2)}\
.mc-table tr.mc-active{background:color-mix(in srgb,var(--mc-ok) 6%,transparent)}\
.mc-table tr.mc-active:hover{background:color-mix(in srgb,var(--mc-ok) 10%,transparent)}\
.mc-table tr.mc-active td:first-child{box-shadow:inset 3px 0 0 var(--mc-ok)}\
.mc-table .mc-col-size,.mc-table .mc-col-time{white-space:nowrap;font-family:var(--mc-mono);font-size:11.5px;color:var(--mc-dim)}\
.mc-table .mc-col-act{text-align:right;white-space:nowrap}\
.mc-name{display:flex;align-items:center;gap:8px;min-width:0}\
.mc-name strong{font-family:var(--mc-mono);font-size:12.5px;font-weight:600;\
overflow:hidden;text-overflow:ellipsis;white-space:nowrap;max-width:26em}\
.mc-file-sub{display:none;font:11px/1.4 var(--mc-mono);color:var(--mc-dim);margin-top:3px}\
.mc-origin{display:block;margin-top:2px;font:11px/1.4 var(--mc-mono);color:var(--mc-dim);\
overflow:hidden;text-overflow:ellipsis;white-space:nowrap}\
.mc-badge{display:inline-flex;align-items:center;gap:5px;padding:1px 8px;border-radius:999px;\
font-size:10.5px;font-weight:700;vertical-align:middle;white-space:nowrap;flex:0 0 auto;\
color:var(--mc-ok);border:1px solid color-mix(in srgb,var(--mc-ok) 38%,transparent);\
background:color-mix(in srgb,var(--mc-ok) 10%,transparent)}\
.mc-badge .mc-dot{animation:mc-pulse 2.4s ease-out infinite}\
.mc-actions{display:flex;gap:6px;justify-content:flex-end;align-items:center;flex-wrap:nowrap}\
.mc-root .mc-actions .cbi-button{margin:0!important;padding:4px 11px!important;font-size:12px!important;\
border-radius:7px!important;flex:0 0 auto;white-space:nowrap}\
.mc-empty{padding:24px 10px;text-align:center}\
.mc-empty-title{font-size:12.5px;font-weight:650;margin-bottom:4px}\
.mc-empty-sub{font-size:11.5px;color:var(--mc-dim);font-family:var(--mc-mono);word-break:break-all}\
\
/* ---------- 编辑器 ---------- */\
.mc-editor{display:none;margin-top:13px;border:1px solid var(--mc-line2);border-radius:var(--mc-r-sm);\
overflow:hidden;background:var(--mc-panel)}\
.mc-editor.is-open{display:block}\
.mc-ed-head{display:flex;align-items:center;gap:10px;padding:9px 13px;border-bottom:1px solid var(--mc-line);background:var(--mc-bg2)}\
.mc-ed-title{font:600 12.5px/1.4 var(--mc-mono);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}\
.mc-ed-title.is-dirty::after{content:" ●";color:var(--mc-warn)}\
.mc-ed-count{font:11.5px/1.4 var(--mc-mono);color:var(--mc-dim);white-space:nowrap}\
.mc-code-box{display:flex;height:432px;background:var(--mc-panel)}\
.mc-gutter{flex:0 0 auto;min-width:3.4em;padding:12px 8px 12px 12px;overflow:hidden;text-align:right;\
font:12px/20px var(--mc-mono);color:var(--mc-dim);user-select:none;white-space:pre;\
background:var(--mc-bg2);border-right:1px solid var(--mc-line)}\
.mc-code{flex:1 1 auto;min-width:0;height:100%;padding:12px 14px;border:0;outline:none;resize:none;\
background:transparent;color:var(--mc-text);font:12px/20px var(--mc-mono);white-space:pre;\
overflow:auto;tab-size:2}\
.mc-code:focus{box-shadow:inset 0 0 0 2px color-mix(in srgb,var(--mc-accent) 32%,transparent)}\
.mc-ed-foot{display:flex;align-items:center;gap:8px;padding:9px 13px;border-top:1px solid var(--mc-line);\
background:var(--mc-bg2);flex-wrap:wrap}\
.mc-ed-hint{font-size:11px;color:var(--mc-dim)}\
\
/* ---------- 内核 / 面板 ---------- */\
.mc-meta{display:flex;flex-wrap:wrap;gap:5px 16px;font-size:11.5px;color:var(--mc-dim)}\
.mc-meta b{color:var(--mc-text);font-weight:600;font-family:var(--mc-mono)}\
.mc-tools{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin-top:12px}\
.mc-note{margin-top:10px;font-size:11px;line-height:1.65;color:var(--mc-dim)}\
.mc-log{display:none;margin:12px 0 0;padding:10px 12px;border-radius:9px;max-height:200px;overflow:auto;\
border:1px solid var(--mc-line);background:var(--mc-bg2);font:11.5px/1.6 var(--mc-mono);\
white-space:pre-wrap;word-break:break-all}\
.mc-field{display:flex;flex-wrap:wrap;gap:8px;align-items:center}\
\
/* ---------- 主题控件微调 ---------- */\
.mc-root .cbi-button{border-radius:8px!important;padding:6px 14px!important;font-size:12.5px;font-weight:500;\
transition:transform .12s ease,box-shadow .12s ease,filter .12s ease}\
/* 中性按钮默认是灰底灰字，深色主题下几乎看不出可点。改成描边幽灵按钮。 */\
.mc-root .cbi-button-neutral{background:var(--mc-panel)!important;color:var(--mc-text)!important;\
border:1px solid var(--mc-line2)!important;box-shadow:none!important}\
.mc-root .cbi-button-neutral:not([disabled]):hover{background:var(--mc-bg3)!important;\
border-color:var(--mc-accent)!important;color:var(--mc-accent)!important}\
/* 内核上传：藏掉原生 file 控件，用 label 当按钮，省得出现「Choose File / No file chosen」 */\
.mc-file-btn{display:inline-flex;align-items:center;gap:7px;padding:6px 13px;border-radius:8px;\
border:1px solid var(--mc-line2);background:var(--mc-panel);color:var(--mc-text);\
font-size:12.5px;font-weight:500;cursor:pointer;white-space:nowrap;\
transition:border-color .15s ease,color .15s ease,background-color .15s ease}\
.mc-file-btn:hover{border-color:var(--mc-accent);color:var(--mc-accent);background:var(--mc-bg2)}\
.mc-file-btn input{display:none}\
.mc-file-name{font:11.5px/1.4 var(--mc-mono);color:var(--mc-dim);max-width:16em;\
overflow:hidden;text-overflow:ellipsis;white-space:nowrap}\
.mc-root .cbi-button:not([disabled]):hover{transform:translateY(-1px);box-shadow:0 5px 14px -8px rgba(0,0,0,.5)}\
.mc-root .cbi-button:focus-visible{outline:2px solid var(--mc-accent);outline-offset:2px}\
.mc-root .cbi-input-select,.mc-root .mc-input{border-radius:8px;border:1px solid var(--mc-line2);\
background:var(--mc-panel);color:var(--mc-text);padding:6px 11px;font-size:12.5px;\
transition:border-color .15s ease,box-shadow .15s ease}\
.mc-root .cbi-input-select:focus,.mc-root .mc-input:focus{outline:none;border-color:var(--mc-accent);\
box-shadow:0 0 0 3px color-mix(in srgb,var(--mc-accent) 18%,transparent)}\
.mc-root input[type=file]{font-size:12px;color:var(--mc-dim);max-width:100%}\
.mc-root input[type=file]::file-selector-button{margin-right:9px;padding:6px 13px;border-radius:8px;\
cursor:pointer;border:1px solid var(--mc-line2);background:var(--mc-bg2);color:var(--mc-text);\
font-size:12px;transition:background-color .15s ease}\
.mc-root input[type=file]::file-selector-button:hover{background:var(--mc-bg3)}\
.mc-switch{position:relative;display:inline-flex;align-items:center;gap:8px;cursor:pointer;\
user-select:none;font-size:12.5px;white-space:nowrap}\
.mc-switch input{position:absolute;width:0;height:0;opacity:0}\
.mc-switch-track{position:relative;flex:0 0 auto;width:36px;height:20px;border-radius:999px;\
background:var(--mc-line2);transition:background-color .18s ease}\
.mc-switch-track::after{content:"";position:absolute;top:3px;left:3px;width:14px;height:14px;\
border-radius:50%;background:#fff;box-shadow:0 1px 3px rgba(0,0,0,.35);\
transition:transform .18s cubic-bezier(.4,0,.2,1)}\
.mc-switch input:checked+.mc-switch-track{background:var(--mc-ok)}\
.mc-switch input:checked+.mc-switch-track::after{transform:translateX(16px)}\
.mc-switch input:focus-visible+.mc-switch-track{outline:2px solid var(--mc-accent);outline-offset:2px}\
.mc-root .cbi-button[disabled]{opacity:.55;filter:grayscale(1);transform:none!important;\
box-shadow:none!important;cursor:not-allowed}\
\
/* ---------- 窄屏 ---------- */\
@media (max-width:900px){.mc-dual{grid-template-columns:1fr}}\
@media (max-width:640px){\
.mc-hero{padding:12px 14px}\
.mc-hero-ctl{margin-left:0;width:100%}\
.mc-card-body{padding:13px}\
.mc-table-wrap{border:0;border-radius:0}\
.mc-table,.mc-table tbody{display:block}\
.mc-table thead{display:none}\
.mc-table tbody tr{display:block;padding:11px 12px;border-bottom:1px solid var(--mc-line);border-radius:0}\
.mc-table tbody tr:last-child{border-bottom:0}\
.mc-table td{display:block!important;padding:0!important;border:0!important}\
.mc-table .mc-col-size,.mc-table .mc-col-time{display:none!important}\
.mc-table .mc-col-act{text-align:left}\
.mc-file-sub{display:block}\
.mc-table tr.mc-active{box-shadow:inset 3px 0 0 var(--mc-ok)}\
.mc-table tr.mc-active td:first-child{box-shadow:none}\
.mc-name strong{max-width:100%}\
.mc-actions{justify-content:flex-start;margin-top:9px;gap:7px}\
.mc-root .mc-actions .cbi-button{flex:1 1 0;text-align:center;padding:6px 4px!important;font-size:11.5px!important}\
.mc-root .mc-actions .cbi-button-remove{flex:1 1 0;padding:6px 4px!important}\
.mc-code-box{height:340px}\
.mc-gutter{min-width:2.8em;padding:12px 6px 12px 9px}\
.mc-ab-meta{margin-left:0;width:100%}\
.mc-drop-actions{width:100%;margin-left:0}\
.mc-drop-actions .mc-input{flex:1 1 100%}\
}';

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

/* ---------------------------------------------------------------- 下载
 * 配置文件在 /etc/mihomo/profiles/ 下，不在 uhttpd 文档根（/www）上，
 * 所以不能直接 <a download href="/etc/...">，指过去必 404。
 *
 * 走现有 JSON-RPC 取 base64，前端还原成 Blob 再触发下载：
 *   - 不新增 CGI，不用另做鉴权（ubus 的 ACL 已经管住了）
 *   - base64 是纯 ASCII，不用担心 JSON/shell 转义把 \r\n 吃掉
 *   - Blob + createObjectURL 全程留在页面里，不必落临时文件
 */
function b64ToBytes(b64) {
	var bin = atob(b64), n = bin.length, out = new Uint8Array(n);
	for (var i = 0; i < n; i++) out[i] = bin.charCodeAt(i) & 0xff;
	return out;
}

function saveBlob(bytes, name) {
	/* type 给 octet-stream：浏览器一律走「下载」而不是「内联预览」 */
	var url = URL.createObjectURL(new Blob([ bytes ], { type: 'application/octet-stream' }));
	var a = document.createElement('a');
	a.href = url;
	a.download = name;
	/* 必须挂进 DOM，Firefox 里游离节点的 click() 不触发下载 */
	a.style.display = 'none';
	document.body.appendChild(a);
	a.click();
	/* 立刻 revoke 在部分 WebKit 上会把还没开始的下载掐掉，延后一点 */
	setTimeout(function() {
		document.body.removeChild(a);
		URL.revokeObjectURL(url);
	}, 2000);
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
		var running = !!st.running;

		/* ---------------- 通用小组件 ---------------- */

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

		function metaItem(k, v) {
			return E('span', {}, [ k, E('b', {}, v || '—') ]);
		}

		function busy(btn, label, work) {
			var old = btn.textContent;
			btn.disabled = true;
			btn.textContent = label;
			return work().then(function(v) { btn.disabled = false; btn.textContent = old; return v; },
				function(e) { btn.disabled = false; btn.textContent = old; throw e; });
		}

		/* 长文本塞通知里：等宽 + 限高滚动，别把通知撑成一堵墙 */
		function richMsg(txt) {
			return E('div', { style: 'font-size:12px;font-family:monospace;white-space:pre-wrap;max-height:260px;overflow:auto' }, txt || '');
		}

		/* ---------------- 服务动作 ---------------- */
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

		/* ---------------- 顶部状态条 ----------------
		 * 原来的「服务」卡片整块搬到这里：状态 + 启停 + 自启，一行看完。
		 * 省下来的首屏空间全部让给下面的配置文件。 */
		var hero = E('div', { 'class': 'mc-hero' }, [
			E('div', { 'class': 'mc-brand' }, [
				E('div', { 'class': 'mc-logo' }, 'M'),
				E('div', { style: 'min-width:0' }, [
					E('div', { 'class': 'mc-hero-title' }, 'mihomo'),
					E('div', { 'class': 'mc-hero-sub', title: st.version || '' },
						running
							? ('PID ' + (st.pid || '-') + ' · ' + (shortVer(st.version) || '版本未知'))
							: '内核未运行 · 配置与内核仍可管理')
				])
			]),
			E('div', { 'class': 'mc-hero-ctl' }, [
				pill(running ? '运行中' : '已停止', running ? 'ok' : 'err'),
				E('div', { 'class': 'mc-seg' }, [
					E('button', {
						'class': 'cbi-button cbi-button-action',
						disabled: running ? true : null,
						click: ui.createHandlerFn(self, function() {
							return running ? notify('info', 'mihomo 已在运行') : doSvc('start');
						})
					}, '启动'),
					E('button', {
						'class': 'cbi-button cbi-button-neutral',
						disabled: running ? null : true,
						click: ui.createHandlerFn(self, function() {
							return running ? doSvc('stop') : notify('info', 'mihomo 未运行');
						})
					}, '停止'),
					E('button', {
						'class': 'cbi-button cbi-button-apply',
						click: ui.createHandlerFn(self, function() { return doSvc('restart'); })
					}, '重启')
				]),
				E('label', { 'class': 'mc-switch' }, [
					autoChk,
					E('span', { 'class': 'mc-switch-track' }),
					E('span', {}, '开机自启')
				])
			])
		]);

		/* ================================================================
		 * 配置文件 —— 页面主角，紧跟状态条
		 * ================================================================ */

		var tbody = E('tbody', {});
		var cfgCount = E('span', {}, '0 份');
		var cfgDirNote = E('div', { 'class': 'mc-note' },
			'配置目录：' + (st.dir || '/etc/mihomo/profiles'));

		/* 当前生效条：一眼看出内核现在跑的是哪份文件。
		 * 重启后 mihomo 只认 config.yaml，真正生效的文件名会丢；
		 * rpcd 用内容 md5 反查出「来源」，这里用 ≡ 标出来。 */
		var abBar = E('div', { 'class': 'mc-ab' });

		function renderActiveBar(activeName, activeOrigin, files) {
			while (abBar.firstChild) abBar.removeChild(abBar.firstChild);
			var f = null;
			for (var i = 0; i < files.length; i++)
				if (files[i] && files[i].name === activeName) { f = files[i]; break; }

			if (!activeName) {
				abBar.className = 'mc-ab is-idle';
				abBar.appendChild(E('span', { 'class': 'mc-ab-key' }, '未生效'));
				abBar.appendChild(E('span', { 'class': 'mc-ab-name' },
					running ? '未识别到当前配置来源' : 'mihomo 已停止'));
				abBar.appendChild(E('div', { 'class': 'mc-grow' }));
				abBar.appendChild(E('span', { 'class': 'mc-ab-meta' },
					files.length ? '点列表里的「切换」启用一份' : '先上传一份配置'));
				return;
			}

			abBar.className = 'mc-ab';
			abBar.appendChild(E('span', { 'class': 'mc-ab-key' }, '当前生效'));
			abBar.appendChild(E('span', { 'class': 'mc-ab-name' }, activeName));
			if (activeOrigin && activeOrigin !== activeName)
				abBar.appendChild(E('span', { 'class': 'mc-ab-origin',
					title: '内容与 ' + activeOrigin + ' 完全相同，切换时被拷贝成 ' + activeName }, '≡ ' + activeOrigin));
			abBar.appendChild(E('div', { 'class': 'mc-grow' }));
			abBar.appendChild(E('span', { 'class': 'mc-ab-meta' },
				(f ? fmtSize(f.size) + ' · ' : '') + (running ? '已热加载，不断流' : '内核未运行')));
		}

		/* ---------------- 上传区 ---------------- */
		var upFile = E('input', { type: 'file', accept: '.yaml,.yml', style: 'display:none' });
		/* 拖拽进来的文件塞不进 input.files，单独存一份 */
		var pendingFile = null;
		var upName = E('input', { 'class': 'mc-input', style: 'flex:1 1 150px;min-width:120px',
			placeholder: '保存为（留空用原文件名）' });
		var upHint = E('div', { 'class': 'mc-drop-hint' }, '未选择文件 · 支持 .yaml / .yml');

		function currentFile() {
			return pendingFile || (upFile.files && upFile.files[0]) || null;
		}

		function setPending(f) {
			pendingFile = f || null;
			if (f) {
				upHint.textContent = '已选择：' + f.name + '（' + fmtSize(f.size) + '）';
				if (!upName.value) upName.value = f.name;
			}
			else {
				upHint.textContent = '未选择文件 · 支持 .yaml / .yml';
			}
		}

		var upBtn = E('button', { 'class': 'cbi-button cbi-button-action',
			click: ui.createHandlerFn(self, doUpload) }, '上传');

		var dropMain = E('div', { 'class': 'mc-drop-main' }, [
			E('div', { 'class': 'mc-drop-ico' }, '⇪'),
			E('div', { style: 'min-width:0' }, [
				E('div', { 'class': 'mc-drop-title' }, '拖拽 .yaml 到这里，或点此选择'),
				upHint
			])
		]);
		dropMain.addEventListener('click', function() { upFile.click(); });

		var dropzone = E('div', { 'class': 'mc-drop' }, [
			upFile,
			dropMain,
			E('div', { 'class': 'mc-drop-actions' }, [
				upName,
				upBtn,
				E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.createHandlerFn(self, function() {
					return busy(this, '刷新中...', function() { return refresh(); });
				}) }, '刷新')
			])
		]);

		upFile.addEventListener('change', function() {
			pendingFile = null;
			setPending(upFile.files && upFile.files[0]);
		});

		dropzone.addEventListener('dragover', function(ev) {
			ev.preventDefault();
			dropzone.classList.add('is-over');
		});
		dropzone.addEventListener('dragleave', function() { dropzone.classList.remove('is-over'); });
		dropzone.addEventListener('drop', function(ev) {
			ev.preventDefault();
			dropzone.classList.remove('is-over');
			var f = ev.dataTransfer && ev.dataTransfer.files && ev.dataTransfer.files[0];
			if (!f) return;
			if (!/\.ya?ml$/i.test(f.name)) { notify('warning', '只支持 .yaml / .yml 文件'); return; }
			setPending(f);
		});

		function doUpload() {
			var file = currentFile();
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
					setPending(null);
					refresh();
				});
			});
		}

		/* ---------------- 列表 ---------------- */

		/* RPC 失败时别再假装「还没有配置文件」——那会让用户以为文件丢了。
		   明确报错 + 目录路径 + 刷新按钮，一眼能判断是空目录还是接口挂了。 */
		function listError(msg) {
			while (tbody.firstChild) tbody.removeChild(tbody.firstChild);
			tbody.appendChild(E('tr', {}, [
				E('td', { colspan: 4 }, [
					E('div', { 'class': 'mc-empty' }, [
						E('div', { 'class': 'mc-empty-title', style: 'color:var(--mc-err)' }, '配置文件列表读取失败'),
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
			var activeOrigin = (r && (r.active_origin || (r.result && r.result.active_origin))) || '';
			if (r && r.dir) cfgDirNote.textContent = '配置目录：' + r.dir;
			var total = 0;

			/* 使用中的排最前，方便一眼看出当前跑的是哪份 */
			files.sort(function(a, b) {
				var aa = (a && a.active) ? 1 : 0, bb = (b && b.active) ? 1 : 0;
				return bb - aa;
			});

			files.forEach(function(f) { total += parseInt(f.size || 0, 10); });
			cfgCount.textContent = files.length ? (files.length + ' 份 · ' + fmtSize(total)) : '0 份';

			renderActiveBar(activeName, activeOrigin, files);

			while (tbody.firstChild) tbody.removeChild(tbody.firstChild);
			if (!files.length) {
				tbody.appendChild(E('tr', {}, [
					E('td', { colspan: 4 }, [
						E('div', { 'class': 'mc-empty' }, [
							E('div', { 'class': 'mc-empty-title' }, '还没有配置文件'),
							E('div', { 'class': 'mc-empty-sub' },
								'往 ' + (r && r.dir ? r.dir : '/etc/mihomo/profiles')
								+ ' 里放 .yaml，或直接把文件拖到上面的虚线框')
						])
					])
				]));
				return;
			}

			files.forEach(function(f) {
				var isActive = !!f.active || (!!activeName && f.name === activeName);

				var nameKids = [ E('strong', { title: f.name }, f.name) ];
				if (isActive)
					nameKids.push(E('span', { 'class': 'mc-badge' }, [ E('span', { 'class': 'mc-dot' }), '使用中' ]));

				/* 窄屏把「大小 · 时间」并进文件名下面一行，省掉两列 */
				var nameCell = E('td', {}, [
					E('div', { 'class': 'mc-name' }, nameKids),
					E('div', { 'class': 'mc-file-sub' }, fmtSize(f.size) + ' · ' + (f.mtime || '-')),
					(isActive && activeOrigin && activeOrigin !== f.name)
						? E('span', { 'class': 'mc-origin', title: '内容与 ' + activeOrigin + ' 完全相同' }, '≡ ' + activeOrigin)
						: ''
				]);

				/* 当前生效的那份不给「切换」，避免误点；其余正常 */
				var acts = [
					E('button', { 'class': 'cbi-button cbi-button-neutral', click: ui.createHandlerFn(self, function() {
						return callRead(f.name).then(function(x) {
							if (!x || x.error) { notify('danger', (x && x.error) || '读取失败'); return; }
							openEditor(x.name, x.content);
						});
					}) }, '编辑'),
					E('button', { 'class': 'cbi-button cbi-button-neutral', title: '下载到本机', click: ui.createHandlerFn(self, function() {
						return callBlob(f.name).then(function(b) {
							if (!b || b.error || !b.b64) {
								notify('danger', (b && b.error) || '下载失败：没有拿到文件内容');
								return;
							}
							var bytes;
							try {
								bytes = b64ToBytes(b.b64);
							} catch (e) {
								notify('danger', '下载失败：内容解码出错');
								return;
							}
							saveBlob(bytes, f.name);
							/* 下载本身浏览器就有反馈，这里只给一条轻提示。
							 * 用 info 不用 success：连点几个文件不该刷出一排绿条糊住页头。 */
							notify('info', '已开始下载 ' + f.name + '（' + fmtSize(bytes.length) + '）');
						});
					}) }, '下载')
				];
				if (!isActive) {
					acts.push(E('button', { 'class': 'cbi-button cbi-button-apply', click: ui.createHandlerFn(self, function() {
						return callApply(f.name).then(function(a) {
							notify(a && a.ok ? 'success' : 'danger',
								a && a.ok ? ('已切换到 ' + f.name + '，热加载不断流') : ('切换失败：' + ((a && a.msg) || '')));
							if (a && a.ok) refresh();
						});
					}) }, '切换'));
				}
				acts.push(E('button', { 'class': 'cbi-button cbi-button-remove', click: ui.createHandlerFn(self, function() {
					if (!confirm('确定删除 ' + f.name + ' ?')) return Promise.resolve();
					return callDel(f.name).then(function(d) {
						notify('success', (d && d.msg) || '已删除');
						if (edName === f.name) closeEditor();
						refresh();
					});
				}) }, '删除'));

				tbody.appendChild(E('tr', { 'class': 'mc-tr' + (isActive ? ' mc-active' : '') }, [
					nameCell,
					E('td', { 'class': 'mc-col-size' }, [ fmtSize(f.size) ]),
					E('td', { 'class': 'mc-col-time' }, [ f.mtime || '-' ]),
					E('td', { 'class': 'mc-col-act' }, [ E('div', { 'class': 'mc-actions' }, acts) ])
				]));
			});
		}

		function refresh() {
			return callFiles().then(renderList, function(err) {
				cfgCount.textContent = '读取失败';
				listError(err && (err.message || err));
			});
		}

		/* ---------------- 编辑器 ---------------- */
		var edName = null;
		var editor = E('div', { 'class': 'mc-editor' });
		var edTitle = E('div', { 'class': 'mc-ed-title' }, '编辑器');
		var edCount = E('div', { 'class': 'mc-ed-count' }, '');
		var edGutter = E('div', { 'class': 'mc-gutter' }, '1');
		var edArea = E('textarea', { 'class': 'mc-code', spellcheck: 'false', wrap: 'off' });

		/* 行号槽和文本域用同一套 font-size/line-height（12px/20px），
		 * 行号才能和代码行严格对齐；只同步纵向滚动。 */
		function syncGutter() {
			var n = edArea.value.split('\n').length;
			var s = '';
			for (var i = 1; i <= n; i++) s += i + '\n';
			edGutter.textContent = s;
			edGutter.scrollTop = edArea.scrollTop;
			edCount.textContent = n + ' 行 · ' + edArea.value.length + ' 字符';
		}

		edArea.addEventListener('input', function() {
			if (edName) edTitle.classList.add('is-dirty');
			syncGutter();
		});
		edArea.addEventListener('scroll', function() { edGutter.scrollTop = edArea.scrollTop; });
		edArea.addEventListener('keydown', function(ev) {
			if ((ev.ctrlKey || ev.metaKey) && (ev.key === 's' || ev.key === 'S')) {
				ev.preventDefault();
				saveEditor(!!ev.shiftKey);
			}
			else if (ev.key === 'Escape') {
				ev.preventDefault();
				closeEditor();
			}
			/* Tab 缩进两格，别让焦点跳走 */
			else if (ev.key === 'Tab') {
				ev.preventDefault();
				var s = edArea.selectionStart, e2 = edArea.selectionEnd;
				edArea.value = edArea.value.slice(0, s) + '  ' + edArea.value.slice(e2);
				edArea.selectionStart = edArea.selectionEnd = s + 2;
				edTitle.classList.add('is-dirty');
				syncGutter();
			}
		});

		function openEditor(name, content) {
			edName = name;
			edTitle.textContent = '编辑器 — ' + name;
			edTitle.classList.remove('is-dirty');
			edArea.value = content || '';
			editor.classList.add('is-open');
			syncGutter();
			/* 每次打开都回到第一行，不继承上次的滚动位置 */
			function toTop() {
				edArea.scrollTop = 0;
				edArea.scrollLeft = 0;
				edGutter.scrollTop = 0;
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

		function closeEditor() {
			editor.classList.remove('is-open');
			edName = null;
			edArea.value = '';
			edTitle.classList.remove('is-dirty');
		}

		function saveEditor(apply) {
			if (!edName) return Promise.resolve();
			var name = edName;
			return callWrite(name, edArea.value).then(function(r) {
				if (!r || r.error) { notify('danger', '保存失败：' + ((r && r.error) || '未知错误')); return; }
				edTitle.classList.remove('is-dirty');
				notify('success', r.msg || '已保存');
				if (apply) {
					return callApply(name).then(function(a) {
						notify(a && a.ok ? 'success' : 'danger',
							a && a.ok ? '已热加载，不断流' : ('热加载失败：' + ((a && a.msg) || '')));
						refresh();
					});
				}
				refresh();
			});
		}

		editor.appendChild(E('div', { 'class': 'mc-ed-head' }, [
			edTitle,
			E('div', { 'class': 'mc-grow' }),
			edCount,
			E('button', { 'class': 'cbi-button cbi-button-reset', style: 'padding:3px 9px!important',
				title: '关闭 (Esc)', click: function() { closeEditor(); } }, '✕')
		]));
		editor.appendChild(E('div', { 'class': 'mc-code-box' }, [ edGutter, edArea ]));
		editor.appendChild(E('div', { 'class': 'mc-ed-foot' }, [
			E('span', { 'class': 'mc-ed-hint' }, 'Ctrl+S 保存 · Ctrl+Shift+S 保存并热加载 · Esc 关闭'),
			E('div', { 'class': 'mc-grow' }),
			E('button', { 'class': 'cbi-button cbi-button-save',
				click: ui.createHandlerFn(self, function() { return saveEditor(false); }) }, '保存'),
			E('button', { 'class': 'cbi-button cbi-button-apply',
				click: ui.createHandlerFn(self, function() { return saveEditor(true); }) }, '保存并热加载')
		]));

		var table = E('table', { 'class': 'mc-table' }, [
			E('thead', {}, [
				E('tr', {}, [
					E('th', {}, '文件名'),
					E('th', { 'class': 'mc-col-size' }, '大小'),
					E('th', { 'class': 'mc-col-time' }, '修改时间'),
					E('th', { 'class': 'mc-col-act' }, '操作')
				])
			]),
			tbody
		]);

		var cfgCard = card('配置文件',
			E('span', { 'class': 'mc-pill mc-pill-info' }, [
				E('span', { 'class': 'mc-dot' }),
				cfgCount
			]), [
			abBar,
			dropzone,
			cfgDirNote,
			E('div', { 'class': 'mc-table-wrap' }, [ table ]),
			editor
		]);

		/* ================================================================
		 * 内核
		 * ================================================================ */
		var kLatest = E('div', { 'class': 'mc-note' }, '最新正式版：未查询');
		var kLog = E('pre', { 'class': 'mc-log' });

		function kLogSet(txt) {
			kLog.textContent = txt || '';
			kLog.style.display = txt ? '' : 'none';
		}

		function kNotify(ok, title, txt) {
			ui.addNotification(null, [
				E('p', {}, title),
				richMsg(txt)
			], ok ? 'success' : 'danger');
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

		var kVerSel = E('select', { 'class': 'cbi-input-select', style: 'min-width:180px' }, [
			E('option', { value: 'release' }, '正式版'),
			E('option', { value: 'alpha' }, '测试版（alpha）')
		]);
		var kFileName = E('span', { 'class': 'mc-file-name' }, '未选择文件');
		var kFileInput = E('input', { type: 'file' });
		kFileInput.addEventListener('change', function() {
			var f = kFileInput.files && kFileInput.files[0];
			kFileName.textContent = f ? (f.name + ' · ' + fmtSize(f.size)) : '未选择文件';
		});
		var kFilePick = E('label', { 'class': 'mc-file-btn', title: '选择本机内核文件（.gz 或裸二进制）' }, [
			kFileInput,
			E('span', {}, '⇪'),
			E('span', {}, '选择内核文件')
		]);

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
			E('div', { 'class': 'mc-tools' }, [ kFilePick, kFileName, kBtnUpload ]),
			E('div', { 'class': 'mc-note' },
				'下拉只选通道：正式版取 GitHub 最新 vX.Y.Z，测试版取 alpha 滚动发布'
				+ '（tag 恒定、资源名带 commit 短 sha）。也可上传本机内核文件（.gz 或裸二进制）'
				+ '离线装；安装前自动备份到 /etc/mihomo/kernel-backup/，随时可回滚。'),
			E('div', { 'class': 'mc-tools' }, [ kBtnRollback ]),
			kLog
		]);

		/* ================================================================
		 * Web 面板 (zashboard)
		 * ================================================================ */
		var uLatest = E('div', { 'class': 'mc-note' }, '最新版本：未查询');
		var uLog = E('pre', { 'class': 'mc-log' });

		function uLogSet(txt) {
			uLog.textContent = txt || '';
			uLog.style.display = txt ? '' : 'none';
		}

		function uNotify(ok, title, txt) {
			ui.addNotification(null, [
				E('p', {}, title),
				richMsg(txt)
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

		/* ---------------- 首屏填充 ---------------- */
		/* 首屏直接用 load() 已经取回的 files 画，不再多发一次 RPC。
		 * 之前这里是 refresh()，等于首屏重复请求 files —— 白白多占一个 worker。 */
		renderList(st);
		/* 版本查询要打 GitHub。mihomo 停止时(=DNS 黑洞)这两个 check 各卡 30s+，
		   uhttpd 只有 max_requests 3 个 worker，两个请求就把池子占满，
		   后面「刷新」要读文件列表的请求只能排队 → 浏览器 XHR 超时。
		   所以只在 mihomo 运行时才自动查；停止时留空让用户手动点「检查最新版」。 */
		if (running) {
			doKCheck();
			doUCheck();
		}
		else {
			kLatest.textContent = '内核未运行，点「检查最新版」联网查询';
			uLatest.textContent = '内核未运行，点「检查最新版」联网查询';
		}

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
			E('div', { 'class': 'mc-wrap' }, [
				hero,
				cfgCard,
				E('div', { 'class': 'mc-dual' }, [ kernelCard, uiCard ])
			])
		]);
	}
});

/* Telun brand & product study — additions on top of components.js (the earlier "Quiet Bridge" study).
   Renames the product, swaps the icon and adds the Telun-specific surfaces:
   brand marks, the notch "Presence" surface, native-surface mock-ups and new Android screens.
   Design artefact only. */

const T = (() => {
const { I, M, linkGlyph, menuGlyph, qr } = B;

// ---------- brand marks ----------
let uid = 0;
// The Pair: two equal nodes joined by a bar. Peers, no master. Draws the connection state.
function pair({ size = 64, mode = 'wifi', color = 'url(#tg)', bar } = {}) {
  const id = 'tp' + (++uid);
  const fill = color === 'url(#tg)' ? `url(#${id})` : color;
  const barEl = {
    wifi: `<rect x="22" y="28.5" width="20" height="7" rx="3.5" fill="${fill}"/>`,
    ble: `<circle cx="26" cy="32" r="2.6" fill="${fill}"/><circle cx="32" cy="32" r="2.6" fill="${fill}"/><circle cx="38" cy="32" r="2.6" fill="${fill}"/>`,
    off: `<rect x="21" y="29.5" width="6" height="5" rx="2.5" fill="${fill}" opacity=".55"/><rect x="37" y="29.5" width="6" height="5" rx="2.5" fill="${fill}" opacity=".55"/>`,
  }[mode] || '';
  const hollow = mode === 'off';
  const node = cx => hollow ? `<circle cx="${cx}" cy="32" r="9" fill="none" stroke="${fill}" stroke-width="4"/>` : `<circle cx="${cx}" cy="32" r="11" fill="${fill}"/>`;
  return `<svg width="${size}" height="${size}" viewBox="0 0 64 64" aria-hidden="true"><defs><linearGradient id="${id}" x1="0" x2="1" y1="0" y2="1"><stop offset="0" stop-color="#7EE8FF"/><stop offset=".55" stop-color="#19D3FF"/><stop offset="1" stop-color="#1E6BFF"/></linearGradient></defs>${node(14)}${barEl}${node(50)}</svg>`;
}
// Alternative symbol concepts explored on the brand board.
function orbitMark(size = 64) {
  return `<svg width="${size}" height="${size}" viewBox="0 0 64 64" aria-hidden="true"><ellipse cx="32" cy="32" rx="26" ry="11" fill="none" stroke="#19D3FF" stroke-width="3.5" transform="rotate(-24 32 32)"/><circle cx="32" cy="32" r="8" fill="#E6ECF5"/><circle cx="53" cy="22" r="5" fill="#19D3FF"/></svg>`;
}
function signalT(size = 64) {
  return `<svg width="${size}" height="${size}" viewBox="0 0 64 64" aria-hidden="true"><path d="M30 12v34c0 5 3 7 8 7" fill="none" stroke="#E6ECF5" stroke-width="6" stroke-linecap="round"/><path d="M12 24h40" stroke="#19D3FF" stroke-width="6" stroke-linecap="round" stroke-dasharray="1 9"/></svg>`;
}
// App icon: macOS squircle (Icon Composer-style layers: background, glass, glyph).
function appIcon(size = 128, { shape = 'mac', dark = false } = {}) {
  const id = 'ti' + (++uid);
  const r = shape === 'android' ? size / 2 : size * .2237;
  const bg = dark ? ['#0E1220', '#05070D'] : ['#0D2470', '#040B2C'];
  return `<svg width="${size}" height="${size}" viewBox="0 0 ${size} ${size}" aria-label="Telun app icon"><defs>
    <linearGradient id="${id}b" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${bg[0]}"/><stop offset="1" stop-color="${bg[1]}"/></linearGradient>
    <radialGradient id="${id}h" cx=".3" cy=".1" r=".9"><stop offset="0" stop-color="#fff" stop-opacity=".22"/><stop offset=".5" stop-color="#fff" stop-opacity="0"/></radialGradient>
    <linearGradient id="${id}g" x1="0" x2="1" y1="0" y2="1"><stop offset="0" stop-color="#8CEBFF"/><stop offset=".5" stop-color="#19D3FF"/><stop offset="1" stop-color="#2A72FF"/></linearGradient>
    <filter id="${id}s" x="-20%" y="-20%" width="140%" height="160%"><feDropShadow dx="0" dy="${size * .02}" stdDeviation="${size * .03}" flood-color="#19D3FF" flood-opacity=".45"/></filter></defs>
    <rect width="${size}" height="${size}" rx="${r}" fill="url(#${id}b)"/>
    <rect width="${size}" height="${size}" rx="${r}" fill="url(#${id}h)"/>
    <g transform="translate(${size * .14} ${size * .14}) scale(${size * .72 / 64})" filter="url(#${id}s)"><circle cx="14" cy="32" r="11" fill="url(#${id}g)"/><rect x="22" y="28.5" width="20" height="7" rx="3.5" fill="url(#${id}g)"/><circle cx="50" cy="32" r="11" fill="url(#${id}g)"/></g>
    <rect x=".5" y=".5" width="${size - 1}" height="${size - 1}" rx="${r}" fill="none" stroke="#fff" stroke-opacity=".14"/></svg>`;
}
function wordmark(size = 48, color = 'currentColor') {
  return `<span style="font-family:'Instrument Sans',system-ui,sans-serif;font-weight:600;font-size:${size}px;letter-spacing:-0.035em;color:${color};line-height:1">telun</span>`;
}
function lockup(size = 40, color = 'currentColor') {
  return `<span style="display:inline-flex;align-items:center;gap:${size * .28}px">${pair({ size: size * 1.15 })}${wordmark(size, color)}</span>`;
}
const iconURL = (size = 256, opts) => 'data:image/svg+xml;utf8,' + encodeURIComponent(appIcon(size, opts));

// ---------- rename layer over the earlier components ----------
function telunize(html) {
  return html.replace(/Bridgey/g, 'Telun').replace(/BRIDGEY_ICON/g, (typeof S2 !== 'undefined' ? S2.iconURL(128) : iconURL(128)));
}
['macPanel', 'macMoreMenu', 'macMenubar', 'macNotification', 'macSettings', 'phone', 'currentMacPanel'].forEach(k => {
  const f = B[k]; B[k] = (...a) => telunize(f(...a));
});
// The menu bar now draws the Telun Pair glyph (same state language as before).
function mbGlyph(mode = 'wifi', color = '#111') {
  const m = { wifi: 'wifi', transfer: 'wifi', pairing: 'ble', ble: 'ble', off: 'off' }[mode] || 'wifi';
  return pair({ size: 18, mode: m, color });
}

// ---------- MacBook screen with notch ----------
const NOTCH_W = 190, NOTCH_H = 32;
function notchPath(w = NOTCH_W, h = NOTCH_H, r = 10) {
  // hardware-like notch: concave top shoulders, rounded bottom corners
  const s = 6;
  return `M0 0 Q${s} 0 ${s} ${s} L${s} ${h - r} Q${s} ${h} ${s + r} ${h} L${w - s - r} ${h} Q${w - s} ${h} ${w - s} ${h - r} L${w - s} ${s} Q${w - s} 0 ${w} 0 Z`;
}
function menuBarRow({ dark = true, active = false, mode = 'wifi', hideAppMenus = false } = {}) {
  const c = dark ? '#fff' : '#111';
  return `<div class="tl-menubar ${dark ? 'dark' : ''}">
    <div class="left"><span style="font-size:15px"></span><b>Finder</b>${hideAppMenus ? '' : '<span>File</span><span>Edit</span><span>View</span><span>Go</span>'}</div>
    <div class="right"><span class="tl-extra ${active ? 'on' : ''}" title="Telun">${mbGlyph(mode, c)}</span>
      <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="${c}" stroke-width="2" stroke-linecap="round">${B.P.wifi}</svg>
      <span style="font-variant-numeric:tabular-nums">10:26</span></div>
  </div>`;
}

// Notch "Presence" states. Everything is drawn in true black so it reads as the hardware growing.
function island(state = 'idle', { dark = true, progress = .36 } = {}) {
  const ear = (side, html, w = 54) => `<div class="tl-ear ${side}" style="width:${w}px">${html}</div>`;
  const art = (bg, s = 20) => `<span style="width:${s}px;height:${s}px;border-radius:5px;background:${bg};display:inline-block"></span>`;
  const bars = `<span class="tl-wave"><i></i><i></i><i></i><i></i></span>`;
  const ring = (f, col = '#19D3FF') => { const r = 8, C = 2 * Math.PI * r; return `<svg width="20" height="20" viewBox="0 0 20 20" style="transform:rotate(-90deg)"><circle cx="10" cy="10" r="${r}" fill="none" stroke="rgba(255,255,255,.18)" stroke-width="2.6"/><circle cx="10" cy="10" r="${r}" fill="none" stroke="${col}" stroke-width="2.6" stroke-linecap="round" stroke-dasharray="${(C * f).toFixed(1)} ${C.toFixed(1)}"/></svg>`; };
  let inner = '', w = NOTCH_W, h = NOTCH_H, extra = '';
  switch (state) {
    case 'hover': w = NOTCH_W + 12; h = NOTCH_H + 4; break;
    case 'media': w = NOTCH_W + 108; inner = ear('l', art('linear-gradient(135deg,#FF7A59,#C2187A 55%,#3B1C7A)')) + ear('r', bars); break;
    case 'transfer': w = NOTCH_W + 108; inner = ear('l', `<span style="color:#fff">${I('arrowUpDown', 's14')}</span>`) + ear('r', ring(progress)); break;
    case 'call': w = NOTCH_W + 150; inner = ear('l', `<span class="tl-avatar">JN</span>`, 74) + ear('r', `<span class="tl-callbtn">${I('callFill', 's12')}</span>`, 74); break;
    case 'pairing': w = NOTCH_W + 108; inner = ear('l', pair({ size: 20, mode: 'ble', color: '#19D3FF' })) + ear('r', `<span style="font:600 11px var(--tl-mono);color:#19D3FF">1:38</span>`); break;
    case 'away': w = NOTCH_W + 64; inner = ear('l', '', 32) + ear('r', `<span class="tl-dot amber"></span>`, 32); break;
    case 'notify': w = NOTCH_W + 108; h = NOTCH_H + 44;
      extra = `<div class="tl-island-body"><span style="width:22px;height:22px;border-radius:6px;background:linear-gradient(135deg,#5BE37D,#1DAA48);flex:none"></span><div style="min-width:0"><div style="font-weight:600;font-size:12px">Pavel · WhatsApp</div><div style="font-size:11.5px;opacity:.75;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">Are we still on for 7?</div></div></div>`; break;
    case 'callx': w = 380; h = 118;
      extra = `<div class="tl-island-body" style="flex-direction:column;align-items:stretch;gap:10px;padding:10px 16px 14px"><div style="display:flex;align-items:center;gap:10px"><span class="tl-avatar" style="width:34px;height:34px;font-size:13px">JN</span><div style="flex:1"><div style="font-size:11px;opacity:.6">Galaxy S23 · mobile</div><div style="font-weight:600;font-size:14px">Jana Nováková</div></div><span class="tl-pill red">${I('xmark', 's12')}</span><span class="tl-pill green">${I('callFill', 's12')}</span></div></div>`; break;
  }
  return `<div class="tl-island" style="width:${w}px;height:${h}px">${inner}${extra}</div>`;
}

// Expanded surface that grows out of the notch on hover/click.
function presence({ state = 'connected' } = {}) {
  const row = (ic, t, s, right = '') => `<div class="tl-row"><span class="tl-ic">${ic}</span><div style="flex:1;min-width:0"><div class="t">${t}</div><div class="s">${s}</div></div>${right}</div>`;
  const devices = `<div class="tl-devices">
    <div class="tl-dev on">${pair({ size: 16, mode: state === 'away' ? 'off' : 'wifi', color: state === 'away' ? '#FFB547' : '#19D3FF' })}<span>Galaxy S23</span></div>
    <div class="tl-dev">${pair({ size: 16, mode: 'wifi', color: '#8C99AE' })}<span>Pixel 8</span></div>
    <div class="tl-dev dim">${pair({ size: 16, mode: 'off', color: '#5A6478' })}<span>Mac mini</span></div></div>`;
  let body = '';
  if (state === 'away') {
    body = row(`<span class="tl-dot amber"></span>`, 'Galaxy S23 is away', 'Last seen 12 min ago · trying again in 0:24', `<span class="tl-btn">Try now</span>`);
  } else {
    body = `<div class="tl-media"><span style="width:44px;height:44px;border-radius:9px;background:linear-gradient(135deg,#FF7A59,#C2187A 55%,#3B1C7A);flex:none"></span><div style="flex:1;min-width:0"><div class="t">Midnight City</div><div class="s">M83 · Spotify on Galaxy S23</div><div class="tl-prog"><i style="width:38%"></i></div></div><span class="tl-mbtn">${I('prev', 's14')}</span><span class="tl-mbtn big">${I('pause', 's14')}</span><span class="tl-mbtn">${I('next', 's14')}</span></div>`
      + `<div class="tl-actions">${[['send', 'Send'], ['clipboard', 'Clipboard'], ['bell', 'Ring'], ['link', 'Link']].map(([i, t]) => `<span class="tl-act">${I(i, 's14')}<span>${t}</span></span>`).join('')}</div>`
      + `<div class="tl-drop">${I('download', 's14')} Drop files here to send to Galaxy S23</div>`;
  }
  return `<div class="tl-presence">${devices}${body}<div class="tl-foot"><span>${I('lock', 's12')} Local network only · 82 % ${I('battery', 's12')}</span><span>Settings…</span></div></div>`;
}

function macbook(inner = '', { dark = true, w = 760, h = 420, notch = 'idle', mbActive = false, mbMode = 'wifi', hideAppMenus = false, wall = '', progress } = {}) {
  return `<div class="tl-laptop" style="width:${w}px">
    <div class="tl-screen ${dark ? 'dark' : ''}" style="height:${h}px;${wall ? 'background:' + wall : ''}">
      ${menuBarRow({ dark, active: mbActive, mode: mbMode, hideAppMenus })}
      <div class="tl-notchwrap">${island(notch, { progress })}</div>
      <div class="tl-content">${inner}</div>
    </div>
    <div class="tl-base"></div></div>`;
}

// ---------- native macOS surface mock-ups ----------
function controlCenterNowPlaying() {
  return `<div class="tl-cc mac dark">
    <div class="tl-cc-tile wide"><span style="width:46px;height:46px;border-radius:9px;background:linear-gradient(135deg,#FF7A59,#C2187A 55%,#3B1C7A);flex:none"></span><div style="flex:1;min-width:0"><div style="font-weight:600;font-size:13px">Midnight City</div><div style="font-size:11.5px;opacity:.65">M83 — Galaxy S23</div></div><span style="opacity:.85">${I('prev', 's14')}</span><span>${I('pause', 's20')}</span><span style="opacity:.85">${I('next', 's14')}</span></div>
    <div style="display:flex;gap:10px"><div class="tl-cc-tile sq">${I('wifi', 's20')}<span>Wi‑Fi</span></div><div class="tl-cc-tile sq on">${pair({ size: 22, mode: 'wifi', color: '#fff' })}<span>Send Clipboard</span></div></div>
  </div>`;
}
function notifGroup() {
  return `<div style="display:flex;flex-direction:column;gap:8px;width:344px">
    <div class="mac-notif mac dark" style="position:relative"><div style="width:34px;height:34px;border-radius:8px;flex:none;overflow:hidden">${appIcon(34)}</div><div style="flex:1;min-width:0"><div class="mac-row"><span class="t-headline" style="flex:1">Galaxy S23</span><span class="t-caption">now</span></div><div style="font-size:12.5px;line-height:1.35"><b style="font-weight:600">Pavel</b> · WhatsApp — Are we still on for 7?</div><div class="t-caption" style="margin-top:3px">3 more from Galaxy S23</div></div></div>
    <div style="height:8px;margin:-14px 14px 0;border-radius:0 0 12px 12px;background:rgba(60,60,66,.6)"></div>
  </div>`;
}
function finderProgress() {
  return `<div class="tl-finder mac">
    <div class="tl-finder-bar"><div class="traffic"><i></i><i></i><i></i></div><span style="flex:1;text-align:center;font-weight:600;font-size:13px">Telun</span></div>
    <div style="display:flex;gap:26px;padding:22px 26px">
      ${[['IMG_2041.HEIC', 1, '#C9B7A6'], ['IMG_2042.HEIC', .62, '#9FB6C9'], ['Invoice-Oct.pdf', 0, '#E9E9EC']].map(([n, p, c]) => `<div style="width:92px;text-align:center"><div style="width:64px;height:64px;margin:0 auto;border-radius:6px;background:${c};position:relative;box-shadow:0 1px 3px rgba(0,0,0,.2)">${p > 0 && p < 1 ? `<div style="position:absolute;left:6px;right:6px;bottom:6px;height:6px;border-radius:3px;background:rgba(0,0,0,.25)"><i style="display:block;height:100%;width:${p * 100}%;border-radius:3px;background:#0A84FF"></i></div>` : ''}${p === 0 ? `<div style="position:absolute;inset:0;display:flex;align-items:center;justify-content:center;opacity:.45">${I('doc', 's20')}</div>` : ''}</div><div style="font-size:11px;margin-top:6px">${n}</div></div>`).join('')}
    </div></div>`;
}
function pairWindow({ step = 'qr' } = {}) {
  const qrView = `<div style="background:#fff;padding:14px;border-radius:14px;box-shadow:0 0 0 .5px rgba(0,0,0,.12);width:fit-content;margin:0 auto">${qr(176)}</div>
    <div style="text-align:center;margin-top:14px" class="t-title3">Scan with Telun on your phone</div>
    <div class="t-caption" style="text-align:center;margin-top:4px;line-height:1.45">Open Telun on Android and tap <b>Pair with Mac</b>.<br>This code works once and expires in 1:38.</div>`;
  const approve = `<div style="display:flex;justify-content:center;margin:6px 0 14px">${linkGlyph({ mode: 'pairing', w: 300, h: 48 })}</div>
    <div class="t-title3" style="text-align:center">Allow “Galaxy S23 Ultra” to pair?</div>
    <div class="t-caption" style="text-align:center;margin-top:4px">It will be able to send notifications, calls and media here.<br>You can change this later in Settings.</div>`;
  return `<div class="mac-window mac" style="width:420px">
    <div class="mac-titlebar" style="height:40px"><div class="traffic"><i></i><i></i><i></i></div><div style="flex:1;text-align:center;font-weight:600;font-size:13px;margin-right:52px">Pair a Phone</div></div>
    <div style="padding:24px 26px 18px">${step === 'qr' ? qrView : approve}
      <div class="mac-row" style="justify-content:flex-end;gap:8px;margin-top:20px">${step === 'qr' ? '<span class="mac-btn">Cancel</span>' : '<span class="mac-btn lg">Don’t Allow</span><span class="mac-btn lg primary">Allow</span>'}</div></div></div>`;
}
function kvmIndicator() {
  return `<div class="tl-kvm mac dark">${I('keyboard', 's14')}<span>Controlling Galaxy S23</span><span class="kbd">⌃⌥ Esc to stop</span></div>`;
}

// ---------- new Android screens ----------
function andCdm() {
  return `${B.phone('home').replace(/^<div class="phone and[^>]*>/, '').replace(/<\/div>$/, '')}`;
}
function cdmSheet() {
  return `<div class="and-scrim"></div><div class="and-sheet" style="padding-bottom:28px">
    <div class="handle"></div>
    <div style="padding:8px 24px 0;text-align:center">
      <div style="width:56px;height:56px;margin:0 auto 14px;border-radius:16px;overflow:hidden">${appIcon(56, { shape: 'android' })}</div>
      <div class="headline-s" style="font-size:22px">Allow Telun to manage MacBook Air?</div>
      <div class="body-m var" style="margin-top:10px">Telun will stay connected to this computer in the background and can show its notifications, calls and media.</div>
      <div style="display:flex;justify-content:center;gap:8px;margin-top:22px"><span class="and-btn text">Don’t allow</span><span class="and-btn filled">Allow</span></div>
      <div class="body-s var" style="margin-top:14px">Android system dialog (Companion Device Manager) · wording approximate</div>
    </div></div>`;
}
function liveUpdate() {
  return `<div style="position:absolute;inset:0;background:radial-gradient(120% 80% at 50% 0%,#2B3140,#0E1016)"></div>
  <div style="position:relative;z-index:1;display:flex;flex-direction:column;height:100%" class="dark">
    <div class="statusbar" style="color:#fff"><span>10:27</span><span style="display:flex;align-items:center;gap:6px"><span style="display:inline-flex;align-items:center;gap:5px;background:#1E6BFF;color:#fff;border-radius:12px;padding:2px 9px 2px 7px;font-size:12px">${M('upload', 's18')}36 %</span>${M('wifi', 'f')}${M('battery_5_bar', 'f')}</span></div>
    <div style="text-align:center;color:#fff;margin-top:70px"><div style="font-size:84px;font-weight:300;line-height:1">10:27</div><div style="font-size:16px;opacity:.8;margin-top:6px">Friday, 6 November</div></div>
    <div style="margin:36px 14px 0;background:rgba(40,44,56,.92);border-radius:26px;padding:16px 18px;color:#fff">
      <div style="display:flex;align-items:center;gap:10px"><span style="width:28px;height:28px;border-radius:50%;overflow:hidden">${appIcon(28, { shape: 'android' })}</span><div style="flex:1"><div class="title-s">Sending 3 photos to MacBook Air</div><div class="body-s" style="opacity:.7">42 of 118 MB · about 20 s</div></div></div>
      <div style="display:flex;gap:4px;margin-top:14px">${[1, 1, .3].map(f => `<div style="flex:1;height:8px;border-radius:4px;background:rgba(255,255,255,.18);overflow:hidden"><i style="display:block;height:100%;width:${f * 100}%;background:#19D3FF"></i></div>`).join('')}</div>
      <div style="display:flex;justify-content:space-between;margin-top:8px" class="body-s"><span style="opacity:.7">Photo 3 of 3</span><span style="color:#8FD8FF">Cancel</span></div>
    </div>
    <div style="margin:10px 14px 0;background:rgba(40,44,56,.92);border-radius:26px;padding:14px 18px;color:#fff;display:flex;align-items:center;gap:12px">
      <span style="width:44px;height:44px;border-radius:10px;background:linear-gradient(135deg,#21D4A8,#1979D8 60%,#20224F)"></span><div style="flex:1"><div class="title-s">Let It Happen</div><div class="body-s" style="opacity:.7">Music on MacBook Air</div></div>${M('skip_previous', 'f')}${M('pause', 'f s32')}${M('skip_next', 'f')}
    </div>
    <div style="flex:1"></div><div class="gesturebar"></div></div>`;
}

return { pair, orbitMark, signalT, appIcon, iconURL, wordmark, lockup, mbGlyph, island, presence, macbook, menuBarRow, controlCenterNowPlaying, notifGroup, finderProgress, pairWindow, kvmIndicator, cdmSheet, liveUpdate, telunize };
})();

// Older components draw the menu bar with the Bridgey glyph; route them to the Telun menu bar.
B.macMenubar = (o = {}) => T.menuBarRow({ dark: !!o.dark, active: !!o.active, mode: o.mode || 'wifi' });

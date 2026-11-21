/* Telun v2 — "The Seam". Drawing primitives for the selected direction and the explored concepts.
   The Seam is the outline of the notch (or a virtual one on displays without a notch):
   the boundary where things cross between the Mac and the phone. Design artefact only. */

const S2 = (() => {
const I = B.I;
const INK = '#07080B', FIL = '#F1ECE2', AMB = '#F2B544';

// ---------- notch geometry ----------
// w: notch width, h: depth, r: bottom corner radius, s: shoulder radius.
function notchShape({ w = 200, h = 32, r = 9, s = 7 } = {}) {
  const fill = `M0 0 Q${s} 0 ${s} ${s} L${s} ${h - r} Q${s} ${h} ${s + r} ${h} L${w - s - r} ${h} Q${w - s} ${h} ${w - s} ${h - r} L${w - s} ${s} Q${w - s} 0 ${w} 0 Z`;
  const contour = `M0 0.75 Q${s} 0.75 ${s} ${s} L${s} ${h - r} Q${s} ${h} ${s + r} ${h} L${w - s - r} ${h} Q${w - s} ${h} ${w - s} ${h - r} L${w - s} ${s} Q${w - s} 0.75 ${w} 0.75`;
  const len = 2 * (h - 0.75) + (w - 2 * s) + 2 * s; // close enough for dash maths
  return { fill, contour, len, w, h };
}

/* The seam itself.
   state: rest | arrive | away | hover | crossing | incoming | pairing | call | beads
   progress: 0..1 for crossing; beads: [{on:true, sel:true}] devices on the seam */
function seam({ state = 'rest', progress = 0, beads = [], w = 200, h = 32, notch = true, color = FIL, lip = '', anim = false } = {}) {
  const h0 = h; if (lip) h = h + 24;
  const g = notchShape({ w, h });
  const L = g.len;
  let stroke = '';
  const sw = 1.5;
  const base = (dash, op = 1, col = color, cls = '') => `<path class="${cls}" d="${g.contour}" fill="none" stroke="${col}" stroke-opacity="${op}" stroke-width="${sw}" stroke-linecap="round" ${dash ? `stroke-dasharray="${dash}"` : ''} style="--L:${L.toFixed(1)}"/>`;
  switch (state) {
    case 'arrive': stroke = base('', 1, color, anim ? 'draw' : ''); break;
    case 'hover': stroke = base('', .55); break;
    case 'away': stroke = base(`${(L * .42).toFixed(1)} ${(L * .16).toFixed(1)} ${(L * .42).toFixed(1)}`, .5, AMB); break;
    case 'crossing': stroke = base('', .16) + base(`${(L * progress).toFixed(1)} ${L.toFixed(1)}`, 1); break;
    case 'incoming': stroke = base('', .16) + `<path d="${g.contour}" fill="none" stroke="${color}" stroke-width="${sw}" stroke-linecap="round" stroke-dasharray="${(L * .18).toFixed(1)} ${L.toFixed(1)}" stroke-dashoffset="${(-L * (1 - progress)).toFixed(1)}"/>`; break;
    case 'pairing': stroke = base('2 6', .9, color, anim ? 'march' : ''); break;
    case 'call': stroke = base('', 1, '#30D158', anim ? 'breathe' : ''); break;
    case 'beads': stroke = base('', .22); break;
  }
  // beads sit on the bottom edge, evenly spaced from the centre
  const n = beads.length;
  const by = h, bx0 = w / 2 - (n - 1) * 9;
  const beadEls = beads.map((b, i) => {
    const x = bx0 + i * 18;
    if (b.sel) return `<rect x="${x - 6}" y="${by - 1.6}" width="12" height="3.2" rx="1.6" fill="${color}"/>`;
    return b.on ? `<circle cx="${x}" cy="${by}" r="2.4" fill="${color}"/>` : `<circle cx="${x}" cy="${by}" r="2.1" fill="${INK}" stroke="${color}" stroke-opacity=".55" stroke-width="1.2"/>`;
  }).join('');
  const body = notch ? `<path d="${g.fill}" fill="#000"/>` : '';
  const lipEl = lip ? `<div class="sx-lipt" style="top:${h0}px;width:${w}px">${lip}</div>` : '';
  return `<div class="sx-seam" style="width:${w}px;height:${h + 6}px"><svg width="${w}" height="${h + 6}" viewBox="0 -1 ${w} ${h + 6}" overflow="visible">${body}${stroke}${beadEls}</svg>${lipEl}</div>`;
}

// Virtual seam for displays without a notch: a short hairline hanging below the menu bar centre.
function virtualSeam({ state = 'rest', progress = 0, color = FIL, w = 120 } = {}) {
  if (state === 'rest') return '';
  const p = state === 'crossing' ? progress : 1;
  const col = state === 'away' ? AMB : state === 'call' ? '#30D158' : color;
  return `<div class="sx-vseam"><svg width="${w}" height="6" viewBox="0 0 ${w} 6"><line x1="3" y1="3" x2="${w - 3}" y2="3" stroke="${col}" stroke-opacity=".18" stroke-width="1.5" stroke-linecap="round"/><line x1="3" y1="3" x2="${3 + (w - 6) * p}" y2="3" stroke="${col}" stroke-width="1.5" stroke-linecap="round" ${state === 'away' ? 'stroke-dasharray="40 14"' : state === 'pairing' ? 'stroke-dasharray="2 6"' : ''}/></svg></div>`;
}

// ---------- Threshold: the surface that opens downward from the seam ----------
function threshold({ mode = 'device', w = 380, material = 'ink' } = {}) {
  const row = (l, r = '') => `<div class="sx-row">${l}${r}</div>`;
  const thread = `<div class="sx-thread"><span class="n on"></span><span class="ln"></span><span class="n on"></span></div>`;
  let body = '';
  if (mode === 'device') {
    body = `<div class="sx-head"><div><div class="sx-t">Galaxy S23</div><div class="sx-s">here · 82 % · charging</div></div>${thread}</div>
      <div class="sx-media"><span class="art"></span><div style="flex:1;min-width:0"><div class="sx-t2">Midnight City</div><div class="sx-s">M83 · playing on Galaxy S23</div></div><span class="sx-ctl">${I('prev', 's12')}</span><span class="sx-ctl">${I('pause', 's14')}</span><span class="sx-ctl">${I('next', 's12')}</span></div>
      <div class="sx-verbs"><span>Send file</span><span>Send clipboard</span><span>Ring</span></div>`;
  } else if (mode === 'devices') {
    body = `<div class="sx-list">${[['Galaxy S23', 'here · 82 %', 'sel'], ['Pixel 8', 'here · 47 %', 'on'], ['Mac mini', 'away since 09:12', 'off']].map(([n, s, k]) => `<div class="sx-dev ${k}"><span class="dot"></span><span class="sx-t2" style="flex:1">${n}</span><span class="sx-s">${s}</span></div>`).join('')}</div>
      <div class="sx-s" style="padding:2px 2px 0">Calls and music follow <b style="color:${FIL}">Galaxy S23</b>. <u>Change</u></div>`;
  } else if (mode === 'call') {
    body = `<div class="sx-head"><div><div class="sx-s">Galaxy S23 · mobile</div><div class="sx-t">Jana Nováková</div></div><div style="display:flex;gap:8px"><span class="sx-pill dec">${I('xmark', 's12')}</span><span class="sx-pill acc">${I('callFill', 's12')}</span></div></div>`;
  } else if (mode === 'drop') {
    body = `<div class="sx-dropzone"><div class="sx-t2">Release to send to Galaxy S23</div><div class="sx-s">IMG_2044.HEIC · 4.2 MB</div></div>`;
  } else if (mode === 'away') {
    body = `<div class="sx-head"><div><div class="sx-t">Galaxy S23</div><div class="sx-s">away · last seen 10:14 · 61 % then</div></div><div class="sx-thread away"><span class="n on"></span><span class="ln"></span><span class="n"></span></div></div>
      <div class="sx-s" style="padding:0 2px">Telun will reconnect on its own when the phone is on this Wi‑Fi again.</div>`;
  } else if (mode === 'pair') {
    body = `<div class="sx-head"><div><div class="sx-t">Pair a phone</div><div class="sx-s">Scan the code in the window that just opened</div></div><div class="sx-thread pairing"><span class="n on"></span><span class="ln"></span><span class="n"></span></div></div>`;
  } else if (mode === 'received') {
    body = `<div class="sx-media"><span class="art" style="background:linear-gradient(160deg,#C9B7A6,#8E7B6C)"></span><div style="flex:1;min-width:0"><div class="sx-t2">IMG_2041.HEIC</div><div class="sx-s">from Galaxy S23 · in Downloads</div></div><span class="sx-verb">Show</span></div>`;
  }
  return `<div class="sx-threshold ${material}" style="width:${w}px">${body}</div>`;
}

// ---------- screen with notch (or without) ----------
function menubar({ dark = true, glyph = true, glyphMode = 'wifi', crowded = false, compact = false } = {}) {
  const c = dark ? '#fff' : '#111';
  const extras = crowded ? ['☁︎', '◐', '⌘', '♫', '◎'].map(x => `<span style="opacity:.85">${x}</span>`).join('') : '';
  return `<div class="sx-menubar ${dark ? 'dark' : ''}"><div class="l"><span style="font-size:14px"></span><b>Finder</b>${compact ? '' : '<span>File</span><span>Edit</span><span>View</span>'}</div>
    <div class="r">${extras}${glyph ? `<span class="sx-glyph">${mark({ size: 18, color: c, mode: glyphMode })}</span>` : ''}<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="${c}" stroke-width="2" stroke-linecap="round">${B.P.wifi}</svg><span>10:26</span></div></div>`;
}
function screen(inner = '', { w = 760, h = 420, dark = true, notch = true, seamOpts = {}, glyph = true, glyphMode = 'wifi', crowded = false, wall = '', frame = true, fullscreen = false, seamHTML = '' } = {}) {
  const sw = notch ? (seamOpts.w || 200) : 0;
  const top = fullscreen ? `<div class="sx-fsbar"></div>` : menubar({ dark, glyph, glyphMode, crowded, compact: w < 640 });
  const seamEl = seamHTML ? `<div class="sx-seamwrap">${seamHTML}</div>` : notch ? `<div class="sx-seamwrap">${seam(seamOpts)}</div>` : `<div class="sx-seamwrap">${virtualSeam(seamOpts)}</div>`;
  return `<div class="sx-laptop ${frame ? '' : 'noframe'}" style="width:${w}px"><div class="sx-screen ${dark ? 'dark' : 'light'}" style="height:${h}px;${wall ? 'background:' + wall : ''}">${top}${fullscreen ? '' : seamEl}${fullscreen && notch ? `<div class="sx-seamwrap">${seam({ ...seamOpts, state: 'rest' })}</div>` : ''}<div class="sx-content">${inner}</div></div>${frame ? '<div class="sx-base"></div>' : ''}</div>`;
}

// ---------- brand ----------
// The Thread: two points joined by a hairline that dips through a seam.
function mark({ size = 64, color = FIL, mode = 'wifi', weight } = {}) {
  const sw = weight || Math.max(1.4, size / 22);
  const r = size / 9;
  const y = size / 2, x1 = r + 1, x2 = size - r - 1;
  const k = size;
  const dip = `M${x1} ${y} L${k * .375} ${y} Q${k * .4} ${y} ${k * .4} ${y + k * .025} L${k * .4} ${y + k * .1} Q${k * .4} ${y + k * .13} ${k * .43} ${y + k * .13} L${k * .57} ${y + k * .13} Q${k * .6} ${y + k * .13} ${k * .6} ${y + k * .1} L${k * .6} ${y + k * .025} Q${k * .6} ${y} ${k * .625} ${y} L${x2} ${y}`;
  const line = mode === 'off' ? `<path d="${dip}" fill="none" stroke="${color}" stroke-width="${sw}" stroke-linecap="round" stroke-dasharray="${size * .16} ${size * .1}" opacity=".7"/>`
    : `<path d="${dip}" fill="none" stroke="${color}" stroke-width="${sw}" stroke-linecap="round"/>`;
  const n2 = mode === 'off' ? `<circle cx="${x2}" cy="${y}" r="${r * .85}" fill="none" stroke="${color}" stroke-width="${sw}"/>` : `<circle cx="${x2}" cy="${y}" r="${r}" fill="${color}"/>`;
  return `<svg width="${size}" height="${size}" viewBox="0 0 ${size} ${size}" aria-hidden="true">${line}<circle cx="${x1}" cy="${y}" r="${r}" fill="${color}"/>${n2}</svg>`;
}
function icon(size = 128, { variant = 'ink', shape = 'mac' } = {}) {
  const rr = shape === 'android' ? size / 2 : size * .2237;
  const bg = variant === 'paper' ? ['#F6F4EF', '#E9E5DC'] : ['#16181E', '#07080B'];
  const fg = variant === 'paper' ? '#111216' : FIL;
  const id = 'si' + Math.random().toString(36).slice(2, 7);
  return `<svg width="${size}" height="${size}" viewBox="0 0 ${size} ${size}" aria-label="Telun icon"><defs><linearGradient id="${id}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${bg[0]}"/><stop offset="1" stop-color="${bg[1]}"/></linearGradient></defs>
    <rect width="${size}" height="${size}" rx="${rr}" fill="url(#${id})"/>
    <rect x=".5" y=".5" width="${size - 1}" height="${size - 1}" rx="${rr}" fill="none" stroke="#fff" stroke-opacity="${variant === 'paper' ? 0 : .1}"/>
    <g transform="translate(${size * .12} ${size * .1})">${mark({ size: size * .76, color: fg, weight: size / 34 })}</g></svg>`;
}
const iconURL = (s = 128, o) => 'data:image/svg+xml;utf8,' + encodeURIComponent(icon(s, o));
function wordmark(size = 48, color = FIL) {
  return `<span style="font-family:'Instrument Sans',system-ui,sans-serif;font-weight:500;font-size:${size}px;letter-spacing:-0.02em;color:${color};line-height:1">telun</span>`;
}
function lockup(size = 32, color = FIL) {
  return `<span style="display:inline-flex;align-items:center;gap:${size * .3}px">${mark({ size: size * 1.4, color })}${wordmark(size, color)}</span>`;
}

// ---------- concept sketches (explored, not chosen) ----------
function satellite() {
  return `<div class="sx-sat"><div class="sx-sat-tab"><span style="color:${FIL}">${I('phone', 's14')}</span><span class="sx-s" style="writing-mode:vertical-rl;transform:rotate(180deg);letter-spacing:.06em">Galaxy S23 · 82 %</span></div></div>`;
}

return { notchShape, seam, virtualSeam, threshold, screen, menubar, mark, icon, iconURL, wordmark, lockup, satellite, INK, FIL, AMB };
})();

// Swap the brand icon used by the earlier components.
if (typeof bridgeyFixIcons === 'function') { const _f = bridgeyFixIcons; bridgeyFixIcons = (root = document) => _f(root, S2.iconURL(128)); }

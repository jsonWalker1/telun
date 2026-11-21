/* Bridgey Design Study 2026 — UI components rendered as HTML strings.
   Shared by the boards (static renders) and the interactive prototype.
   Design artefact only: copy, data and device names are illustrative. */

const B = (() => {

// ---------- macOS icon set (SF Symbols stand-ins, 24-unit grid) ----------
const P = {
  phone: '<rect x="7" y="2.5" width="10" height="19" rx="2.6"/><path d="M11 18.6h2"/>',
  laptop: '<rect x="4" y="5" width="16" height="11" rx="1.6"/><path d="M2 19h20"/>',
  desktop: '<rect x="3" y="4" width="18" height="12.5" rx="1.6"/><path d="M9 20h6M12 16.5V20"/>',
  wifi: '<path d="M2.5 9.2a14 14 0 0 1 19 0M5.6 12.5a9.4 9.4 0 0 1 12.8 0M8.7 15.7a5 5 0 0 1 6.6 0"/><circle cx="12" cy="18.8" r="1" fill="currentColor" stroke="none"/>',
  bt: '<path d="M7 7.2l10 9.6-5 4.2V3l5 4.2L7 16.8"/>',
  battery: '<rect x="2.5" y="8" width="17" height="8" rx="2.2"/><path d="M21.6 11v2"/><rect x="4.5" y="10" width="10" height="4" rx="1" fill="currentColor" stroke="none"/>',
  bolt: '<path d="M13 3L5.5 13.5h6L10.5 21 18 10.5h-6z" fill="currentColor" stroke="none"/>',
  send: '<path d="M21 3L3 10.4l7.2 3.3L13.6 21z"/><path d="M21 3l-10.8 10.7"/>',
  clipboard: '<rect x="5.5" y="4.5" width="13" height="16.5" rx="2.2"/><rect x="9" y="2.8" width="6" height="3.4" rx="1.1"/>',
  bell: '<path d="M6 16.5v-5a6 6 0 0 1 12 0v5l1.6 2H4.4z"/><path d="M10 21a2.1 2.1 0 0 0 4 0"/>',
  link: '<path d="M10.2 13.8a4 4 0 0 0 5.6 0l3-3a4 4 0 0 0-5.6-5.6l-1.1 1.1"/><path d="M13.8 10.2a4 4 0 0 0-5.6 0l-3 3a4 4 0 0 0 5.6 5.6l1.1-1.1"/>',
  play: '<path d="M8 5.2v13.6L19 12z" fill="currentColor" stroke="none"/>',
  pause: '<rect x="6.5" y="5" width="4" height="14" rx="1.1" fill="currentColor" stroke="none"/><rect x="13.5" y="5" width="4" height="14" rx="1.1" fill="currentColor" stroke="none"/>',
  next: '<path d="M4 6.5v11l7.5-5.5zM12.5 6.5v11L20 12z" fill="currentColor" stroke="none"/>',
  prev: '<path d="M20 6.5v11L12.5 12zM11.5 6.5v11L4 12z" fill="currentColor" stroke="none"/>',
  gear: '<circle cx="12" cy="12" r="3"/><path d="M12 2.8v2.6M12 18.6v2.6M21.2 12h-2.6M5.4 12H2.8M18.5 5.5l-1.8 1.8M7.3 16.7l-1.8 1.8M18.5 18.5l-1.8-1.8M7.3 7.3L5.5 5.5"/><circle cx="12" cy="12" r="6.4"/>',
  ellipsis: '<circle cx="6" cy="12" r="1.5" fill="currentColor" stroke="none"/><circle cx="12" cy="12" r="1.5" fill="currentColor" stroke="none"/><circle cx="18" cy="12" r="1.5" fill="currentColor" stroke="none"/>',
  ellipsisCircle: '<circle cx="12" cy="12" r="9"/><circle cx="8" cy="12" r="1.1" fill="currentColor" stroke="none"/><circle cx="12" cy="12" r="1.1" fill="currentColor" stroke="none"/><circle cx="16" cy="12" r="1.1" fill="currentColor" stroke="none"/>',
  check: '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
  checkCircle: '<circle cx="12" cy="12" r="9" fill="currentColor" stroke="none"/><path d="M7.8 12.3l2.9 2.9 5.6-5.8" stroke="#fff" stroke-width="2"/>',
  chevR: '<path d="M9.5 5.5L16 12l-6.5 6.5"/>',
  chevL: '<path d="M14.5 5.5L8 12l6.5 6.5"/>',
  chevDown: '<path d="M6.5 9.5L12 15l5.5-5.5"/>',
  updown: '<path d="M8.5 9.5L12 6l3.5 3.5M8.5 14.5L12 18l3.5-3.5"/>',
  xmark: '<path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/>',
  xCircle: '<circle cx="12" cy="12" r="9" fill="currentColor" stroke="none" opacity=".22"/><path d="M9 9l6 6M15 9l-6 6"/>',
  warn: '<path d="M12 3.6L2.6 20h18.8z"/><path d="M12 10v4.6"/><circle cx="12" cy="17.3" r=".9" fill="currentColor" stroke="none"/>',
  qr: '<rect x="3.5" y="3.5" width="7" height="7" rx="1.2"/><rect x="13.5" y="3.5" width="7" height="7" rx="1.2"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.2"/><path d="M14 14h2.5v2.5H14zM18 18h2.5v2.5H18zM18 14h2.5M14 18v2.5"/>',
  lock: '<rect x="5" y="10.5" width="14" height="10" rx="2.2"/><path d="M8 10.5V8a4 4 0 0 1 8 0v2.5"/>',
  shield: '<path d="M12 3l7.5 3v5.6c0 4.4-3.2 8-7.5 9.4-4.3-1.4-7.5-5-7.5-9.4V6z"/>',
  hand: '<path d="M12 3l7.5 3v5.6c0 4.4-3.2 8-7.5 9.4-4.3-1.4-7.5-5-7.5-9.4V6z"/><path d="M9 12l2.2 2.2L15.5 10"/>',
  call: '<path d="M5.2 3.8h3.4l1.6 4.1-2.1 1.4a11 11 0 0 0 6.6 6.6l1.4-2.1 4.1 1.6v3.4a2 2 0 0 1-2.1 2A16.3 16.3 0 0 1 3.2 5.9a2 2 0 0 1 2-2.1z"/>',
  callFill: '<path d="M5.2 3.8h3.4l1.6 4.1-2.1 1.4a11 11 0 0 0 6.6 6.6l1.4-2.1 4.1 1.6v3.4a2 2 0 0 1-2.1 2A16.3 16.3 0 0 1 3.2 5.9a2 2 0 0 1 2-2.1z" fill="currentColor" stroke="none"/>',
  screen: '<rect x="3" y="4.5" width="18" height="12" rx="1.6"/><path d="M8 20h8M12 16.5V20"/>',
  music: '<path d="M9 18V5.5l11-2.2v12.9"/><circle cx="6.5" cy="18" r="2.5"/><circle cx="17.5" cy="16.2" r="2.5"/>',
  arrowUpDown: '<path d="M8 4v16M4.5 7.5L8 4l3.5 3.5M16 20V4M12.5 16.5L16 20l3.5-3.5"/>',
  download: '<path d="M12 4v11M7.5 10.5L12 15l4.5-4.5M5 19.5h14"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  info: '<circle cx="12" cy="12" r="9"/><path d="M12 11v5.5"/><circle cx="12" cy="7.8" r="1" fill="currentColor" stroke="none"/>',
  appBadge: '<rect x="3.5" y="5.5" width="15" height="15" rx="3.5"/><circle cx="18.5" cy="5.5" r="2.6" fill="currentColor" stroke="none"/>',
  doc: '<path d="M7 3h7l5 5v13H7z"/><path d="M14 3v5h5"/>',
  photo: '<rect x="3" y="5" width="18" height="14" rx="2.2"/><circle cx="8.5" cy="10" r="1.6"/><path d="M21 16l-5-5-8.5 8"/>',
  flask: '<path d="M9 3h6M10 3v6.2L4.6 18.6A1.7 1.7 0 0 0 6.1 21h11.8a1.7 1.7 0 0 0 1.5-2.4L14 9.2V3"/><path d="M7 15h10"/>',
  power: '<path d="M12 3v8"/><path d="M6.3 7a8 8 0 1 0 11.4 0"/>',
  waves: '<path d="M8.5 8.5a5 5 0 0 0 0 7M15.5 8.5a5 5 0 0 1 0 7M5.6 5.6a9 9 0 0 0 0 12.8M18.4 5.6a9 9 0 0 1 0 12.8"/><circle cx="12" cy="12" r="1.3" fill="currentColor" stroke="none"/>',
  refresh: '<path d="M19.5 12a7.5 7.5 0 1 1-2.2-5.3"/><path d="M19.8 4.5v4.6h-4.6"/>',
  book: '<path d="M4 5.2A2.2 2.2 0 0 1 6.2 3H19v15H6.2A2.2 2.2 0 0 0 4 20.2zM4 20.2A1.8 1.8 0 0 0 5.8 22H19"/>',
  stethoscope: '<path d="M6 3v6a5 5 0 0 0 10 0V3"/><path d="M11 14v2a4 4 0 0 0 8 0v-2"/><circle cx="19" cy="12" r="2"/>',
  person: '<circle cx="12" cy="8" r="4"/><path d="M4.5 20.5a7.5 7.5 0 0 1 15 0"/>',
  folder: '<path d="M3 6.5A1.5 1.5 0 0 1 4.5 5h4.6l2 2.2h8.4A1.5 1.5 0 0 1 21 8.7v9.8a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18.5z"/>',
  speakerSlash: '<path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4z"/><path d="M16 9.5l5 5M21 9.5l-5 5"/>',
  sidebar: '<rect x="3" y="4.5" width="18" height="15" rx="2.2"/><path d="M9 4.5v15"/>',
  pip: '<rect x="3" y="4.5" width="18" height="15" rx="2.2"/><rect x="11.5" y="11" width="7" height="6" rx="1" fill="currentColor" stroke="none"/>',
  keyboard: '<rect x="2.5" y="6" width="19" height="12" rx="2"/><path d="M6 10h.01M9 10h.01M12 10h.01M15 10h.01M18 10h.01M7.5 14h9"/>',
};
function I(name, cls = '') { return `<svg class="i ${cls}" viewBox="0 0 24 24" aria-hidden="true">${P[name] || ''}</svg>`; }
function M(name, cls = '') { return `<span class="ms ${cls}" aria-hidden="true">${name}</span>`; }

// ---------- Signature motif: the link line ----------
// Two device outlines joined by a line whose drawing *is* the transport state:
// solid = local network, flowing = transfer, dashed = Bluetooth only, broken = not connected,
// dotted pulse = pairing. Always paired with a text label (never state by drawing alone).
let gid = 0;
function deviceShape(kind, x, cy, color) {
  if (kind === 'phone') return `<g transform="translate(${x - 9} ${cy - 15})" stroke="${color}" fill="none" stroke-width="1.8"><rect x="0" y="0" width="18" height="30" rx="4"/><path d="M7 25.5h4" stroke-linecap="round"/></g>`;
  if (kind === 'desktop') return `<g transform="translate(${x - 16} ${cy - 14})" stroke="${color}" fill="none" stroke-width="1.8" stroke-linecap="round"><rect x="0" y="0" width="32" height="21" rx="3"/><path d="M11 28h10M16 21v7"/></g>`;
  return `<g transform="translate(${x - 18} ${cy - 12})" stroke="${color}" fill="none" stroke-width="1.8" stroke-linecap="round"><rect x="4" y="0" width="28" height="19" rx="2.6"/><path d="M0 24h36"/></g>`;
}
function linkGlyph({ left = 'laptop', right = 'phone', mode = 'wifi', w = 300, h = 56, ink = 'currentColor', muted = 'rgba(127,127,140,.55)', badge = true } = {}) {
  const id = 'lg' + (++gid);
  const cy = h / 2, lx = 30, rx = w - 30, a = lx + 30, b = rx - 26, mid = (a + b) / 2;
  const grad = `<defs><linearGradient id="${id}" gradientUnits="userSpaceOnUse" x1="${a}" x2="${b}" y1="0" y2="0"><stop offset="0" stop-color="#19D3FF"/><stop offset="1" stop-color="#1E6BFF"/></linearGradient></defs>`;
  let line = '', badgeIcon = '', badgeFill = `url(#${id})`;
  if (mode === 'wifi' || mode === 'transfer') {
    line = `<path d="M${a} ${cy}H${b}" stroke="url(#${id})" stroke-width="3" stroke-linecap="round"/>`;
    if (mode === 'transfer') line += `<path class="flow" d="M${a} ${cy}H${b}" stroke="#fff" stroke-opacity=".9" stroke-width="3" stroke-linecap="round" stroke-dasharray="2 10"/>`;
    badgeIcon = mode === 'transfer' ? P.arrowUpDown : P.wifi;
  } else if (mode === 'ble') {
    line = `<path d="M${a} ${cy}H${b}" stroke="#FF9F0A" stroke-width="3" stroke-linecap="round" stroke-dasharray="1 7"/>`;
    badgeFill = '#FF9F0A'; badgeIcon = P.bt;
  } else if (mode === 'off') {
    line = `<path d="M${a} ${cy}H${mid - 16}M${mid + 16} ${cy}H${b}" stroke="${muted}" stroke-width="3" stroke-linecap="round"/>`;
    badgeFill = 'none'; badgeIcon = '';
    line += `<path d="M${mid - 9} ${cy - 7}l5 7-5 7M${mid + 9} ${cy - 7}l-5 7 5 7" stroke="${muted}" stroke-width="1.8" fill="none" stroke-linecap="round" stroke-linejoin="round"/>`;
  } else if (mode === 'pairing') {
    line = `<path class="flow" d="M${a} ${cy}H${b}" stroke="url(#${id})" stroke-width="3" stroke-linecap="round" stroke-dasharray="0.1 9"/>`;
    badgeIcon = P.lock;
  }
  const bdg = (badge && badgeIcon) ? `<circle cx="${mid}" cy="${cy}" r="12" fill="${badgeFill}"/><g transform="translate(${mid - 7} ${cy - 7}) scale(.5833)" stroke="#fff" fill="none" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round">${badgeIcon}</g>` : '';
  const dim = mode === 'off' ? muted : ink;
  return `<svg class="link-glyph" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" aria-hidden="true">${grad}${deviceShape(left, lx, cy, dim)}${line}${bdg}${deviceShape(right, rx, cy, dim)}</svg>`;
}

// Menu bar template glyph: two nodes and the link, drawn like the motif.
function menuGlyph(mode = 'wifi', color = 'currentColor') {
  const line = {
    wifi: `<path d="M6.5 9h5" stroke="${color}" stroke-width="1.8" stroke-linecap="round"/>`,
    transfer: `<path d="M6.5 9h5" stroke="${color}" stroke-width="1.8" stroke-linecap="round"/><path d="M9 3.2v2M7.8 4.4L9 3.2l1.2 1.2M9 14.8v-2M7.8 13.6L9 14.8l1.2-1.2" stroke="${color}" stroke-width="1.1" fill="none" stroke-linecap="round"/>`,
    ble: `<path d="M6.8 9h.6M8.7 9h.6M10.6 9h.6" stroke="${color}" stroke-width="1.8" stroke-linecap="round"/>`,
    off: `<path d="M6.8 9h1.2M10 9h1.2" stroke="${color}" stroke-width="1.6" stroke-linecap="round" opacity=".7"/>`,
    pairing: `<path d="M6.8 9h.6M8.7 9h.6M10.6 9h.6" stroke="${color}" stroke-width="1.8" stroke-linecap="round"/>`,
  }[mode];
  const filled = mode === 'off' ? 'none' : color;
  return `<svg width="18" height="18" viewBox="0 0 18 18" aria-hidden="true"><circle cx="3.6" cy="9" r="2.6" fill="${filled}" stroke="${color}" stroke-width="1.4"/><circle cx="14.4" cy="9" r="2.6" fill="${filled}" stroke="${color}" stroke-width="1.4"/>${line}</svg>`;
}

// Deterministic QR-like pattern (illustration only, not a real QR payload).
function qr(size = 180, fg = '#0B1B4D') {
  const n = 29, c = size / n; let r = 1234567, cells = '';
  const rnd = () => (r = (r * 16807) % 2147483647) / 2147483647;
  const finder = (x, y) => (x < 8 && y < 8) || (x > n - 9 && y < 8) || (x < 8 && y > n - 9);
  for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) {
    if (finder(x, y)) continue;
    if ((x > 10 && x < 18 && y > 10 && y < 18)) continue;
    if (rnd() > .52) cells += `<rect x="${(x * c).toFixed(2)}" y="${(y * c).toFixed(2)}" width="${(c + .2).toFixed(2)}" height="${(c + .2).toFixed(2)}"/>`;
  }
  const fp = (x, y) => `<rect x="${x * c + c * .5}" y="${y * c + c * .5}" width="${c * 6}" height="${c * 6}" rx="${c * 1.6}" fill="none" stroke="${fg}" stroke-width="${c}"/><rect x="${x * c + c * 2}" y="${y * c + c * 2}" width="${c * 3}" height="${c * 3}" rx="${c * .8}"/>`;
  const logo = `<rect x="${11.3 * c}" y="${11.3 * c}" width="${6.4 * c}" height="${6.4 * c}" rx="${1.6 * c}" fill="#06164F"/><circle cx="${12.9 * c}" cy="${14.5 * c}" r="${1.25 * c}" fill="url(#qrg)"/><rect x="${12.9 * c}" y="${14.1 * c}" width="${3.2 * c}" height="${.8 * c}" fill="url(#qrg)"/><circle cx="${16.1 * c}" cy="${14.5 * c}" r="${1.25 * c}" fill="url(#qrg)"/>`;
  return `<svg width="${size}" height="${size}" viewBox="0 0 ${size} ${size}" aria-label="Pairing code"><defs><linearGradient id="qrg" x1="0" x2="1" y1="0" y2="1"><stop offset="0" stop-color="#19D3FF"/><stop offset="1" stop-color="#1E6BFF"/></linearGradient></defs><g fill="${fg}">${cells}${fp(0, 0)}${fp(n - 7, 0)}${fp(0, n - 7)}</g>${logo}</svg>`;
}

// Countdown ring for the 120 s pairing offer.
function ring(frac, size = 16, color = 'var(--mac-accent)') {
  const r = size / 2 - 2, C = 2 * Math.PI * r;
  return `<svg width="${size}" height="${size}" viewBox="0 0 ${size} ${size}" style="transform:rotate(-90deg)"><circle cx="${size / 2}" cy="${size / 2}" r="${r}" fill="none" stroke="var(--mac-fill2)" stroke-width="2.4"/><circle cx="${size / 2}" cy="${size / 2}" r="${r}" fill="none" stroke="${color}" stroke-width="2.4" stroke-dasharray="${(C * frac).toFixed(1)} ${C.toFixed(1)}" stroke-linecap="round"/></svg>`;
}

const ART = {
  a: 'linear-gradient(135deg,#FF7A59,#C2187A 55%,#3B1C7A)',
  b: 'linear-gradient(135deg,#21D4A8,#1979D8 60%,#20224F)',
  c: 'linear-gradient(160deg,#FFD36E,#F46B45 60%,#5B1E3A)',
};

// ======================================================================
// macOS — menu bar panel
// ======================================================================
const DEV = {
  s23: { id: 's23', name: 'Galaxy S23 Ultra', short: 'Galaxy S23', kind: 'phone', os: 'Android 16' },
  pixel: { id: 'pixel', name: 'Pixel 8', short: 'Pixel 8', kind: 'phone', os: 'Android 16' },
  mini: { id: 'mini', name: 'Mac mini', short: 'Mac mini', kind: 'desktop', os: 'macOS' },
};

function macHeader(title = 'Bridgey', { back = false, right = true } = {}) {
  return `<div class="mac-row" style="height:26px;padding:0 2px">
    ${back ? `<span class="mac-iconbtn" style="margin-left:-6px">${I('chevL', 's14')}</span>` : ''}
    <span class="t-title3" style="flex:1">${title}</span>
    ${right ? `<span class="mac-iconbtn" title="Pair a Phone…">${I('plus', 's14')}</span><span class="mac-iconbtn" title="More">${I('ellipsisCircle', 's14')}</span>` : ''}
  </div>`;
}

function statusLine(kind, text) {
  const col = { ok: 'var(--mac-green)', warn: 'var(--mac-orange)', off: 'var(--mac-label3)', pair: 'var(--mac-accent)' }[kind];
  const glyph = kind === 'warn' ? `<span style="color:var(--mac-orange);display:inline-flex">${I('bt', 's12')}</span>`
    : `<span class="status-dot" style="background:${col}${kind === 'off' ? ';background:none;box-shadow:inset 0 0 0 1.5px ' + col : ''}"></span>`;
  return `<div class="mac-row" style="gap:6px;font-size:12px;color:var(--mac-label2)">${glyph}<span>${text}</span></div>`;
}

function deviceHero(dev, { mode = 'wifi', status, meta = '', dark } = {}) {
  const stat = status || statusLine('ok', 'Connected · Wi‑Fi');
  return `<div class="mac-card" style="padding:12px 12px 12px">
    <div style="color:var(--mac-label);margin:-2px -4px 8px">${linkGlyph({ left: 'laptop', right: dev.kind, mode, w: 300, h: 48 })}</div>
    <div class="mac-row" style="align-items:flex-start">
      <div style="flex:1;min-width:0">
        <div class="t-title3" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis">${dev.name}</div>
        <div style="margin-top:3px">${stat}</div>
      </div>
      <span class="mac-iconbtn" title="Device details">${I('info', 's14')}</span>
    </div>
    ${meta ? `<div class="mac-row t-caption" style="gap:12px;margin-top:9px;padding-top:9px;border-top:.5px solid var(--mac-sep)">${meta}</div>` : ''}
  </div>`;
}

function telemetryMeta({ battery = 82, charging = true, storage = '118 GB free', temp = '31 °C', ago } = {}) {
  return `<span class="mac-row" style="gap:4px">${I('battery', 's14')}${battery} %${charging ? `<span style="color:var(--mac-green);display:inline-flex">${I('bolt', 's12 fill')}</span>` : ''}</span>
    <span class="mac-row" style="gap:4px">${I('folder', 's14')}${storage}</span>
    <span class="mac-row" style="gap:4px">${temp}</span>
    ${ago ? `<span style="margin-left:auto">${ago}</span>` : ''}`;
}

function nowPlaying({ title = 'Midnight City', artist = 'M83', app = 'Spotify', on = 'Galaxy S23', art = ART.a, pos = .38, playing = true, note = '' } = {}) {
  return `<div class="mac-card" style="padding:10px 12px 10px">
    <div class="mac-row" style="gap:10px">
      <div style="width:44px;height:44px;border-radius:7px;background:${art};flex:none;box-shadow:0 1px 3px rgba(0,0,0,.2)"></div>
      <div style="flex:1;min-width:0">
        <div class="t-headline" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis">${title}</div>
        <div class="t-caption" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis">${artist} · ${app} on ${on}</div>
      </div>
      <div class="mac-row" style="gap:2px;color:var(--mac-label)">
        <span class="mac-iconbtn" title="Previous" style="color:var(--mac-label)">${I('prev', 's14')}</span>
        <span class="mac-iconbtn" title="${playing ? 'Pause' : 'Play'}" style="color:var(--mac-label)">${I(playing ? 'pause' : 'play', 's20')}</span>
        <span class="mac-iconbtn" title="Next" style="color:var(--mac-label)">${I('next', 's14')}</span>
      </div>
    </div>
    <div class="mac-row" style="gap:8px;margin-top:9px">
      <span class="t-caption2" style="font-variant-numeric:tabular-nums">1:31</span>
      <div class="mac-progress" style="flex:1;height:3px"><i style="width:${pos * 100}%;background:var(--mac-label2)"></i></div>
      <span class="t-caption2" style="font-variant-numeric:tabular-nums">−2:32</span>
    </div>
    ${note ? `<div class="t-caption" style="margin-top:7px">${note}</div>` : ''}
  </div>`;
}

function actionsRow(disabled = []) {
  const items = [['send', 'Send Files'], ['clipboard', 'Clipboard'], ['bell', 'Ring'], ['link', 'Send Link']];
  return `<div class="mac-row" style="gap:6px">${items.map(([ic, t]) =>
    `<div class="mac-action ${disabled.includes(ic) ? 'disabled' : ''}" title="${t}"><span class="glyph">${I(ic, 's14')}</span>${t}</div>`).join('')}
    <div class="mac-action" style="flex:0 0 40px" title="More actions"><span class="glyph">${I('ellipsis', 's14')}</span>More</div>
  </div>`;
}

function recentList(items) {
  return `<div>
    <div class="mac-row" style="padding:0 2px 4px"><span class="t-section" style="flex:1">Recent</span><span class="t-caption" style="color:var(--mac-accent)">Show All</span></div>
    ${items.map(it => `<div class="mac-row" style="gap:9px;padding:5px 2px">
      <span style="width:26px;height:26px;border-radius:6px;background:var(--mac-fill2);display:flex;align-items:center;justify-content:center;color:var(--mac-label2);flex:none">${I(it.icon, 's14')}</span>
      <div style="flex:1;min-width:0">
        <div style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-size:12.5px">${it.title}</div>
        ${it.progress != null ? `<div class="mac-progress" style="margin:4px 0 3px"><i style="width:${it.progress * 100}%"></i></div>` : ''}
        <div class="t-caption">${it.detail}</div>
      </div>
      ${it.action ? `<span class="mac-btn" style="height:20px;font-size:11.5px;padding:0 8px">${it.action}</span>` : ''}
      ${it.cancel ? `<span class="mac-iconbtn" title="Cancel" style="width:20px;height:20px">${I('xCircle', 's14')}</span>` : ''}
    </div>`).join('')}
  </div>`;
}

function panelFooter(note = 'Local network only') {
  return `<div class="mac-sep"></div>
  <div class="mac-row" style="padding:0 2px;height:20px">
    <span class="t-caption mac-row" style="gap:5px;flex:1">${I('lock', 's12')}${note}</span>
    <span class="t-caption" style="color:var(--mac-label)">Settings…</span>
  </div>`;
}

function peerSwitcher(peers, selected) {
  return `<div class="mac-row" style="gap:6px;padding:0 0 2px">${peers.map(p => {
    const sel = p.dev.id === selected;
    const dot = p.state === 'ok' ? 'var(--mac-green)' : p.state === 'warn' ? 'var(--mac-orange)' : 'transparent';
    return `<div style="flex:1;min-width:0;display:flex;flex-direction:column;align-items:center;gap:5px;padding:8px 4px 7px;border-radius:9px;${sel ? 'background:var(--mac-card);box-shadow:0 0 0 .5px var(--mac-sep),0 0 0 2px var(--mac-accent)' : ''}">
      <span style="position:relative;width:34px;height:34px;border-radius:50%;background:var(--mac-fill2);display:flex;align-items:center;justify-content:center;color:${p.state === 'off' ? 'var(--mac-label3)' : 'var(--mac-label)'}">${I(p.dev.kind === 'phone' ? 'phone' : 'desktop', 's20')}
        <span style="position:absolute;right:-1px;bottom:-1px;width:11px;height:11px;border-radius:50%;background:${dot};box-shadow:0 0 0 2px var(--mac-material)${p.state === 'off' ? ',inset 0 0 0 1.5px var(--mac-label3)' : ''}"></span></span>
      <span style="font-size:11px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;max-width:100%;${p.state === 'off' ? 'color:var(--mac-label2)' : ''}">${p.dev.short}</span>
    </div>`;
  }).join('')}</div>`;
}

function macPanel(state = 'connected') {
  let body = '';
  switch (state) {
    case 'connected':
    case 'transfer':
      body = macHeader() +
        deviceHero(DEV.s23, { mode: state === 'transfer' ? 'transfer' : 'wifi', meta: telemetryMeta() }) +
        nowPlaying() + actionsRow() +
        recentList(state === 'transfer' ? [
          { icon: 'send', title: '3 photos to Galaxy S23', detail: '42 of 118 MB · about 20 s left', progress: .36, cancel: true },
          { icon: 'link', title: 'theverge.com/2026/10/31/bridge…', detail: 'Link from Galaxy S23 · 10:24', action: 'Open' },
        ] : [
          { icon: 'photo', title: 'IMG_2041.HEIC', detail: 'Received from Galaxy S23 · 2 min ago', action: 'Show' },
          { icon: 'link', title: 'theverge.com/2026/10/31/bridge…', detail: 'Link from Galaxy S23 · 10:24', action: 'Open' },
        ]) + panelFooter();
      break;
    case 'multi':
      body = macHeader() +
        peerSwitcher([{ dev: DEV.s23, state: 'ok' }, { dev: DEV.pixel, state: 'ok' }, { dev: DEV.mini, state: 'off' }], 'pixel') +
        deviceHero(DEV.pixel, { meta: telemetryMeta({ battery: 47, charging: false, storage: '64 GB free', temp: '29 °C' }) }) +
        actionsRow() +
        `<div class="mac-card" style="padding:9px 12px">
          <div class="mac-row" style="gap:8px">${I('callFill', 's14')}<div style="flex:1"><div style="font-size:12.5px">Calls and media use <b style="font-weight:600">Galaxy S23</b></div><div class="t-caption">Pixel 8 can't take calls here until you switch.</div></div><span class="mac-btn" style="height:20px;font-size:11.5px">Use Pixel 8</span></div>
        </div>` + panelFooter();
      break;
    case 'ble':
      body = macHeader() +
        deviceHero(DEV.s23, { mode: 'ble', status: statusLine('warn', 'Connected over Bluetooth · media only'), meta: telemetryMeta({ ago: 'as of 3 min ago' }) }) +
        nowPlaying({ note: 'Playback controls work over Bluetooth.' }) +
        actionsRow(['send', 'clipboard', 'bell', 'link']) +
        `<div class="mac-card" style="padding:10px 12px;display:flex;gap:9px">
          <span style="color:var(--mac-orange)">${I('wifi', 's14')}</span>
          <div style="flex:1"><div style="font-size:12.5px;font-weight:500">Wi‑Fi link lost 3 min ago</div><div class="t-caption" style="margin-top:2px">Files, clipboard and notifications wait until both devices are on the same Wi‑Fi again. Nothing is lost.</div></div>
        </div>` + panelFooter();
      break;
    case 'offline':
      body = macHeader() +
        deviceHero(DEV.s23, { mode: 'off', status: statusLine('off', 'Not connected · last seen 12 min ago'), meta: telemetryMeta({ battery: 61, charging: false, ago: 'as of 12 min ago' }) }) +
        `<div class="mac-card" style="padding:11px 12px">
          <div class="mac-row" style="gap:8px"><span class="t-headline" style="flex:1">Bridgey keeps trying</span><span class="t-caption">next try in 0:24</span></div>
          <div class="t-caption" style="margin-top:4px;line-height:1.45">Usually this means the phone is asleep, in Power saving, or on a different Wi‑Fi network.</div>
          <div class="mac-row" style="gap:6px;margin-top:9px"><span class="mac-btn">${I('refresh', 's12')}Try Now</span><span class="mac-btn">Troubleshoot…</span></div>
        </div>` +
        actionsRow(['send', 'clipboard', 'bell', 'link']) +
        recentList([{ icon: 'photo', title: 'IMG_2041.HEIC', detail: 'Received from Galaxy S23 · 14 min ago', action: 'Show' }]) + panelFooter();
      break;
    case 'call':
      body = macHeader() +
        `<div class="mac-card" style="padding:12px;background:linear-gradient(180deg,rgba(40,200,64,.16),rgba(40,200,64,.06));box-shadow:0 0 0 .5px rgba(40,200,64,.35)">
          <div class="mac-row" style="gap:10px">
            <div style="width:42px;height:42px;border-radius:50%;background:linear-gradient(135deg,#A8B4C8,#6E7C96);color:#fff;display:flex;align-items:center;justify-content:center;font-weight:600;font-size:15px">JN</div>
            <div style="flex:1;min-width:0"><div class="t-caption" style="color:#1B8F35;font-weight:600">INCOMING CALL · GALAXY S23</div><div class="t-title3">Jana Nováková</div><div class="t-caption">mobile +420 6•• ••• 218</div></div>
          </div>
          <div class="mac-row" style="gap:8px;margin-top:11px">
            <span class="mac-btn lg" style="flex:1;background:var(--mac-red);color:#fff">${I('xmark', 's14')}Decline</span>
            <span class="mac-btn lg" style="flex:1;background:var(--mac-green);color:#fff">${I('callFill', 's14')}Answer</span>
          </div>
          <div class="t-caption" style="margin-top:8px;text-align:center">Audio stays on the phone.</div>
        </div>` +
        deviceHero(DEV.s23, { meta: telemetryMeta() }) + nowPlaying({ playing: false, note: 'Paused for the call.' }) + panelFooter();
      break;
    case 'pair-qr':
      body = macHeader('Pair a Phone', { back: true, right: false }) +
        `<div class="mac-card" style="padding:16px 14px 14px;display:flex;flex-direction:column;align-items:center">
          <div style="background:#fff;padding:12px;border-radius:12px;box-shadow:0 0 0 .5px rgba(0,0,0,.12)">${qr(184)}</div>
          <div class="mac-row" style="gap:6px;margin-top:12px">${ring(.82)}<span class="t-caption" style="font-variant-numeric:tabular-nums">Expires in 1:38</span></div>
        </div>` +
        `<div style="padding:0 4px">
          ${[['1', 'Open Bridgey on your Android phone.'], ['2', 'Tap <b>Pair with Mac</b>.'], ['3', 'Point the camera at this code.']].map(([n, t]) =>
          `<div class="mac-row" style="gap:9px;padding:4px 0;font-size:12.5px"><span style="width:18px;height:18px;border-radius:50%;background:var(--mac-fill2);font-size:11px;font-weight:600;display:flex;align-items:center;justify-content:center">${n}</span><span>${t}</span></div>`).join('')}
        </div>
        <div class="t-caption" style="padding:0 4px;line-height:1.45">The code works once and stops when this Mac sleeps or locks. You'll approve the phone here before anything is shared.</div>
        <div class="mac-row" style="justify-content:flex-end;gap:8px"><span class="mac-btn">Cancel</span></div>`;
      break;
    case 'pair-accept':
      body = macHeader('Pair a Phone', { back: false, right: false }) +
        `<div class="mac-card" style="padding:14px 14px 12px">
          <div style="color:var(--mac-label);margin:0 -4px 10px">${linkGlyph({ mode: 'pairing', w: 300, h: 48 })}</div>
          <div class="t-title3">Allow “Galaxy S23 Ultra” to pair?</div>
          <div class="t-caption" style="margin-top:3px">Android 16 · scanned this Mac's code just now</div>
          <div style="margin-top:12px;padding-top:10px;border-top:.5px solid var(--mac-sep)">
            <div class="t-section" style="margin-bottom:6px">After pairing, by default</div>
            ${[['appBadge', 'Its notifications appear on this Mac'], ['callFill', 'You can answer its calls here'], ['music', 'Its media shows in the menu bar'], ['clipboard', 'Clipboard, links and files when you send them']].map(([i, t]) =>
            `<div class="mac-row" style="gap:8px;padding:3px 0;font-size:12.5px"><span class="sec">${I(i, 's14')}</span>${t}</div>`).join('')}
            <div class="t-caption" style="margin-top:6px">Change any of this later in Settings › Devices.</div>
          </div>
        </div>
        <div class="mac-row" style="gap:8px"><span class="mac-btn lg" style="flex:1">Don't Allow</span><span class="mac-btn lg primary" style="flex:1">Allow</span></div>`;
      break;
    case 'paired':
      body = macHeader() +
        `<div class="mac-card" style="padding:16px 14px;text-align:center">
          <div style="color:var(--mac-label);margin:0 -4px 8px">${linkGlyph({ mode: 'wifi', w: 300, h: 48 })}</div>
          <div class="t-title3">Galaxy S23 Ultra is paired</div>
          <div class="t-caption" style="margin-top:4px">Notifications start appearing here as they arrive on the phone.</div>
        </div>` + actionsRow() + panelFooter();
      break;
    case 'empty':
    default:
      body = macHeader('Bridgey', { right: false }) +
        `<div class="mac-card" style="padding:20px 16px 16px;text-align:center">
          <div style="display:flex;justify-content:center;color:var(--mac-label);margin-bottom:12px">${linkGlyph({ mode: 'off', w: 220, h: 48, badge: false })}</div>
          <div class="t-title2">Bring your phone to your Mac</div>
          <div class="t-caption" style="margin:6px 6px 0;line-height:1.5;font-size:12px">Notifications, calls, media and files from your Android phone — directly over your Wi‑Fi. No account, no cloud.</div>
          <div style="margin-top:14px"><span class="mac-btn lg primary wide">${I('qr', 's14')}Pair a Phone…</span></div>
        </div>
        <div class="t-caption" style="padding:0 4px;line-height:1.45">Needs Bridgey on the phone (Android 8+) and both devices on the same Wi‑Fi. Pairing a second Mac isn't available yet.</div>` +
        panelFooter('Nothing leaves your network');
  }
  return `<div class="mac-panel">${body}</div>`;
}

// menu items under the ⋯ button
function macMoreMenu() {
  return `<div class="mac-panel" style="width:220px;padding:5px 9px;gap:0">
    <div class="mac-menuitem">${I('waves', 's14')}Ping Galaxy S23</div>
    <div class="mac-menuitem">${I('call', 's14')}Call Number from Clipboard</div>
    <div class="mac-menuitem">${I('screen', 's14')}Show Phone Screen<span class="kbd">Labs</span></div>
    <div class="mac-sep" style="margin:4px 0"></div>
    <div class="mac-menuitem">${I('stethoscope', 's14')}Connection Check…</div>
    <div class="mac-menuitem">Pause Bridgey for 1 Hour</div>
    <div class="mac-sep" style="margin:4px 0"></div>
    <div class="mac-menuitem">Settings…<span class="kbd">⌘,</span></div>
    <div class="mac-menuitem">Quit Bridgey<span class="kbd">⌘Q</span></div>
  </div>`;
}

function macMenubar({ mode = 'wifi', active = false, dark = false, extra = '' } = {}) {
  return `<div class="mac-menubar ${dark ? 'dark' : ''}">
    <span style="font-size:15px"></span><b style="font-weight:600">Finder</b><span>File</span><span>Edit</span><span>View</span>
    <div class="right">${extra}
      <span class="extra ${active ? 'active' : ''}" title="Bridgey">${menuGlyph(mode, dark ? '#fff' : '#111')}</span>
      <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round">${P.wifi}</svg>
      <span style="font-variant-numeric:tabular-nums;white-space:nowrap">10:26</span>
    </div>
  </div>`;
}

function macNotification({ app = 'WhatsApp', title = 'Pavel', text = 'Are we still on for 7? I booked the table.', from = 'Galaxy S23', actions = true } = {}) {
  return `<div class="mac-notif mac">
    <div style="width:34px;height:34px;border-radius:8px;background:linear-gradient(135deg,#5BE37D,#1DAA48);flex:none;display:flex;align-items:center;justify-content:center;color:#fff">${I('callFill', 's20')}</div>
    <div style="flex:1;min-width:0">
      <div class="mac-row"><span class="t-headline" style="flex:1">${title}</span><span class="t-caption">now</span></div>
      <div style="font-size:12.5px;margin-top:1px;line-height:1.35">${text}</div>
      <div class="t-caption" style="margin-top:3px">${app} · from ${from}</div>
      ${actions ? `<div class="mac-row" style="gap:6px;margin-top:8px"><span class="mac-btn" style="flex:1">Reply</span><span class="mac-btn" style="flex:1">Mark as Read</span></div>` : ''}
    </div>
  </div>`;
}

// ======================================================================
// macOS — Settings window
// ======================================================================
const TABS = [['gear', 'General'], ['phone', 'Devices'], ['appBadge', 'Notifications'], ['hand', 'Privacy'], ['flask', 'Labs']];

function settingsTitlebar(tab) {
  return `<div class="mac-titlebar tall">
    <div class="mac-row"><div class="traffic"><i></i><i></i><i></i></div><div style="flex:1;text-align:center;font-weight:600;font-size:13px;margin-right:52px">${tab}</div></div>
    <div class="mac-tabs">${TABS.map(([ic, t]) => `<div class="mac-tab ${t === tab ? 'on' : ''}" data-tab="${t}"><span class="tic">${I(ic)}</span>${t}</div>`).join('')}</div>
  </div>`;
}

function capRow(icon, title, sub, on, state) {
  const chip = state === 'remote-off' ? `<span class="mac-chip warn">Off on Galaxy S23</span>`
    : state === 'perm' ? `<span class="mac-chip warn">Needs permission</span>` : '';
  return `<div class="mac-form-row">
    <span style="width:24px;height:24px;border-radius:6px;background:var(--mac-fill2);display:flex;align-items:center;justify-content:center;color:var(--mac-label2);flex:none">${I(icon, 's14')}</span>
    <div class="grow"><div class="mac-row" style="gap:7px">${title}${chip}</div><div class="t-caption" style="margin-top:1px">${sub}</div></div>
    <span class="mac-toggle ${on ? 'on' : ''}"></span>
  </div>`;
}

function settingsDevices({ sheet = false } = {}) {
  const list = [
    { d: DEV.s23, s: 'Connected · Wi‑Fi', dot: 'var(--mac-green)', sel: true },
    { d: DEV.pixel, s: 'Connected · Wi‑Fi', dot: 'var(--mac-green)' },
    { d: DEV.mini, s: 'Last seen 2 h ago', dot: 'transparent', off: true },
  ];
  return `<div style="display:flex;height:100%">
    <div style="width:214px;border-right:.5px solid var(--mac-sep);padding:10px 8px;display:flex;flex-direction:column;background:var(--mac-window)">
      <div class="t-section" style="padding:2px 8px 6px">Paired Devices</div>
      ${list.map(x => `<div class="mac-list-row ${x.sel ? 'sel' : ''}">
        <span style="position:relative;display:inline-flex">${I(x.d.kind === 'phone' ? 'phone' : 'desktop', 's20')}<span style="position:absolute;right:-3px;bottom:-2px;width:8px;height:8px;border-radius:50%;background:${x.dot};${x.off ? 'box-shadow:inset 0 0 0 1.4px currentColor;opacity:.6' : 'box-shadow:0 0 0 1.5px ' + (x.sel ? 'var(--mac-accent)' : 'var(--mac-window)')}"></span></span>
        <div style="min-width:0"><div style="font-size:13px">${x.d.name}</div><div class="t-caption">${x.s}</div></div></div>`).join('')}
      <div style="flex:1"></div>
      <div class="mac-row" style="gap:6px;padding:4px"><span class="mac-btn" style="flex:1">${I('qr', 's12')}Pair a Phone…</span></div>
    </div>
    <div style="flex:1;padding:18px 22px;overflow:hidden;display:flex;flex-direction:column;gap:14px">
      <div class="mac-row" style="gap:14px">
        <div style="width:54px;height:54px;border-radius:13px;background:var(--mac-group);box-shadow:0 0 0 .5px var(--mac-sep);display:flex;align-items:center;justify-content:center">${I('phone', 's20')}</div>
        <div style="flex:1"><div class="t-title2">Galaxy S23 Ultra</div><div class="mac-row" style="gap:6px;margin-top:4px"><span class="mac-chip ok">● Connected · Wi‑Fi</span><span class="t-caption">Android 16 · paired 3 Oct 2026</span></div></div>
        <span class="mac-btn">Disconnect</span>
      </div>
      <div>
        <div class="t-section" style="padding:0 4px 6px">What this Mac uses from Galaxy S23 Ultra</div>
        <div class="mac-form-group">
          ${capRow('appBadge', 'Notifications', 'Shown here; actions and replies where Android allows', true)}
          ${capRow('callFill', 'Calls', 'Ring here; answer, decline and dial from this Mac', true)}
          ${capRow('music', 'Media', 'Now playing in the menu bar; media keys control the phone', true, 'perm')}
          ${capRow('clipboard', 'Clipboard and links', 'Only when you send them — never automatically', true)}
          ${capRow('send', 'Files', 'Received files go to Downloads › Bridgey', true)}
          ${capRow('photo', 'Photo sync', 'New photos copy to Pictures › Bridgey', true, 'remote-off')}
          ${capRow('battery', 'Device status', 'Battery, storage, memory and temperature while you look', true)}
        </div>
        <div class="t-caption" style="padding:6px 4px 0;line-height:1.45">${I('info', 's12')} Photo sync is on here but off on Galaxy S23 Ultra. A feature works only when both devices allow it — turn it on in Bridgey on the phone.</div>
      </div>
      <div class="mac-form-group"><div class="mac-form-row"><div class="grow">Use for calls, media and screen sharing<div class="t-caption">When several phones are connected, one of them handles these.</div></div><span class="mac-btn">Galaxy S23 Ultra ${I('updown', 's12')}</span></div></div>
      <div class="mac-row" style="margin-top:auto"><span class="mac-btn danger">Forget Galaxy S23 Ultra…</span><span style="flex:1"></span><span class="t-caption">ID 4F2A·91C0</span></div>
    </div>
  </div>
  ${sheet ? `<div class="mac-scrim"></div><div class="mac-sheet">
      <img src="BRIDGEY_ICON" style="width:56px;height:56px;margin:0 auto 10px;display:block" alt=""/>
      <div class="t-headline" style="font-size:13.5px">Forget “Galaxy S23 Ultra”?</div>
      <div style="font-size:11.5px;line-height:1.45;margin-top:8px;color:var(--mac-label)">This Mac stops connecting to Galaxy S23 Ultra and removes its settings. To use it again, pair both devices again.</div>
      <div class="t-caption" style="font-size:11.5px;line-height:1.45;margin-top:6px">Galaxy S23 Ultra keeps listing this Mac until you forget it there too.</div>
      <div style="display:flex;flex-direction:column;gap:7px;margin-top:16px"><span class="mac-btn lg wide danger" style="font-weight:500">Forget</span><span class="mac-btn lg wide primary">Cancel</span></div>
    </div>` : ''}`;
}

function settingsGeneral() {
  const row = (l, r, sub) => `<div class="mac-form-row"><div class="grow">${l}${sub ? `<div class="t-caption">${sub}</div>` : ''}</div>${r}</div>`;
  return `<div style="padding:20px 60px;display:flex;flex-direction:column;gap:16px">
    <div class="mac-form-group">
      ${row('Name of this Mac', '<span class="mac-btn" style="min-width:180px;justify-content:flex-start;background:var(--mac-group)">MacBook Air</span>', 'Shown on your phones')}
      ${row('Open at login', '<span class="mac-toggle on"></span>')}
      ${row('Show in menu bar', '<span class="mac-btn">Always ' + I('updown', 's12') + '</span>')}
    </div>
    <div class="mac-form-group">
      ${row('Received files', '<span class="mac-btn">' + I('folder', 's12') + ' Bridgey ' + I('updown', 's12') + '</span>', 'Downloads › Bridgey')}
      ${row('Synced photos', '<span class="mac-btn">Photos library ' + I('updown', 's12') + '</span>')}
      ${row('Phone links (tel:)', '<span class="mac-btn">Use Bridgey</span>', 'Call numbers from Safari, Contacts and other apps')}
    </div>
    <div class="mac-form-group">
      ${row('Keyboard shortcut', '<span class="mac-btn">⌃⌥B</span>', 'Open the Bridgey panel from anywhere')}
      ${row('Media keys control the phone', '<span class="mac-toggle on"></span>', 'Only while the phone is playing')}
    </div>
  </div>`;
}

function settingsPrivacy() {
  const r = (i, t, s, where) => `<div class="mac-form-row"><span class="sec">${I(i, 's14')}</span><div class="grow">${t}<div class="t-caption">${s}</div></div><span class="t-caption">${where}</span></div>`;
  return `<div style="padding:20px 48px;display:flex;flex-direction:column;gap:14px">
    <div><div class="t-headline">What leaves this Mac</div><div class="t-caption" style="margin-top:2px">Bridgey talks only to devices you paired, directly over your local network. There is no Bridgey server and no account.</div></div>
    <div class="mac-form-group">
      ${r('clipboard', 'Clipboard and links', 'Only when you press Clipboard or Send Link', 'To the device you choose')}
      ${r('send', 'Files', 'Only files you send', 'To the device you choose')}
      ${r('music', 'Mac playback state', 'If the phone controls Music or Spotify here', 'Paired phones')}
      ${r('battery', 'Mac status', 'Battery and storage, only while a phone shows them', 'Paired phones')}
    </div>
    <div class="mac-form-group">
      <div class="mac-form-row"><div class="grow">Keep notification history<div class="t-caption">Up to 200 notifications for 7 days, only on this Mac. Turning this off deletes it.</div></div><span class="mac-toggle"></span></div>
      <div class="mac-form-row"><div class="grow">Connection diagnostics<div class="t-caption">About 1 MB on this Mac. No message content, file names or addresses.</div></div><span class="mac-btn">Export…</span></div>
    </div>
  </div>`;
}

function settingsLabs() {
  const r = (t, s, on, stage) => `<div class="mac-form-row"><div class="grow"><div class="mac-row" style="gap:7px">${t}<span class="mac-chip">${stage}</span></div><div class="t-caption">${s}</div></div><span class="mac-toggle ${on ? 'on' : ''}"></span></div>`;
  return `<div style="padding:20px 48px;display:flex;flex-direction:column;gap:14px">
    <div class="mac-card" style="background:var(--mac-group);display:flex;gap:10px;align-items:flex-start">${I('flask', 's20')}<div><div class="t-headline">Labs features are unfinished</div><div class="t-caption" style="margin-top:2px;line-height:1.45">They may drain battery, misbehave or change. Each needs to be turned on here and on the phone.</div></div></div>
    <div class="mac-form-group">
      ${r('Use the phone as a touchpad', 'Move the pointer and type from the phone', true, 'Experimental')}
      ${r('Show the phone screen', 'View-only mirror in a window', false, 'Experimental')}
      ${r('Bluetooth fallback', 'Keep media controls when Wi‑Fi drops', false, 'Development')}
      ${r('Web and Books handoff', 'Continue a page or passage on the other device', true, 'Alpha')}
    </div>
  </div>`;
}

function settingsNotifications() {
  const app = (bg, name, mode) => `<div class="mac-form-row"><span style="width:22px;height:22px;border-radius:6px;background:${bg}"></span><div class="grow">${name}</div><span class="mac-btn">${mode} ${I('updown', 's12')}</span></div>`;
  return `<div style="padding:20px 48px;display:flex;flex-direction:column;gap:14px">
    <div class="mac-form-group"><div class="mac-form-row"><div class="grow">Phone notifications on this Mac<div class="t-caption">Uses macOS notifications. Focus and Do Not Disturb on this Mac apply.</div></div><span class="mac-chip ok">● Allowed</span></div></div>
    <div><div class="t-section" style="padding:0 4px 6px">When you click a notification</div>
    <div class="mac-form-group">
      ${app('linear-gradient(135deg,#5BE37D,#1DAA48)', 'WhatsApp', 'Open WhatsApp Web')}
      ${app('linear-gradient(135deg,#FF6A6A,#D4145A)', 'Gmail', 'Open in browser')}
      ${app('linear-gradient(135deg,#7AA7FF,#2E5BFF)', 'Messages', 'Show on phone')}
      ${app('linear-gradient(135deg,#FFC24B,#FF7A00)', 'Other apps', 'Do nothing')}
    </div></div>
  </div>`;
}

function macSettings(tab = 'Devices', opts = {}) {
  const content = { General: settingsGeneral, Devices: settingsDevices, Notifications: settingsNotifications, Privacy: settingsPrivacy, Labs: settingsLabs }[tab](opts);
  return `<div class="mac-window mac" style="width:${opts.w || 760}px;height:${opts.h || 600}px;position:relative;display:flex;flex-direction:column">
    ${settingsTitlebar(tab)}<div style="flex:1;min-height:0;position:relative">${content}</div></div>`;
}

// ======================================================================
// Android
// ======================================================================
function statusBar(time = '10:26', light) {
  return `<div class="statusbar" ${light ? 'style="color:#fff"' : ''}><span>${time}</span><span style="display:flex;gap:4px;align-items:center">${M('wifi', 'f')}${M('signal_cellular_alt', 'f')}${M('battery_5_bar', 'f')}</span></div>`;
}
function navBar(on = 'Devices') {
  const items = [['devices', 'Devices'], ['history', 'Activity'], ['settings', 'Settings']];
  return `<div class="and-navbar">${items.map(([ic, t]) => `<div class="and-navitem ${t === on ? 'on' : ''}" data-nav="${t}"><span class="pill">${M(ic)}${t === 'Activity' ? '' : ''}</span>${t}</div>`).join('')}</div>`;
}
function andStatus(kind, text) {
  const c = { ok: '#1E9E4A', warn: '#E08600', off: 'var(--md-outline)', pair: 'var(--md-primary)' }[kind];
  const g = kind === 'warn' ? M('bluetooth', 's18').replace('class="ms', `style="color:${c}" class="ms`) : `<span class="status-dot" style="background:${kind === 'off' ? 'transparent' : c};${kind === 'off' ? 'box-shadow:inset 0 0 0 1.5px ' + c : ''}"></span>`;
  return `<div style="display:flex;align-items:center;gap:6px" class="body-m var">${g}${text}</div>`;
}

function andHome({ state = 'ok' } = {}) {
  const mode = state === 'off' ? 'off' : state === 'ble' ? 'ble' : 'wifi';
  const st = state === 'off' ? andStatus('off', 'Not connected · last seen 12 min ago') : state === 'ble' ? andStatus('warn', 'Bluetooth only · media controls') : andStatus('ok', 'Connected · Wi‑Fi');
  const dis = state === 'off' ? 'dis' : '';
  return `${statusBar()}
  <div class="and-topbar"><span class="title">Bridgey</span><span class="and-iconbtn">${M('qr_code_scanner')}</span><span class="and-iconbtn">${M('more_vert')}</span></div>
  <div class="and-scroll" style="padding:0 16px">
    <div style="display:flex;gap:8px;margin:0 0 14px"><span class="and-chip sel">${M('check')}MacBook Air</span><span class="and-chip">${M('desktop_mac')}Mac mini</span><span class="and-chip">${M('add')}</span></div>
    <div class="and-card" style="background:${state === 'off' ? 'var(--md-surface-c-high)' : 'linear-gradient(160deg,var(--md-primary-container) 0%,var(--md-surface-c-high) 85%)'};border-radius:28px;padding:18px 20px 18px">
      <div style="color:var(--md-on-surface);margin:0 -8px 10px">${linkGlyph({ left: 'phone', right: 'laptop', mode, w: 340, h: 54, muted: 'rgba(120,124,140,.6)' })}</div>
      <div style="display:flex;align-items:flex-end;gap:8px"><div style="flex:1"><div class="headline-s">MacBook Air</div><div style="margin-top:4px">${st}</div></div>${M('chevron_right')}</div>
      <div class="body-s var" style="display:flex;gap:14px;margin-top:12px;padding-top:12px;border-top:1px solid color-mix(in srgb,var(--md-outline-var) 70%,transparent)">
        <span style="display:flex;gap:4px;align-items:center">${M('battery_charging_80', 's18')}64 %</span><span style="display:flex;gap:4px;align-items:center">${M('hard_drive', 's18')}212 GB free</span>${state === 'off' ? '<span style="margin-left:auto">as of 12 min ago</span>' : ''}
      </div>
    </div>
    ${state === 'off' ? `<div class="and-card" style="margin-top:12px;border-radius:20px;display:flex;gap:12px">
      <span style="color:var(--md-on-surface-var)">${M('sync_problem')}</span>
      <div style="flex:1"><div class="title-s">Bridgey keeps trying</div><div class="body-m var" style="margin-top:2px">Usually the Mac is asleep or on another Wi‑Fi network.</div>
      <div style="display:flex;gap:8px;margin-top:10px"><span class="and-btn tonal" style="height:36px;padding:0 16px">Try now</span><span class="and-btn text" style="height:36px">Troubleshoot</span></div></div></div>` : ''}
    <div style="display:grid;grid-template-columns:1fr 1fr;gap:10px;margin-top:12px">
      ${[['upload_file', 'Send files', 'To MacBook Air'], ['content_paste', 'Send clipboard', 'Text you copied'], ['notifications_active', 'Ring Mac', 'Play a sound'], ['open_in_browser', 'Open link', 'From your clipboard']].map(([ic, t, s]) =>
      `<div class="and-tile ${dis}${state === 'ble' && ic !== 'notifications_active' ? ' dis' : ''}"><span class="ic">${M(ic)}</span><div><div class="title-s">${t}</div><div class="body-s var">${s}</div></div></div>`).join('')}
    </div>
    ${state !== 'off' ? `<div class="and-card" style="margin-top:12px;border-radius:20px;display:flex;align-items:center;gap:12px;padding:12px 12px 12px 12px">
      <div style="width:52px;height:52px;border-radius:12px;background:${ART.b};flex:none"></div>
      <div style="flex:1;min-width:0"><div class="title-s" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis">Let It Happen</div><div class="body-s var">Music on MacBook Air</div></div>
      <span class="and-iconbtn" style="width:40px;height:40px;color:var(--md-on-surface)">${M('skip_previous', 'f')}</span>
      <span style="width:48px;height:48px;border-radius:16px;background:var(--md-primary);color:var(--md-on-primary);display:flex;align-items:center;justify-content:center">${M('pause', 'f')}</span>
      <span class="and-iconbtn" style="width:40px;height:40px;color:var(--md-on-surface)">${M('skip_next', 'f')}</span>
    </div>` : ''}
  </div>
  ${navBar('Devices')}<div class="gesturebar" style="background:var(--md-surface-c)"></div>`;
}

function andDevice() {
  const row = (ic, t, s, on, extra = '') => `<div class="and-list-item"><span class="and-lead" style="background:var(--md-surface-c-high);color:var(--md-on-surface-var)">${M(ic)}</span><div class="grow"><div class="body-l">${t}</div><div class="body-m var">${s}</div>${extra}</div><span class="and-switch ${on ? 'on' : ''}"></span></div>`;
  return `${statusBar()}
  <div class="and-topbar"><span class="and-iconbtn">${M('arrow_back')}</span><span class="title" style="padding-left:4px">MacBook Air</span><span class="and-iconbtn">${M('more_vert')}</span></div>
  <div class="and-scroll">
    <div style="padding:4px 24px 8px">${andStatus('ok', 'Connected · Wi‑Fi · paired 3 Oct 2026')}</div>
    <div class="and-section">What this phone shares with MacBook Air</div>
    ${row('notifications', 'Notifications', 'Title, text and app name · 14 apps', true)}
    ${row('call', 'Calls', 'Answer and dial from the Mac', true)}
    ${row('music_note', 'Media', 'Now playing and controls', true)}
    ${row('photo_library', 'Photo sync', 'New photos and videos', false, '<div class="label-m" style="color:var(--md-tertiary);margin-top:4px">MacBook Air is ready · turn on to start</div>')}
    ${row('content_paste', 'Clipboard and links', 'Only when you send them', true)}
    ${row('battery_full', 'Phone status', 'While the Mac shows it', true)}
    <div class="and-divider" style="margin:8px 16px"></div>
    <div class="and-section">This phone uses from MacBook Air</div>
    ${row('music_cast', 'Mac media controls', 'Control Music or Spotify on the Mac', true)}
    <div style="padding:16px 16px 8px"><span class="and-btn text err">${M('link_off')}Forget MacBook Air</span></div>
  </div><div class="gesturebar"></div>`;
}

function andActivity() {
  return `${statusBar()}
  <div class="and-topbar"><span class="title">Activity</span><span class="and-iconbtn">${M('filter_list')}</span></div>
  <div style="display:flex;gap:8px;padding:0 16px 8px"><span class="and-chip sel">${M('check')}All</span><span class="and-chip">Files</span><span class="and-chip">Links</span><span class="and-chip">Calls</span></div>
  <div class="and-scroll">
    <div class="and-section">Now</div>
    <div class="and-list-item"><span class="and-lead">${M('upload')}</span><div class="grow"><div class="body-l">3 photos to MacBook Air</div><div class="and-progress" style="margin:7px 0 5px"><i style="width:36%"></i></div><div class="body-s var">42 of 118 MB · about 20 s left</div></div><span class="and-iconbtn">${M('close')}</span></div>
    <div class="and-section">Needs attention</div>
    <div style="margin:0 16px" class="and-card"><div style="display:flex;gap:12px"><span style="color:var(--md-error)">${M('error')}</span><div style="flex:1"><div class="title-s">4 photos weren't sent</div><div class="body-m var" style="margin-top:2px">File transfer is off on MacBook Air. Turn it on in Bridgey on the Mac (Settings › Devices), then send again.</div>
      <div style="display:flex;gap:8px;margin-top:10px"><span class="and-btn tonal" style="height:36px;padding:0 16px">Send again</span><span class="and-btn text" style="height:36px">Dismiss</span></div></div></div></div>
    <div class="and-section">Today</div>
    <div class="and-list-item"><span class="and-lead" style="background:var(--md-surface-c-high);color:var(--md-on-surface-var)">${M('download')}</span><div class="grow"><div class="body-l">Invoice-Oct.pdf</div><div class="body-m var">From MacBook Air · 09:12</div></div><span class="and-btn text" style="height:36px">Open</span></div>
    <div class="and-list-item"><span class="and-lead" style="background:var(--md-surface-c-high);color:var(--md-on-surface-var)">${M('link')}</span><div class="grow"><div class="body-l" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis">developer.apple.com/design/human…</div><div class="body-m var">From MacBook Air · 08:47</div></div><span class="and-btn text" style="height:36px">Open</span></div>
    <div class="and-list-item"><span class="and-lead" style="background:var(--md-surface-c-high);color:var(--md-on-surface-var)">${M('call_made')}</span><div class="grow"><div class="body-l">Call started from Mac</div><div class="body-m var">+420 777 ••• 104 · 08:30</div></div></div>
  </div>
  ${navBar('Activity')}<div class="gesturebar" style="background:var(--md-surface-c)"></div>`;
}

function andSettings() {
  const it = (ic, t, s, trail = M('chevron_right'), tint) => `<div class="and-list-item"><span style="color:${tint || 'var(--md-on-surface-var)'}">${M(ic)}</span><div class="grow"><div class="body-l">${t}</div>${s ? `<div class="body-m var">${s}</div>` : ''}</div><span class="var">${trail}</span></div>`;
  return `${statusBar()}
  <div style="padding:20px 24px 12px" class="headline-m">Settings</div>
  <div class="and-scroll">
    <div style="margin:0 16px 8px" class="and-card"><div style="display:flex;gap:12px"><span style="color:#E08600">${M('battery_alert')}</span><div style="flex:1"><div class="title-s">Battery optimisation may pause Bridgey</div><div class="body-m var" style="margin-top:2px">Samsung can stop Bridgey in the background. Allowing it keeps calls and notifications on time.</div><span class="and-btn tonal" style="height:36px;padding:0 16px;margin-top:10px">Allow in background</span></div></div></div>
    ${it('smartphone', 'This phone', 'Galaxy S23 Ultra')}
    ${it('notifications', 'Notification access', 'Allowed · 14 apps forwarded')}
    ${it('tune', 'Defaults for new devices', 'Notifications, calls, media')}
    ${it('folder', 'Received files', 'Download › Bridgey')}
    ${it('shield_lock', 'Privacy and diagnostics', 'What leaves this phone')}
    ${it('science', 'Labs', 'Touchpad, screen sharing, Pocket mode')}
    ${it('info', 'About Bridgey', 'Version 0.7 · open source')}
    <div style="padding:16px 16px"><span class="and-btn outlined" style="width:100%;color:var(--md-error);box-shadow:inset 0 0 0 1px var(--md-outline-var)">${M('power_settings_new')}Turn off Bridgey</span></div>
  </div>
  ${navBar('Settings')}<div class="gesturebar" style="background:var(--md-surface-c)"></div>`;
}

function andPairScan() {
  return `<div style="position:absolute;inset:0;background:radial-gradient(80% 60% at 50% 35%,#59617A 0%,#2A2E3B 55%,#111319 100%)"></div>
  <div style="position:absolute;left:60px;top:250px;width:290px;height:200px;border-radius:12px;background:linear-gradient(180deg,#C9CEDA,#9CA3B4);opacity:.35;filter:blur(2px);transform:perspective(600px) rotateX(18deg)"></div>
  <div style="position:relative;z-index:2;display:flex;flex-direction:column;height:100%" class="dark">
    ${statusBar('10:27', true)}
    <div class="and-topbar" style="color:#fff"><span class="and-iconbtn" style="color:#fff">${M('close')}</span><span class="title" style="padding-left:4px;color:#fff">Pair with Mac</span><span class="and-iconbtn" style="color:#fff">${M('flashlight_off')}</span></div>
    <div style="flex:1;display:flex;align-items:center;justify-content:center;margin-top:-60px">
      <div style="width:250px;height:250px;position:relative">
        ${['top:0;left:0;border-width:4px 0 0 4px;border-radius:28px 0 0 0', 'top:0;right:0;border-width:4px 4px 0 0;border-radius:0 28px 0 0', 'bottom:0;left:0;border-width:0 0 4px 4px;border-radius:0 0 0 28px', 'bottom:0;right:0;border-width:0 4px 4px 0;border-radius:0 0 28px 0'].map(s => `<span style="position:absolute;width:56px;height:56px;border:solid #fff;${s}"></span>`).join('')}
        <div style="position:absolute;inset:34px;opacity:.55;filter:blur(.6px)">${qr(182, '#1d2230')}</div>
        <div style="position:absolute;left:20px;right:20px;top:46%;height:2px;background:linear-gradient(90deg,transparent,#19D3FF,transparent);box-shadow:0 0 14px #19D3FF"></div>
      </div>
    </div>
    <div class="and-sheet" style="position:relative;background:var(--md-surface-c-low);color:var(--md-on-surface)">
      <div class="handle"></div>
      <div style="padding:4px 24px 0">
        <div class="title-l">Point at the code on your Mac</div>
        <div class="body-m var" style="margin-top:8px">On the Mac, click <b style="color:var(--md-on-surface)">Bridgey</b> in the menu bar, then <b style="color:var(--md-on-surface)">Pair a Phone</b>.</div>
        <div style="display:flex;gap:10px;margin-top:16px;align-items:center" class="body-s var">${M('lock', 's18')}Codes work once and expire after 2 minutes. Nothing is shared until you approve on the Mac.</div>
      </div>
    </div>
    <div class="gesturebar" style="background:var(--md-surface-c-low)"></div>
  </div>`;
}

function andPairWait({ done = false } = {}) {
  const step = (s, t, sub) => `<div style="display:flex;gap:14px;align-items:flex-start;padding:10px 0">
    ${s === 'done' ? `<span style="width:28px;height:28px;border-radius:50%;background:var(--md-primary);color:var(--md-on-primary);display:flex;align-items:center;justify-content:center">${M('check', 's18')}</span>`
      : s === 'now' ? `<span style="width:28px;height:28px;border-radius:50%;box-shadow:inset 0 0 0 3px var(--md-secondary-container);position:relative"><span style="position:absolute;inset:0;border-radius:50%;border:3px solid transparent;border-top-color:var(--md-primary);border-right-color:var(--md-primary)"></span></span>`
        : `<span style="width:28px;height:28px;border-radius:50%;box-shadow:inset 0 0 0 2px var(--md-outline-var)"></span>`}
    <div style="flex:1"><div class="title-m">${t}</div>${sub ? `<div class="body-m var">${sub}</div>` : ''}</div></div>`;
  return `${statusBar()}
  <div class="and-topbar"><span class="and-iconbtn">${M('close')}</span><span class="title" style="padding-left:4px">Pair with Mac</span></div>
  <div class="and-scroll" style="padding:12px 24px">
    <div style="color:var(--md-on-surface);margin:10px -8px 20px">${linkGlyph({ left: 'phone', right: 'laptop', mode: done ? 'wifi' : 'pairing', w: 380, h: 70 })}</div>
    <div class="headline-s">${done ? 'Paired with MacBook Air' : 'Approve on MacBook Air'}</div>
    <div class="body-l var" style="margin-top:8px">${done ? 'Your notifications, calls and media now appear on the Mac.' : 'Click <b style="color:var(--md-on-surface)">Allow</b> on the Mac to finish. This phone waits for 2 minutes.'}</div>
    <div style="margin-top:22px">
      ${step('done', 'Code scanned', 'MacBook Air · identity checked')}
      ${step('done', 'Secure connection', 'Keys exchanged on your Wi‑Fi')}
      ${step(done ? 'done' : 'now', 'Approved on the Mac', done ? 'Just now' : 'Waiting…')}
    </div>
  </div>
  <div style="padding:16px 24px 20px;display:flex;justify-content:flex-end;gap:8px">${done ? `<span class="and-btn text">Choose what to share</span><span class="and-btn filled">Done</span>` : `<span class="and-btn outlined">Cancel</span>`}</div>
  <div class="gesturebar"></div>`;
}

function andPermission() {
  return `${andDevice()}<div class="and-scrim"></div>
  <div class="and-sheet">
    <div class="handle"></div>
    <div style="padding:8px 24px 0">
      <div style="width:56px;height:56px;border-radius:18px;background:var(--md-primary-container);color:var(--md-on-primary-container);display:flex;align-items:center;justify-content:center;margin-bottom:16px">${M('notifications', 's28')}</div>
      <div class="headline-s">Show notifications on MacBook Air</div>
      <div class="body-m var" style="margin-top:10px">Bridgey needs <b style="color:var(--md-on-surface)">Notification access</b>. Android will ask on the next screen.</div>
      <div style="margin-top:16px;display:flex;flex-direction:column;gap:12px">
        ${[['send_to_mobile', 'Sent only to MacBook Air', 'Directly over your Wi‑Fi. No server, no account.'], ['visibility', 'App name, title and text', 'Not photos or attachments. Pick apps later.'], ['undo', 'Turn it off any time', 'Here or in Android settings.']].map(([i, t, s]) => `<div style="display:flex;gap:14px"><span class="var">${M(i)}</span><div><div class="title-s">${t}</div><div class="body-s var">${s}</div></div></div>`).join('')}
      </div>
      <div style="display:flex;justify-content:flex-end;gap:8px;margin-top:24px"><span class="and-btn text">Not now</span><span class="and-btn filled">Continue</span></div>
    </div>
  </div>`;
}

function andShare() {
  return `<div style="position:absolute;inset:0;background:linear-gradient(180deg,#E9E4DC,#CFC7BA)"></div>
  <div style="position:absolute;left:0;right:0;top:40px;bottom:0;padding:24px;opacity:.9"><div style="height:380px;border-radius:12px;background:${ART.c}"></div></div>
  <div class="and-scrim"></div>
  <div class="and-sheet">
    <div class="handle"></div>
    <div style="padding:6px 24px 4px;display:flex;align-items:center;gap:14px">
      <div style="width:48px;height:48px;border-radius:10px;background:${ART.c}"></div>
      <div style="flex:1"><div class="title-m">IMG_2044.jpg</div><div class="body-s var">4.2 MB · photo</div></div>
    </div>
    <div class="and-section" style="padding-top:14px">Send with Bridgey to</div>
    ${[['laptop_mac', 'MacBook Air', 'Connected · Wi‑Fi', true, false], ['desktop_mac', 'Mac mini', 'Not connected · sends when it’s back', false, false]].map(([i, t, s, sel]) => `<div class="and-list-item" style="${sel ? 'background:var(--md-secondary-container);margin:0 12px;border-radius:28px;padding-left:12px' : 'margin:0 12px;padding-left:12px'}"><span class="and-lead" style="${sel ? 'background:var(--md-primary);color:var(--md-on-primary)' : ''}">${M(i)}</span><div class="grow"><div class="body-l">${t}</div><div class="body-m var">${s}</div></div>${sel ? M('check_circle', 'f') : ''}</div>`).join('')}
    <div style="padding:18px 24px 0;display:flex;justify-content:flex-end;gap:8px"><span class="and-btn text">Cancel</span><span class="and-btn filled">${M('send')}Send</span></div>
  </div>`;
}

function andShade() {
  const tile = (ic, t, s, on) => `<div style="flex:1;height:64px;border-radius:32px;background:${on ? 'var(--md-primary)' : 'var(--md-surface-c-highest)'};color:${on ? 'var(--md-on-primary)' : 'var(--md-on-surface)'};display:flex;align-items:center;gap:10px;padding:0 14px">${M(ic)}<div style="min-width:0"><div class="label-l" style="white-space:nowrap">${t}</div><div class="body-s" style="opacity:.8;white-space:nowrap">${s}</div></div></div>`;
  return `<div style="position:absolute;inset:0;background:var(--md-surface-c-lowest)"></div><div style="position:relative;z-index:1;display:flex;flex-direction:column;height:100%">
  ${statusBar()}
  <div style="padding:8px 16px 0" class="body-m var">Sun, 1 Nov</div>
  <div style="padding:12px 12px 0;display:flex;flex-direction:column;gap:10px">
    <div style="display:flex;gap:10px">${tile('wifi', 'Home 5G', 'Connected', true)}${tile('bluetooth', 'Bluetooth', 'On', true)}</div>
    <div style="display:flex;gap:10px">${tile('content_paste_go', 'Bridgey', 'Send clipboard', false)}${tile('do_not_disturb_on', 'Do not disturb', 'Off', false)}</div>
  </div>
  <div style="padding:20px 12px 0;display:flex;flex-direction:column;gap:3px">
    <div style="background:var(--md-surface-c-high);border-radius:24px 24px 6px 6px;padding:14px 16px">
      <div style="display:flex;align-items:center;gap:8px" class="body-s var"><span style="width:20px;height:20px;border-radius:50%;background:var(--md-primary);color:var(--md-on-primary);display:flex;align-items:center;justify-content:center;font-size:12px;font-weight:700">${typeof T !== 'undefined' ? T.pair({ size: 14, color: 'currentColor' }) : 'T'}</span>Bridgey · MacBook Air</div>
      <div style="display:flex;align-items:center;gap:10px;margin-top:8px"><div style="flex:1"><div class="title-s">Connected to MacBook Air</div><div class="body-m var">Notifications, calls and media are shared</div></div><div style="color:var(--md-on-surface)">${linkGlyph({ left: 'phone', right: 'laptop', w: 120, h: 30, badge: false })}</div></div>
      <div style="display:flex;gap:8px;margin-top:12px"><span class="and-btn tonal" style="height:32px;padding:0 14px;font-size:13px">Send clipboard</span><span class="and-btn tonal" style="height:32px;padding:0 14px;font-size:13px">Ring Mac</span></div>
    </div>
    <div style="background:var(--md-surface-c-high);border-radius:6px 6px 24px 24px;padding:14px 16px">
      <div style="display:flex;align-items:center;gap:8px" class="body-s var"><span style="width:20px;height:20px;border-radius:50%;background:var(--md-primary);color:var(--md-on-primary);display:flex;align-items:center;justify-content:center;font-size:12px;font-weight:700">${typeof T !== 'undefined' ? T.pair({ size: 14, color: 'currentColor' }) : 'T'}</span>Bridgey · now</div>
      <div class="title-s" style="margin-top:8px">Sending 3 photos to MacBook Air</div>
      <div class="and-progress" style="margin:8px 0 6px"><i style="width:36%"></i></div>
      <div style="display:flex;align-items:center"><span class="body-s var" style="flex:1">42 of 118 MB</span><span class="and-btn text" style="height:28px;padding:0 6px;font-size:13px">Cancel</span></div>
    </div>
  </div>
  <div style="flex:1"></div><div class="gesturebar"></div></div>`;
}

const SCREENS = { home: andHome, device: andDevice, activity: andActivity, settings: andSettings, 'pair-scan': andPairScan, 'pair-wait': andPairWait, permission: andPermission, share: andShare, shade: andShade };
function phone(screen = 'home', { dark = false, opts = {} } = {}) {
  const content = SCREENS[screen](opts);
  return `<div class="phone and ${dark ? 'dark' : ''}"><div class="phone-cam"></div><div class="phone-screen">${content}</div></div>`;
}

// Current-state recreations used on the audit board (simplified, for annotation only).
function currentMacPanel() {
  return `<div class="mac-panel mac" style="gap:12px;padding:16px">
    <div class="mac-row" style="gap:10px"><img src="BRIDGEY_ICON" style="width:34px;height:34px;border-radius:8px" alt=""><div style="flex:1"><div class="t-headline">Bridgey</div><div class="t-caption">Connected to Galaxy S23 Ultra</div></div><span class="status-dot" style="background:var(--mac-green)"></span></div>
    <div class="mac-card" style="border-radius:14px">
      <div class="mac-row" style="gap:10px"><div style="width:42px;height:42px;border-radius:10px;background:var(--mac-accent);color:#fff;display:flex;align-items:center;justify-content:center">${I('phone', 's20')}</div><div style="flex:1"><div class="t-headline">Galaxy S23 Ultra</div><div class="t-caption2">Android · Phone</div><div class="t-caption">▮ 82% · Charging</div><div class="t-caption">◫ 118 GB free</div><div class="t-caption">🧠 3.1 GB free · ⚙ 12% CPU · 🌡 31°C</div></div><span class="sec">${I('chevR', 's12')}</span><span class="sec">${I('xCircle', 's14')}</span></div>
      <div class="mac-card" style="margin-top:10px;background:rgba(10,132,255,.08)"><div class="t-caption2">SPOTIFY · GALAXY S23 ULTRA</div><div class="t-headline">Midnight City</div><div class="t-caption">M83</div><div class="mac-progress" style="margin:8px 0"><i style="width:38%"></i></div></div>
      <div style="display:grid;grid-template-columns:repeat(4,1fr);gap:6px;margin-top:10px">${['Clipboard', 'Send Files…', 'Ring', 'Ping', 'Call', 'Link', 'Screen'].map(t => `<div class="mac-action" style="font-size:10px;padding:6px 0">${t}</div>`).join('')}</div>
      <div class="t-caption" style="margin-top:8px">${I('checkCircle', 's12')} Delivered to Galaxy S23 Ultra</div>
    </div>
    <div class="t-caption" style="line-height:1.4">Files, media, calls, links and screen share currently use Galaxy S23 Ultra. <span style="color:var(--mac-accent)">Use Pixel 8 for these features</span></div>
    <div class="mac-sep"></div>
    <div class="mac-row t-caption"><span style="color:var(--mac-label)">${I('gear', 's12')} Settings</span><span style="flex:1"></span>Quit Bridgey</div>
  </div>`;
}

return { I, M, P, linkGlyph, menuGlyph, qr, ring, macPanel, macMoreMenu, macMenubar, macNotification, macSettings, phone, currentMacPanel, DEV, ART };
})();

// Resolve the brand icon path relative to the including page.
function bridgeyFixIcons(root = document, path = '../assets/icon.png') {
  root.querySelectorAll('img[src="BRIDGEY_ICON"]').forEach(img => { img.src = path; });
}

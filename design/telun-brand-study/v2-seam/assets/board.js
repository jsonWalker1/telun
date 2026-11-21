// Board helper: fixes icon paths and records the board height for render.sh.
// Boards written as <script type="text/x-board"> are evaluated as template literals so they can
// call the component library inline.
function renderBoards() {
  document.querySelectorAll('script[type="text/x-board"]').forEach(sc => {
    const html = new Function('return `' + sc.textContent + '`')();
    sc.insertAdjacentHTML('afterend', html);
  });
}
window.addEventListener('load', () => {
  renderBoards();
  bridgeyFixIcons(document, S2.iconURL(128));
  setTimeout(() => { document.documentElement.setAttribute('data-h', Math.ceil(document.querySelector('.board').getBoundingClientRect().height)); }, 50);
});

// Wraps a Mac UI fragment in a slice of desktop with the menu bar.
function desk(inner, { dark = false, w = 400, mode = 'wifi', pad = '6px 12px 24px', align = 'flex-end' } = {}) {
  return `<div class="mac-desktop ${dark ? 'wall-dark dark' : 'wall-light'}" style="width:${w}px">
    ${B.macMenubar({ mode, active: true, dark })}
    <div class="mac ${dark ? 'dark' : ''}" style="display:flex;justify-content:${align};gap:14px;align-items:flex-start;padding:${pad}">${inner}</div></div>`;
}

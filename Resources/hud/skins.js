// Look of the app ("skins"), mirror of mobile/.../Skin.kt. Same buttons in the same places;
// colours (pastel green, grey and red only), button shapes, lettering, panel texture and how
// dark the satellite map is change. Map markings always keep their bright colours.
const Skin = (() => {
  const PG = '#B9D8A9', PG2 = '#8FB581', PG3 = '#4D6647', GD = '#232724', GM = '#474D48', GL = '#D3D8D1';
  const RED = '#D64A42', REDD = '#8F2A25', INK = '#151A14', PALE = '#EEF3EA';

  const dark = (id, name, o) => Object.assign({
    id, name, text: PALE, muted: '#A3ADA0', olive: PG2, onOlive: INK, oliveLight: GM, green: PG, red: RED, amber: GL,
    hitIdle: '#3A1714', onHitIdle: '#F1B5AF', enemy: REDD, onEnemy: '#fff', objective: PG3, onObjective: '#fff',
    alert: GL, onAlert: REDD, alertEdge: RED, deaths: '#F08A82', dialog: '#131712', dialogSurface: '#1E231D',
    shape: 'cut', font: 'condensed', pattern: 'none', mapSat: 1, mapBright: 1, mapInvert: false
  }, o, { regroup: o.regroup || o.bg, onRegroup: o.onRegroup || o.text || PALE });

  const all = [
    dark('crate', 'Ammo crate', { bg: '#2B302A', surface: 'rgba(58,64,56,.95)', edge: PG2, line: '#11140F', shape: 'sharp', pattern: 'hazard', mapSat: .6, mapBright: .82 }),
    {
      id: 'desert', name: 'Desert', bg: '#E6EAE3', surface: 'rgba(211,216,209,.95)', edge: '#5A615A', line: '#5A615A', text: INK, muted: '#4F564F',
      olive: PG2, onOlive: INK, oliveLight: '#9AA396', green: PG3, red: RED, amber: GM, hitIdle: '#F2D6D3', onHitIdle: REDD,
      enemy: REDD, onEnemy: '#fff', objective: PG3, onObjective: '#fff', regroup: '#E6EAE3', onRegroup: INK,
      alert: GM, onAlert: '#fff', alertEdge: GD, deaths: REDD, dialog: '#DDE2DA', dialogSurface: '#EDF0EB',
      shape: 'cut', font: 'condensed', pattern: 'none', mapSat: .55, mapBright: .92, mapInvert: false
    },
    dark('forest', 'Woodland', { bg: '#384736', surface: 'rgba(46,58,44,.95)', edge: PG2, line: '#1C241B', shape: 'round', pattern: 'dots', mapSat: .85, mapBright: .85 }),
    dark('net', 'Camo net', { bg: '#20261F', surface: 'rgba(21,25,21,.92)', edge: PG2, line: PG3, shape: 'leaf', pattern: 'net', mapSat: .75, mapBright: .78 }),
    dark('jet', 'Jet HUD', { bg: 'rgba(0,0,0,.6)', surface: 'rgba(0,0,0,.35)', edge: PG, line: PG, text: PG, muted: 'rgba(185,216,169,.7)', shape: 'brackets', font: 'mono', mapSat: .5, mapBright: .7 }),
    dark('holo', 'Hologram', { bg: 'rgba(185,216,169,.16)', surface: 'rgba(26,42,31,.7)', edge: PG, line: 'rgba(185,216,169,.6)', text: '#EAFFDF', shape: 'round', font: 'light', pattern: 'scan', mapSat: .55, mapBright: .62 }),
    dark('pixel', 'Pixel 8-bit', { bg: '#3F473F', surface: '#1D211D', edge: PG, line: '#0C0E0C', shape: 'sharp', font: 'mono', pattern: 'none' }),
    dark('jungle', 'Jungle', { bg: '#2C342A', surface: 'rgba(29,33,28,.94)', edge: PG2, line: PG3, shape: 'hex', mapSat: 1.1, mapBright: .76 }),
    dark('minimal', 'Minimal', { bg: 'rgba(0,0,0,.2)', surface: 'rgba(0,0,0,.55)', edge: 'transparent', line: 'rgba(255,255,255,.4)', text: '#fff', muted: '#C7CCC5', shape: 'pill', font: 'light', mapSat: .55, mapBright: .64 }),
    dark('thermal', 'Thermal sniper', { bg: 'rgba(0,0,0,.8)', surface: 'rgba(0,0,0,.88)', edge: 'rgba(185,216,169,.55)', line: 'rgba(185,216,169,.55)', text: PG, muted: 'rgba(185,216,169,.6)', shape: 'pill', font: 'mono', pattern: 'scan', mapSat: 0, mapBright: .5, mapInvert: true }),
    {
      id: 'classic', name: 'Classic', bg: '#0A0D09', surface: 'rgba(17,22,16,.94)', edge: '#C8844A', line: '#6E4523', text: '#E2D5B5', muted: '#8C9484',
      olive: '#283320', onOlive: '#E2D5B5', oliveLight: '#4A5C3B', green: '#84CC16', red: '#DC2626', amber: '#D97706',
      hitIdle: '#331111', onHitIdle: '#FECACA', enemy: '#331111', onEnemy: '#FECACA', objective: '#2E2214', onObjective: '#E2D5B5',
      regroup: '#283320', onRegroup: '#D9F99D', alert: '#6B240C', onAlert: '#FFEDD5', alertEdge: '#EA580C', deaths: '#F87171',
      dialog: '#0A0D09', dialogSurface: '#131911', shape: 'cut', font: 'mono', pattern: 'none', mapSat: 1, mapBright: 1, mapInvert: false
    }
  ];
  const DEFAULT = 'crate';
  let tr = s => s;

  const state = {
    id: localStorage.getItem('lt_skin') || DEFAULT,
    dim: Number(localStorage.getItem('lt_mapdim')) || 0,
    alpha: Number(localStorage.getItem('lt_panelalpha')) || 1
  };
  const current = () => all.find(s => s.id === state.id) || all[0];

  function apply() {
    const s = current();
    const root = document.documentElement.style;
    const vars = {
      '--bg': s.bg, '--surface': s.surface, '--olive': s.olive, '--olive-light': s.oliveLight, '--bronze': s.edge,
      '--bronze-dark': s.line, '--sand': s.text, '--muted': s.muted, '--green': s.green, '--red': s.red, '--amber': s.amber,
      '--on-olive': s.onOlive, '--hit-idle': s.hitIdle, '--on-hit-idle': s.onHitIdle, '--enemy': s.enemy, '--on-enemy': s.onEnemy,
      '--objective': s.objective, '--on-objective': s.onObjective, '--regroup': s.regroup, '--on-regroup': s.onRegroup,
      '--alert': s.alert, '--on-alert': s.onAlert, '--alert-edge': s.alertEdge, '--deaths': s.deaths,
      '--title': s.edge === 'transparent' ? s.text : s.edge, '--dialog': s.dialog, '--dialog-surface': s.dialogSurface, '--panel-alpha': String(state.alpha)
    };
    for (const [k, v] of Object.entries(vars)) root.setProperty(k, v);
    const bright = s.mapBright * (1 - state.dim * 0.15);
    const parts = [];
    if (s.mapSat !== 1) parts.push(`saturate(${s.mapSat})`);
    if (s.mapInvert) parts.push('invert(1)');
    if (bright !== 1) parts.push(`brightness(${bright.toFixed(2)})`);
    root.setProperty('--tile-filter', parts.join(' ') || 'none');
    const b = document.body.dataset;
    b.skin = s.id; b.shape = s.shape; b.font = s.font; b.pattern = s.pattern;
    const meta = document.querySelector('meta[name="theme-color"]');
    if (meta) meta.content = s.dialog;
  }

  function save() {
    localStorage.setItem('lt_skin', state.id);
    localStorage.setItem('lt_mapdim', state.dim);
    localStorage.setItem('lt_panelalpha', state.alpha);
    apply();
    renderPicker();
  }

  function el(tag, cls, text) {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text !== undefined) n.textContent = text;
    return n;
  }

  function renderPicker() {
    const box = document.getElementById('skinPicker');
    if (!box) return;
    box.replaceChildren();
    box.append(el('div', 'sec-lbl', tr('SKIN')));
    const grid = el('div', 'skin-grid');
    for (const s of all) {
      const card = el('button', 'skin-card' + (s.id === state.id ? ' on' : ''));
      card.type = 'button';
      const prev = el('div', 'skin-prev');
      prev.dataset.shape = s.shape;
      prev.style.background = s.surface.startsWith('rgba(0,0,0') ? '#2A302B' : s.surface;
      const row = el('div', 'skin-row');
      for (const [bg, fg, t] of [[s.olive, s.onOlive, 'KILL'], [s.enemy, s.onEnemy, 'ENEMY']]) {
        const b = el('span', '', t); b.style.background = bg; b.style.color = fg; row.append(b);
      }
      const sos = el('span', 'skin-sos', 'SOS'); sos.style.background = s.red;
      prev.append(row, sos);
      card.append(prev, el('div', 'skin-name', (s.id === state.id ? '✓ ' : '') + tr(s.name)));
      card.onclick = () => { state.id = s.id; save(); };
      grid.append(card);
    }
    box.append(grid);
    const option = (label, on, fn) => { const b = el('button', 'chip' + (on ? ' sel' : ''), label); b.type = 'button'; b.onclick = fn; return b; };
    box.append(el('div', 'sec-lbl', tr('MAP DARKNESS')));
    const dim = el('div', 'sp-row');
    [tr('OFF'), tr('LOW'), tr('MEDIUM'), tr('HIGH')].forEach((t, i) => dim.append(option(t, state.dim === i, () => { state.dim = i; save(); })));
    box.append(dim, el('div', 'sec-lbl', tr('PANEL OPACITY')));
    const op = el('div', 'sp-row');
    [[1, '100%'], [0.85, '85%'], [0.7, '70%']].forEach(([a, t]) => op.append(option(t, Math.abs(state.alpha - a) < 0.01, () => { state.alpha = a; save(); })));
    box.append(op, el('div', 'skin-note', tr('Map markings always keep their bright colours.')));
  }

  apply();
  return { init(translate) { tr = translate; apply(); renderPicker(); }, all, apply };
})();

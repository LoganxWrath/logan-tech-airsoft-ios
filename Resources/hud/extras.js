// Organiser, this game's numbers, replay and the field map shared with the room.
// Loaded after the main script and uses its globals (cfg, selfState, roomData, tr, fbPut, fbFetch, map).
(() => {
  Object.assign(I18N, {
    'ORGANISER': ['ORGANIZADOR', 'ORGANISATOR', 'ORGANISATEUR'],
    'ROOM %s': ['SALA %s', 'KAMER %s', 'SALON %s'],
    'No game running': ['Nenhum jogo a decorrer', 'Geen spel bezig', 'Aucune partie en cours'],
    'START A GAME': ['COMEÇAR UM JOGO', 'EEN SPEL STARTEN', 'LANCER UNE PARTIE'],
    'MESSAGE TO EVERYBODY': ['MENSAGEM PARA TODOS', 'BERICHT AAN IEDEREEN', 'MESSAGE À TOUS'],
    'CEASE FIRE': ['CESSAR FOGO', 'STAAKT HET VUREN', 'CESSEZ LE FEU'],
    'GAME ON': ['JOGO A DECORRER', 'SPEL BEGINT', 'PARTIE EN COURS'],
    'BACK TO BASE': ['VOLTAR À BASE', 'TERUG NAAR BASIS', 'RETOUR À LA BASE'],
    'END GAME': ['ACABAR O JOGO', 'SPEL BEËINDIGEN', 'TERMINER LA PARTIE'],
    'TAP AGAIN TO END': ['TOCA OUTRA VEZ PARA ACABAR', 'NOG EENS TIKKEN OM TE STOPPEN', 'TOUCHE ENCORE POUR TERMINER'],
    'GAME OVER': ['FIM DO JOGO', 'SPEL AFGELOPEN', 'PARTIE TERMINÉE'],
    'PLAYERS %s • ALIVE %s': ['JOGADORES %s • VIVOS %s', 'SPELERS %s • IN SPEL %s', 'JOUEURS %s • EN JEU %s'],
    'THIS GAME': ['ESTE JOGO', 'DIT SPEL', 'CETTE PARTIE'],
    'DISTANCE': ['DISTÂNCIA', 'AFSTAND', 'DISTANCE'],
    'TIME ALIVE': ['TEMPO VIVO', 'TIJD IN SPEL', 'TEMPS EN VIE'],
    '📤 SHARE CARD': ['📤 PARTILHAR CARTÃO', '📤 KAART DELEN', '📤 PARTAGER LA CARTE'],
    '▶ GAME REPLAY': ['▶ REPETIÇÃO DO JOGO', '▶ SPEL TERUGKIJKEN', '▶ REVOIR LA PARTIE'],
    'Nothing recorded yet. Keep the app open during the game.': ['Ainda não há nada gravado. Deixa a app aberta durante o jogo.', 'Nog niets opgenomen. Houd de app open tijdens het spel.', "Rien d'enregistré. Garde l'appli ouverte pendant la partie."],
    '📥 GET TEAM MAP': ['📥 RECEBER MAPA DA EQUIPA', '📥 TEAMKAART OPHALEN', "📥 RECEVOIR LA CARTE D'ÉQUIPE"],
    '📤 SHARE WITH ROOM': ['📤 ENVIAR À SALA', '📤 DELEN MET DE KAMER', '📤 PARTAGER AVEC LA SALLE'],
    '🗺 Team map received': ['🗺 Mapa da equipa recebido', '🗺 Teamkaart ontvangen', "🗺 Carte d'équipe reçue"],
    'No team map in this room': ['Não há mapa nesta sala', 'Geen teamkaart in deze kamer', "Pas de carte d'équipe dans cette salle"],
    '🗺 New team map: MAP → FIELD MAP → GET TEAM MAP': ['🗺 Mapa novo: MAPA → MAPA DO CAMPO → RECEBER', '🗺 Nieuwe teamkaart: KAART → VELDKAART → OPHALEN', '🗺 Nouvelle carte : CARTE → TERRAIN → RECEVOIR'],
    '🗺 Map sent to the room': ['🗺 Mapa enviado à sala', '🗺 Kaart naar de kamer gestuurd', '🗺 Carte envoyée à la salle'],
    'Could not send the map: check the network': ['Não foi possível enviar o mapa: vê a rede', 'Kaart niet verstuurd: controleer het netwerk', 'Carte non envoyée : vérifie le réseau'],
  });

  const node = (tag, css, text) => {
    const n = document.createElement(tag);
    if (css) n.style.cssText = css;
    if (text !== undefined) n.textContent = text;
    return n;
  };
  const btn = (label, onClick, color) => {
    const b = node('button', 'flex:1;min-height:40px;', label);
    b.className = 'chip';
    if (color) { b.style.color = color; b.style.borderColor = color; }
    b.onclick = onClick;
    return b;
  };
  const row = (...items) => { const r = node('div', 'display:flex;gap:6px;'); r.append(...items); return r; };
  const label = (text, color = '#8C9484', size = 11) => node('div', `color:${color};font-size:${size}px;font-weight:900;`, text);
  const store = {
    get(key, fallback) { try { return JSON.parse(localStorage.getItem(key)) ?? fallback; } catch { return fallback; } },
    set(key, value) { try { localStorage.setItem(key, JSON.stringify(value)); } catch { } }
  };
  const SIX_HOURS = 6 * 3600000;

  // ---------------------------------------------------------------- this game: numbers and recording
  let stats = store.get('xt_stats', null);
  if (!stats || Date.now() - stats.at > SIX_HOURS) stats = { meters: 0, aliveMs: 0, at: Date.now() };
  let track = store.get('xt_replay', []);
  if (track.length && Date.now() - track[track.length - 1][0] > SIX_HOURS) track = [];
  let last = null;

  setInterval(() => {
    if (!hasFix(selfState)) return;
    const acc = selfState.accuracyMeters || 5;
    if (acc <= 20) {
      if (!last) last = { lat: selfState.lat, lng: selfState.lng };
      const step = distMeters(last.lat, last.lng, selfState.lat, selfState.lng);
      if (step >= Math.max(4, acc / 2)) {
        if (step < 120) stats.meters += step;
        last = { lat: selfState.lat, lng: selfState.lng };
      }
    }
    if (selfState.status !== 'HIT') stats.aliveMs += 5000;
    stats.at = Date.now();
    store.set('xt_stats', stats);
  }, 5000);

  setInterval(() => {
    const now = Date.now();
    Object.values(roomData.players || {}).forEach(p => {
      if (!hasFix(p) || now - (p.lastUpdatedMs || 0) > 60000) return;
      track.push([now, p.id, String(p.callsign || '?'), +p.lat.toFixed(6), +p.lng.toFixed(6)]);
    });
    if (track.length > 6000) track = track.slice(-6000);
    store.set('xt_replay', track);
  }, 10000);

  const distanceText = () => stats.meters >= 1000 ? `${(stats.meters / 1000).toFixed(2)} km` : `${Math.round(stats.meters)} m`;
  const aliveText = () => `${Math.floor(stats.aliveMs / 60000)} min`;

  function shareCard() {
    const c = node('canvas');
    c.width = c.height = 1080;
    const g = c.getContext('2d');
    g.fillStyle = '#0A0D09';
    g.fillRect(0, 0, 1080, 1080);
    g.strokeStyle = '#C8844A';
    g.lineWidth = 8;
    g.strokeRect(30, 30, 1020, 1020);
    g.textAlign = 'center';
    const write = (text, y, size, color) => { g.fillStyle = color; g.font = `bold ${size}px monospace`; g.fillText(text, 540, y); };
    write('LOGAN TECH AIRSOFT', 130, 56, '#C8844A');
    write(cfg.callsign, 260, 96, '#E2D5B5');
    write(`${cfg.roomCode} · ${new Date().toLocaleDateString()}`, 325, 36, '#8C9484');
    [[tr('DISTANCE'), distanceText()], [tr('TIME ALIVE'), aliveText()], ['K / D', `${selfState.kills} / ${selfState.deaths}`]]
      .forEach(([name, value], i) => { write(name, 460 + i * 180, 40, '#8C9484'); write(value, 545 + i * 180, 76, '#22c55e'); });
    c.toBlob(async blob => {
      const file = new File([blob], 'game.png', { type: 'image/png' });
      try { await navigator.share({ files: [file] }); } catch { }
    }, 'image/png');
  }

  function renderStatsBox() {
    let box = document.getElementById('gameStatsBox');
    if (!box) {
      box = node('div', 'display:flex;flex-direction:column;gap:6px;margin-top:8px;');
      box.id = 'gameStatsBox';
      document.getElementById('tab-stats').append(box);
    }
    box.replaceChildren(
      label(tr('THIS GAME'), '#C8844A'),
      label(`${tr('DISTANCE')}: ${distanceText()}  •  ${tr('TIME ALIVE')}: ${aliveText()}`, '#E2D5B5', 12),
      row(btn(tr('📤 SHARE CARD'), shareCard), btn(tr('▶ GAME REPLAY'), openReplay))
    );
  }
  setInterval(() => { if (document.getElementById('tab-stats').offsetParent) renderStatsBox(); }, 2000);

  // ---------------------------------------------------------------- replay on the map
  const COLORS = ['#22c55e', '#38bdf8', '#facc15', '#f472b6', '#fb923c', '#a78bfa', '#2dd4bf', '#ffffff'];
  function openReplay() {
    closeModal();
    if (!track.length) return showToast(tr('Nothing recorded yet. Keep the app open during the game.'));
    const layer = L.layerGroup().addTo(map);
    const start = track[0][0], end = track[track.length - 1][0];
    const byPlayer = new Map();
    track.forEach(s => { if (!byPlayer.has(s[1])) byPlayer.set(s[1], []); byPlayer.get(s[1]).push(s); });
    const events = [...Object.values(roomData.kills || {}).map(e => [e, '#84cc16']), ...Object.values(roomData.deaths || {}).map(e => [e, '#dc2626'])]
      .filter(([e]) => e.timestampMs >= start && e.timestampMs <= end + 10000 && (e.lat || e.lng));

    const bar = node('div', 'position:fixed;left:8px;right:8px;bottom:calc(env(safe-area-inset-bottom) + 8px);z-index:9600;background:#111610;border:1.4px solid #C8844A;border-radius:8px;padding:10px;display:flex;flex-direction:column;gap:6px;font-family:monospace;');
    const slider = node('input', 'width:100%;');
    slider.type = 'range';
    slider.min = 0;
    slider.max = 1000;
    slider.value = 1000;
    const clock = label('', '#E2D5B5', 14);
    let timer = null;

    function draw() {
      const until = start + (end - start) * slider.value / 1000;
      layer.clearLayers();
      [...byPlayer.values()].forEach((samples, i) => {
        const seen = samples.filter(s => s[0] <= until);
        if (!seen.length) return;
        const color = COLORS[i % COLORS.length];
        const points = seen.map(s => [s[3], s[4]]);
        L.polyline(points, { color, weight: 3 }).addTo(layer);
        L.circleMarker(points[points.length - 1], { radius: 6, color, fillOpacity: 1 })
          .bindTooltip(esc(seen[seen.length - 1][2]), { permanent: true, direction: 'right' }).addTo(layer);
      });
      events.forEach(([e, color]) => { if (e.timestampMs <= until) L.circleMarker([e.lat, e.lng], { radius: 5, color }).addTo(layer); });
      clock.textContent = new Date(until).toLocaleTimeString();
    }
    const stop = () => { clearInterval(timer); timer = null; play.textContent = '▶'; };
    const play = btn('▶', () => {
      if (timer) return stop();
      if (+slider.value >= 1000) slider.value = 0;
      play.textContent = '⏸';
      // The whole game plays in about one minute.
      timer = setInterval(() => {
        slider.value = Math.min(1000, +slider.value + 2);
        draw();
        if (+slider.value >= 1000) stop();
      }, 120);
    });
    slider.oninput = () => { stop(); draw(); };
    bar.append(slider, row(play, clock, btn(tr('CLOSE'), () => { stop(); layer.remove(); bar.remove(); })));
    document.body.append(bar);
    map.fitBounds(track.map(s => [s[3], s[4]]), { padding: [40, 40], maxZoom: 19 });
    draw();
  }

  // ---------------------------------------------------------------- organiser
  function signal(endsAt, text) {
    roomData.meta = { matchEndsAtMs: endsAt, radioText: text, radioAuthor: selfState.callsign, radioAtMs: Date.now() };
    fbPut('meta', roomData.meta);
    showToast(`📻 ${tr(text)}`);
  }

  function openOrganiser() {
    closeMenus();
    const back = node('div', 'position:fixed;inset:0;z-index:9500;background:rgba(0,0,0,0.65);display:flex;align-items:center;justify-content:center;padding:14px;');
    const box = node('div', 'background:#111610;border:1.4px solid #C8844A;border-radius:8px;padding:14px;width:100%;max-width:400px;max-height:90vh;overflow:auto;display:flex;flex-direction:column;gap:8px;font-family:monospace;');
    let confirmEnd = false;
    const clock = label('', '#22c55e', 18);
    const list = node('div', 'display:flex;flex-direction:column;gap:3px;');
    const end = btn(tr('END GAME'), () => {
      if (confirmEnd) signal(0, 'GAME OVER');
      confirmEnd = !confirmEnd;
      end.textContent = tr(confirmEnd ? 'TAP AGAIN TO END' : 'END GAME');
    }, '#f87171');
    const tick = () => {
      const left = Math.max(0, Math.floor(((roomData.meta.matchEndsAtMs || 0) - Date.now()) / 1000));
      clock.textContent = left ? `⏱ ${String(Math.floor(left / 60)).padStart(2, '0')}:${String(left % 60).padStart(2, '0')}` : tr('No game running');
      const players = Object.values(roomData.players || {});
      list.replaceChildren(label(tr('PLAYERS %s • ALIVE %s', players.length, players.filter(p => p.status !== 'HIT').length), '#C8844A', 12),
        ...players.sort((a, b) => String(a.team).localeCompare(String(b.team))).map(p =>
          label(`${p.team} • ${p.callsign} • ${tr(p.status)} • K:${p.kills || 0} D:${p.deaths || 0}`, p.status === 'HIT' ? '#f87171' : '#E2D5B5')));
    };
    const timer = setInterval(tick, 1000);
    const close = () => { clearInterval(timer); back.remove(); };
    back.onclick = e => { if (e.target === back) close(); };
    const keep = () => roomData.meta.matchEndsAtMs || 0;
    box.append(
      label(tr('ORGANISER'), '#C8844A', 15), label(tr('ROOM %s', cfg.roomCode), '#E2D5B5', 13), clock,
      label(tr('START A GAME')),
      row(...[15, 30, 45, 60].map(m => btn(`${m}m`, () => signal(Date.now() + m * 60000, 'GAME ON'), '#84cc16'))),
      label(tr('MESSAGE TO EVERYBODY')),
      row(btn(tr('CEASE FIRE'), () => signal(keep(), 'CEASE FIRE'), '#f87171'), btn(tr('GAME ON'), () => signal(keep(), 'GAME ON'), '#84cc16')),
      row(btn(tr('BACK TO BASE'), () => signal(keep(), 'BACK TO BASE'))),
      row(end), list, row(btn(tr('CLOSE'), close))
    );
    back.append(box);
    document.body.append(back);
    tick();
  }

  const organiserButton = node('button', '', tr('ORGANISER'));
  organiserButton.className = 'chip';
  organiserButton.onclick = openOrganiser;
  document.getElementById('menu-game').append(organiserButton);

  // ---------------------------------------------------------------- field map shared with the room
  const mapRoom = () => cfg.roomCode + '~m';
  async function read(path) {
    try {
      const res = await fbFetch(`${cfg.fbUrl}/rooms/${mapRoom()}/${path}.json`);
      return res.ok ? await res.json() : null;
    } catch { return null; }
  }
  const stampKey = () => 'xt_map_' + cfg.roomCode;

  async function fetchTeamMap(stamp) {
    const shared = await read('data');
    if (shared && await FieldMap.importShare(shared)) {
      store.set(stampKey(), stamp || Date.now());
      showToast(tr('🗺 Team map received'));
    } else showToast(tr('No team map in this room'));
  }

  FieldMap.share = {
    async send() {
      const at = Date.now();
      const body = await FieldMap.exportShare(cfg.callsign, at);
      if (!body) return;
      await fbPut('lines', JSON.parse(body.map), mapRoom());
      if (await fbPut('data', body, mapRoom()) && await fbPut('at', at, mapRoom())) {
        store.set(stampKey(), at);
        showToast(tr('🗺 Map sent to the room'));
      } else showToast(tr('Could not send the map: check the network'));
    },
    fetch: async () => fetchTeamMap(await read('at'))
  };

  let told = 0;
  async function checkTeamMap() {
    const stamp = await read('at');
    if (!stamp || stamp <= store.get(stampKey(), 0)) return;
    if (!FieldMap.hasMap()) return fetchTeamMap(stamp);
    if (stamp !== told) { told = stamp; showToast(tr('🗺 New team map: MAP → FIELD MAP → GET TEAM MAP')); }
  }
  setTimeout(checkTeamMap, 5000);
  setInterval(checkTeamMap, 60000);
})();

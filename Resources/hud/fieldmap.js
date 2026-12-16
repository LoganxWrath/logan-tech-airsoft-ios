// Organiser field maps: a picture laid over the satellite map, plus the named points and
// outlines from KML / KMZ / GPX files. Everything stays on this device (IndexedDB), nothing is
// uploaded. The maths mirrors shared/.../FieldMap.kt.
const FieldMap = (() => {
  const R = 6378137;
  const MAX_SIDE = 2560;
  const MAX_FILE = 40 * 1024 * 1024;

  let map, tr, toast, myPosition;
  let data = null;       // { corners, points, lines, opacity, visible }
  let image = null;      // HTMLImageElement
  let imageBlob = null;
  let imageLayer = null;
  let shapes = null;
  let align = null;      // { first, x, y, onGround }

  // ---------------------------------------------------------------- maths
  const mercX = lng => R * lng * Math.PI / 180;
  const mercY = lat => R * Math.log(Math.tan(Math.PI / 4 + lat * Math.PI / 360));
  const unmerc = (x, y) => ({ lat: (2 * Math.atan(Math.exp(y / R)) - Math.PI / 2) * 180 / Math.PI, lng: x / R * 180 / Math.PI });

  function cornersFromTwoPoints(w, h, a, b) {
    if (w <= 0 || h <= 0) return null;
    const px = b.x - a.x, py = -(b.y - a.y);
    const gx = mercX(b.lng) - mercX(a.lng), gy = mercY(b.lat) - mercY(a.lat);
    const imageDist = Math.hypot(px, py);
    if (imageDist < 0.05 * Math.hypot(w, h)) return null;
    if (Math.hypot(gx, gy) * Math.cos(a.lat * Math.PI / 180) < 10) return null;
    const d = imageDist * imageDist;
    const sr = (gx * px + gy * py) / d, si = (gy * px - gx * py) / d;
    const place = (x, y) => {
      const dx = x - a.x, dy = -(y - a.y);
      return unmerc(mercX(a.lng) + sr * dx - si * dy, mercY(a.lat) + si * dx + sr * dy);
    };
    return { topLeft: place(0, 0), topRight: place(w, 0), bottomLeft: place(0, h) };
  }

  function cornersFromBox(box) {
    const cx = (mercX(box.west) + mercX(box.east)) / 2;
    const cy = (mercY(box.south) + mercY(box.north)) / 2;
    const rot = box.rotation * Math.PI / 180;
    const turn = (lat, lng) => {
      const dx = mercX(lng) - cx, dy = mercY(lat) - cy;
      return unmerc(cx + dx * Math.cos(rot) - dy * Math.sin(rot), cy + dx * Math.sin(rot) + dy * Math.cos(rot));
    };
    return { topLeft: turn(box.north, box.west), topRight: turn(box.north, box.east), bottomLeft: turn(box.south, box.west) };
  }

  // ---------------------------------------------------------------- KML / GPX
  const isCoord = (lat, lng) => Number.isFinite(lat) && Number.isFinite(lng) && Math.abs(lat) <= 85 && Math.abs(lng) <= 180;

  function parseMapXml(text) {
    if (/<!DOCTYPE|<!ENTITY/i.test(text)) return null;
    const doc = new DOMParser().parseFromString(text.replace(/^﻿/, '').trim(), 'application/xml');
    if (doc.getElementsByTagName('parsererror').length) return null;
    const all = (el, tag) => Array.from(el.getElementsByTagName(tag));
    const text1 = (el, tag) => (all(el, tag)[0]?.textContent || '').trim();
    const coords = raw => raw.split(/\s+/).slice(0, 5000).map(c => {
      const [lng, lat] = c.split(',').map(parseFloat);
      return isCoord(lat, lng) ? { lat, lng } : null;
    }).filter(Boolean);
    const points = [], lines = [];
    const addPoint = (name, p) => { if (p && points.length < 500) points.push({ name: name.slice(0, 40), lat: p.lat, lng: p.lng }); };
    const addLine = (name, pts, closed) => { if (pts.length >= 2 && lines.length < 200) lines.push({ name, points: pts, closed }); };

    for (const mark of all(doc, 'Placemark')) {
      const name = text1(mark, 'name');
      all(mark, 'Point').forEach(e => addPoint(name, coords(text1(e, 'coordinates'))[0]));
      all(mark, 'LineString').forEach(e => addLine(name, coords(text1(e, 'coordinates')), false));
      all(mark, 'LinearRing').forEach(e => addLine(name, coords(text1(e, 'coordinates')), true));
    }
    let overlay = null;
    const ground = all(doc, 'GroundOverlay')[0];
    if (ground) {
      const icon = all(ground, 'Icon')[0];
      const box = {
        href: icon ? text1(icon, 'href') : '',
        north: parseFloat(text1(ground, 'north')), south: parseFloat(text1(ground, 'south')),
        east: parseFloat(text1(ground, 'east')), west: parseFloat(text1(ground, 'west')),
        rotation: parseFloat(text1(ground, 'rotation')) || 0
      };
      if (box.href && isCoord(box.north, box.west) && isCoord(box.south, box.east) && box.north > box.south) overlay = box;
    }
    const gpx = el => {
      const lat = parseFloat(el.getAttribute('lat')), lng = parseFloat(el.getAttribute('lon'));
      return isCoord(lat, lng) ? { lat, lng } : null;
    };
    all(doc, 'wpt').forEach(e => addPoint(text1(e, 'name'), gpx(e)));
    all(doc, 'trkseg').forEach(s => addLine('', all(s, 'trkpt').slice(0, 5000).map(gpx).filter(Boolean), false));
    all(doc, 'rte').forEach(r => addLine(text1(r, 'name'), all(r, 'rtept').slice(0, 5000).map(gpx).filter(Boolean), false));

    if (!points.length && !lines.length && !overlay) return null;
    return { points, lines, overlay };
  }

  // ---------------------------------------------------------------- KMZ (a zip file)
  async function unzip(buffer) {
    const view = new DataView(buffer);
    let end = -1;
    for (let i = buffer.byteLength - 22; i >= 0 && i > buffer.byteLength - 70000; i--) {
      if (view.getUint32(i, true) === 0x06054b50) { end = i; break; }
    }
    if (end < 0) throw new Error('not a zip');
    const count = Math.min(view.getUint16(end + 10, true), 200);
    let at = view.getUint32(end + 16, true);
    const entries = new Map();
    let total = 0;
    for (let i = 0; i < count; i++) {
      const method = view.getUint16(at + 10, true);
      const size = view.getUint32(at + 20, true);
      const nameLen = view.getUint16(at + 28, true);
      const skip = view.getUint16(at + 30, true) + view.getUint16(at + 32, true);
      const local = view.getUint32(at + 42, true);
      const name = new TextDecoder().decode(new Uint8Array(buffer, at + 46, nameLen));
      at += 46 + nameLen + skip;
      if (name.endsWith('/') || (method !== 0 && method !== 8)) continue;
      const start = local + 30 + view.getUint16(local + 26, true) + view.getUint16(local + 28, true);
      let bytes = new Uint8Array(buffer, start, size);
      if (method === 8) {
        const stream = new Blob([bytes]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
        bytes = new Uint8Array(await new Response(stream).arrayBuffer());
      }
      total += bytes.length;
      if (total > MAX_FILE * 2) throw new Error('too large');
      entries.set(name, bytes);
    }
    return entries;
  }

  // ---------------------------------------------------------------- storage
  function db() {
    return new Promise((ok, fail) => {
      const open = indexedDB.open('lt_fieldmap', 1);
      open.onupgradeneeded = () => open.result.createObjectStore('kv');
      open.onsuccess = () => ok(open.result);
      open.onerror = () => fail(open.error);
    });
  }
  async function save() {
    try {
      const store = (await db()).transaction('kv', 'readwrite').objectStore('kv');
      if (data) store.put({ data, imageBlob }, 'map');
      else store.delete('map');
    } catch (e) { /* private browsing: the map lasts until the page closes */ }
  }
  async function restore() {
    try {
      const store = (await db()).transaction('kv').objectStore('kv');
      const saved = await new Promise(ok => { const q = store.get('map'); q.onsuccess = () => ok(q.result); q.onerror = () => ok(null); });
      if (!saved) return;
      data = saved.data;
      imageBlob = saved.imageBlob || null;
      if (imageBlob) image = await loadImage(imageBlob);
      draw();
    } catch (e) { /* nothing saved */ }
  }

  function loadImage(blob) {
    return new Promise((ok, fail) => {
      const img = new Image();
      img.onload = () => ok(img);
      img.onerror = () => fail(new Error('bad image'));
      img.src = URL.createObjectURL(blob);
    });
  }
  async function shrink(blob) {
    const img = await loadImage(blob);
    const longest = Math.max(img.naturalWidth, img.naturalHeight);
    if (longest <= MAX_SIDE) return { img, blob };
    const s = MAX_SIDE / longest;
    const canvas = document.createElement('canvas');
    canvas.width = Math.round(img.naturalWidth * s);
    canvas.height = Math.round(img.naturalHeight * s);
    canvas.getContext('2d').drawImage(img, 0, 0, canvas.width, canvas.height);
    const small = await new Promise(ok => canvas.toBlob(ok, 'image/jpeg', 0.9));
    return { img: await loadImage(small), blob: small };
  }

  // ---------------------------------------------------------------- import
  async function importFile(file) {
    try {
      if (file.size > MAX_FILE) throw new Error('too large');
      const head = new Uint8Array(await file.slice(0, 64).arrayBuffer());
      const start = new TextDecoder().decode(head);
      if (start.startsWith('%PDF')) { toast(tr('PDF not supported here: take a screenshot of it and import the picture')); return; }
      if (start.startsWith('PK')) {
        const entries = await unzip(await file.arrayBuffer());
        const kml = [...entries.keys()].filter(n => /\.kml$/i.test(n)).sort((a, b) => a.length - b.length)[0];
        if (!kml) throw new Error('no kml');
        const folder = kml.includes('/') ? kml.slice(0, kml.lastIndexOf('/') + 1) : '';
        await applyXml(new TextDecoder().decode(entries.get(kml)), href => {
          const name = href.replace(/^\.\//, '');
          return entries.get(name) || entries.get(folder + name);
        });
        return;
      }
      if (start.replace(/^﻿/, '').trimStart().startsWith('<')) { await applyXml(await file.text(), () => null); return; }

      const picture = await shrink(file);
      image = picture.img;
      imageBlob = picture.blob;
      data = { corners: null, points: data?.points || [], lines: data?.lines || [], opacity: data?.opacity || 0.8, visible: true };
      await save();
      draw();
      startAlign();
    } catch (e) {
      toast(tr('Could not read that file'));
    }
  }

  async function applyXml(text, findImage) {
    const parsed = parseMapXml(text);
    if (!parsed) throw new Error('nothing to show');
    const bytes = parsed.overlay ? findImage(parsed.overlay.href) : null;
    if (bytes) {
      const picture = await shrink(new Blob([bytes]));
      image = picture.img;
      imageBlob = picture.blob;
      data = { corners: cornersFromBox(parsed.overlay), points: parsed.points, lines: parsed.lines, opacity: data?.opacity || 0.8, visible: true };
      toast(tr('Map placed'));
    } else {
      if (!parsed.points.length && !parsed.lines.length) throw new Error('nothing to show');
      data = { corners: data?.corners || null, points: parsed.points, lines: parsed.lines, opacity: data?.opacity || 0.8, visible: true };
      toast(tr('Points added to the map'));
    }
    await save();
    draw();
    goTo();
  }

  // ---------------------------------------------------------------- drawing
  const ImageLayer = () => new (L.Layer.extend({
    onAdd(m) {
      this._img = document.createElement('img');
      this._img.src = image.src;
      this._img.alt = '';
      this._img.style.cssText = 'position:absolute;left:0;top:0;transform-origin:0 0;max-width:none;pointer-events:none;';
      this._img.className = 'leaflet-zoom-hide';
      this._img.style.opacity = data.opacity;
      m.getPane('fieldPane').appendChild(this._img);
      m.on('zoomend viewreset moveend', this._place, this);
      this._place();
    },
    onRemove(m) {
      this._img.remove();
      m.off('zoomend viewreset moveend', this._place, this);
    },
    _place() {
      const at = c => this._map.latLngToLayerPoint([c.lat, c.lng]);
      const p0 = at(data.corners.topLeft), p1 = at(data.corners.topRight), p2 = at(data.corners.bottomLeft);
      const w = image.naturalWidth, h = image.naturalHeight;
      this._img.style.width = w + 'px';
      this._img.style.height = h + 'px';
      this._img.style.transform =
        `matrix(${(p1.x - p0.x) / w},${(p1.y - p0.y) / w},${(p2.x - p0.x) / h},${(p2.y - p0.y) / h},${p0.x},${p0.y})`;
    }
  }))();

  function draw() {
    if (imageLayer) { imageLayer.remove(); imageLayer = null; }
    shapes.clearLayers();
    if (!data || !data.visible) return;
    // While aligning, the picture is hidden so the satellite spot can be seen.
    if (image && data.corners && !align) { imageLayer = ImageLayer(); imageLayer.addTo(map); }
    for (const line of data.lines) {
      const pts = line.points.map(p => [p.lat, p.lng]);
      (line.closed ? L.polygon : L.polyline)(pts, { color: '#e879f9', weight: 3, fill: false, interactive: false }).addTo(shapes);
    }
    for (const p of data.points) {
      const dot = L.circleMarker([p.lat, p.lng], { radius: 7, color: '#fff', weight: 2, fillColor: '#c026d3', fillOpacity: 1, interactive: false }).addTo(shapes);
      if (p.name) {
        const label = document.createElement('span');
        label.textContent = p.name; // never as HTML: the name comes from a file
        dot.bindTooltip(label, { permanent: true, direction: 'bottom', className: 'field-label' });
      }
    }
  }

  function goTo() {
    if (!data) return;
    let spots = [];
    if (data.corners) {
      const c = data.corners;
      spots = [c.topLeft, c.topRight, c.bottomLeft, { lat: c.topRight.lat + c.bottomLeft.lat - c.topLeft.lat, lng: c.topRight.lng + c.bottomLeft.lng - c.topLeft.lng }];
    } else {
      spots = data.points.concat(data.lines.flatMap(l => l.points));
    }
    if (spots.length) map.fitBounds(spots.map(p => [p.lat, p.lng]), { maxZoom: 18 });
  }

  // ---------------------------------------------------------------- menu and alignment
  function el(tag, css, text) {
    const node = document.createElement(tag);
    if (css) node.style.cssText = css;
    if (text !== undefined) node.textContent = text;
    return node;
  }
  function button(label, onClick, color) {
    const b = el('button', color ? `color:${color}` : '', label);
    b.className = 'mil-btn';
    b.style.flex = 'none'; b.style.background = '#1a2116'; // .mil-btn stretches in rows; here they are stacked
    b.onclick = onClick;
    return b;
  }
  const close = id => document.getElementById(id)?.remove();

  function openMenu() {
    close('fieldMenu');
    const back = el('div', 'position:fixed;inset:0;z-index:9500;background:rgba(0,0,0,0.6);display:flex;align-items:center;justify-content:center;padding:14px;');
    back.id = 'fieldMenu';
    back.onclick = e => { if (e.target === back) close('fieldMenu'); };
    const box = el('div', 'background:#111610;border:1.4px solid #C8844A;border-radius:8px;padding:14px;width:100%;max-width:360px;max-height:100%;overflow:auto;display:flex;flex-direction:column;gap:8px;font-family:monospace;');
    box.append(
      el('div', 'color:#C8844A;font-weight:900;font-size:14px;', tr('🗺 FIELD MAP')),
      el('div', 'color:#8C9484;font-size:11px;', tr('Picture, KML, KMZ or GPX from the organiser. Kept on this device, works offline.'))
    );
    const file = el('input', 'display:none');
    file.type = 'file';
    file.onchange = () => { if (file.files[0]) { close('fieldMenu'); toast(tr('Reading map file...')); importFile(file.files[0]); } };
    box.append(file, button(tr('📂 IMPORT FILE'), () => file.click(), '#84cc16'));
    const share = window.FieldMap?.share || FieldMap.share;
    if (share) {
      box.append(button(tr('📥 GET TEAM MAP'), () => { close('fieldMenu'); share.fetch(); }, '#84cc16'));
      if (data) box.append(button(tr('📤 SHARE WITH ROOM'), () => { close('fieldMenu'); share.send(); }, '#84cc16'));
    }
    if (data) {
      if (image) {
        if (!data.corners) box.append(el('div', 'color:#DC2626;font-size:11px;', tr('Picture not placed yet.')));
        box.append(
          button(tr('📍 ALIGN (2 POINTS)'), () => { close('fieldMenu'); startAlign(); }),
          button(tr('OPACITY: %s', Math.round(data.opacity * 100) + '%'), () => {
            data.opacity = data.opacity > 0.9 ? 0.8 : data.opacity > 0.7 ? 0.55 : data.opacity > 0.45 ? 0.35 : 1;
            data.visible = true;
            save(); draw(); openMenu();
          })
        );
      }
      let sure = false;
      const remove = button(tr('🗑 DELETE MAP'), () => {
        if (!sure) { sure = true; remove.textContent = tr('TAP AGAIN TO DELETE'); return; }
        data = null; image = null; imageBlob = null; align = null;
        save(); draw(); banner(); close('fieldMenu');
      }, '#f87171');
      box.append(
        button(data.visible ? tr('HIDE MAP') : tr('SHOW MAP'), () => { data.visible = !data.visible; save(); draw(); openMenu(); }),
        button(tr('⌖ GO TO MAP'), () => { close('fieldMenu'); goTo(); }),
        remove
      );
    }
    box.append(button(tr('CLOSE'), () => close('fieldMenu'), '#8C9484'));
    back.append(box);
    document.body.append(back);
  }

  function startAlign() {
    align = { first: null, x: 0, y: 0, onGround: false };
    draw();
    banner();
    openPicker();
  }

  function cancelAlign() {
    align = null;
    close('fieldPicker');
    banner();
    draw();
  }

  // Full screen view of the picture: pinch or wheel to zoom, tap the spot, confirm.
  function openPicker() {
    close('fieldPicker');
    const step = align.first ? 2 : 1;
    const root = el('div', 'position:fixed;inset:0;z-index:9600;background:#0A0D09;display:flex;flex-direction:column;gap:8px;padding:calc(8px + env(safe-area-inset-top)) 8px calc(8px + env(safe-area-inset-bottom));font-family:monospace;');
    root.id = 'fieldPicker';
    const title = el('div', 'color:#E2D5B5;font-size:12px;font-weight:900;text-align:center;', tr('POINT %s/2: tap a spot you can also find on the satellite map. Pinch to zoom.', step));
    const stage = el('div', 'flex:1;position:relative;overflow:hidden;touch-action:none;');
    const pic = el('img', 'position:absolute;left:0;top:0;transform-origin:0 0;max-width:none;user-select:none;-webkit-user-drag:none;');
    pic.src = image.src;
    const cross = el('div', 'position:absolute;width:22px;height:22px;margin:-11px 0 0 -11px;border-radius:50%;background:#DC2626;border:3px solid #fff;box-shadow:0 0 0 2px #000;display:none;pointer-events:none;');
    stage.append(pic, cross);

    let zoom = 1, panX = 0, panY = 0, picked = null;
    const scale = () => Math.min(stage.clientWidth / image.naturalWidth, stage.clientHeight / image.naturalHeight) * zoom;
    const origin = () => ({
      x: (stage.clientWidth - image.naturalWidth * scale()) / 2 + panX,
      y: (stage.clientHeight - image.naturalHeight * scale()) / 2 + panY
    });
    const redraw = () => {
      const s = scale(), o = origin();
      pic.style.transform = `translate(${o.x}px,${o.y}px) scale(${s})`;
      if (picked) {
        cross.style.display = 'block';
        cross.style.left = (o.x + picked.x * s) + 'px';
        cross.style.top = (o.y + picked.y * s) + 'px';
      }
    };
    const zoomAt = (cx, cy, factor) => {
      const o = origin(), s = scale();
      const ax = (cx - o.x) / s, ay = (cy - o.y) / s;
      zoom = Math.min(12, Math.max(1, zoom * factor));
      const o2 = origin(), s2 = scale();
      panX += cx - (o2.x + ax * s2);
      panY += cy - (o2.y + ay * s2);
    };
    const fingers = new Map();
    let moved = 0;
    const local = e => { const r = stage.getBoundingClientRect(); return { x: e.clientX - r.left, y: e.clientY - r.top }; };
    stage.onpointerdown = e => {
      if (fingers.size === 0) moved = 0;
      fingers.set(e.pointerId, local(e));
      stage.setPointerCapture(e.pointerId);
    };
    stage.onpointermove = e => {
      const before = fingers.get(e.pointerId);
      if (!before) return;
      const now = local(e);
      const other = [...fingers].find(([id]) => id !== e.pointerId)?.[1];
      moved += Math.hypot(now.x - before.x, now.y - before.y);
      if (other) {
        const was = Math.hypot(before.x - other.x, before.y - other.y);
        const is = Math.hypot(now.x - other.x, now.y - other.y);
        if (was > 0) zoomAt((now.x + other.x) / 2, (now.y + other.y) / 2, is / was);
        panX += (now.x - before.x) / 2;
        panY += (now.y - before.y) / 2;
        moved += 100; // two fingers are never a tap
      } else {
        panX += now.x - before.x;
        panY += now.y - before.y;
      }
      fingers.set(e.pointerId, now);
      redraw();
    };
    stage.onpointerup = e => {
      const was = fingers.delete(e.pointerId);
      if (!was || fingers.size || moved > 10) return;
      const at = local(e), o = origin(), s = scale();
      const x = (at.x - o.x) / s, y = (at.y - o.y) / s;
      if (x >= 0 && y >= 0 && x <= image.naturalWidth && y <= image.naturalHeight) {
        picked = { x, y };
        ok.style.color = '#84cc16';
        redraw();
      }
    };
    stage.onpointercancel = e => fingers.delete(e.pointerId);
    stage.onwheel = e => { e.preventDefault(); const at = local(e); zoomAt(at.x, at.y, e.deltaY < 0 ? 1.2 : 1 / 1.2); redraw(); };

    const row = el('div', 'display:flex;gap:8px;');
    const cancel = button(tr('CANCEL'), cancelAlign, '#8C9484');
    const ok = button(tr('CONFIRM POINT'), () => {
      if (!picked) return;
      align = { ...align, x: picked.x, y: picked.y, onGround: true };
      close('fieldPicker');
      banner();
    }, '#8C9484');
    cancel.style.flex = ok.style.flex = '1';
    row.append(cancel, ok);
    root.append(title, stage, row);
    document.body.append(root);
    if (pic.complete) redraw(); else pic.onload = redraw;
    requestAnimationFrame(redraw);
  }

  function banner() {
    close('fieldBanner');
    if (!align || !align.onGround) return;
    const bar = el('div', 'position:fixed;left:8px;right:8px;top:var(--below-top,90px);z-index:8500;display:flex;flex-wrap:wrap;gap:6px;align-items:center;justify-content:center;background:rgba(59,7,100,0.95);border-radius:6px;padding:8px;font-family:monospace;');
    bar.id = 'fieldBanner';
    const gps = button(tr('USE MY GPS'), () => {
      const me = myPosition();
      if (me) ground(me.lat, me.lng);
      else toast(tr('No GPS position yet'));
    });
    const stop = button('✕', cancelAlign);
    gps.style.width = stop.style.width = 'auto';
    bar.append(el('span', 'color:#E2D5B5;font-size:11px;font-weight:900;', tr('🗺 %s/2: TAP THE SAME SPOT ON THE MAP', align.first ? 2 : 1)), gps, stop);
    document.body.append(bar);
  }

  // One ground spot chosen (tap or GPS) for the current picture point.
  function ground(lat, lng) {
    const anchor = { x: align.x, y: align.y, lat, lng };
    if (!align.first) {
      align = { first: anchor, x: 0, y: 0, onGround: false };
      banner();
      openPicker();
      return;
    }
    const corners = cornersFromTwoPoints(image.naturalWidth, image.naturalHeight, align.first, anchor);
    if (!corners) {
      toast(tr('Points too close. Pick two far apart.'));
      align = { first: align.first, x: 0, y: 0, onGround: false };
      banner();
      openPicker();
      return;
    }
    data.corners = corners;
    data.visible = true;
    align = null;
    banner();
    save();
    draw();
    toast(tr('Map placed'));
  }

  return {
    init(options) {
      ({ map, tr, toast, myPosition } = options);
      map.createPane('fieldPane').style.zIndex = 250; // over the tiles, under every marker
      shapes = L.layerGroup().addTo(map);
      restore();
    },
    openMenu,
    hasMap: () => !!data,
    /** The same format the Android app shares: the map as text plus the picture in base64. */
    async exportShare(by, at) {
      if (!data) return null;
      const body = { by, at, map: JSON.stringify({ name: 'map', ...data }) };
      if (imageBlob) {
        body.img = await new Promise(ok => {
          const reader = new FileReader();
          reader.onload = () => ok(String(reader.result).split(',')[1]);
          reader.readAsDataURL(imageBlob);
        });
      }
      return body;
    },
    async importShare(shared) {
      try {
        const next = JSON.parse(shared.map);
        delete next.name;
        let blob = null;
        let picture = null;
        if (shared.img) {
          blob = new Blob([Uint8Array.from(atob(shared.img), c => c.charCodeAt(0))]);
          picture = await loadImage(blob);
        }
        data = { points: [], lines: [], opacity: 0.8, ...next, corners: next.corners || null, visible: true };
        image = picture;
        imageBlob = blob;
        await save();
        draw();
        return true;
      } catch { return false; }
    },
    /** True while waiting for a tap on the map: other map gestures should stand aside. */
    picking: () => !!(align && align.onGround),
    tap: latlng => { if (align && align.onGround) ground(latlng.lat, latlng.lng); },
    // exposed for tests
    cornersFromTwoPoints, cornersFromBox, parseMapXml, importFile
  };
})();

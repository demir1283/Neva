  // ── Part 20: YouTube Music's API (InnerTube): requests, continuations, play queues. ──

  const plId = (id) => String(id || '').replace(/^VL/, '');

  async function editPlaylist(playlistId, actions) {
    const r = await api('browse/edit_playlist', { playlistId: plId(playlistId), actions });
    const status = r.status || '';
    if (status && status !== 'STATUS_SUCCEEDED') throw new Error(say('YouTube Music değişikliği kabul etmedi ({0})', 'YouTube Music did not accept the change ({0})', status));
    return r;
  }

  // ───────────────────────────── InnerTube ─────────────────────────────
  async function api(endpoint, body, query = '') {
    const cfg = window.ytcfg;
    const key = cfg.get('INNERTUBE_API_KEY');
    const headers = {
      'Content-Type': 'application/json',
      'X-Goog-AuthUser': String(cfg.get('SESSION_INDEX') ?? 0),
      'X-Origin': location.origin,
      'X-Youtube-Client-Name': String(cfg.get('INNERTUBE_CONTEXT_CLIENT_NAME') ?? 67),
      'X-Youtube-Client-Version': String(cfg.get('INNERTUBE_CLIENT_VERSION') || ''),
      Origin: location.origin,
      Referer: location.origin + '/',
    };
    const visitor = cfg.get('VISITOR_DATA');
    if (visitor) headers['X-Goog-Visitor-Id'] = visitor;
    const pageId = cfg.get('DELEGATED_SESSION_ID');
    if (pageId) headers['X-Goog-PageId'] = pageId;

    const url = `${location.origin}/youtubei/v1/${endpoint}?prettyPrint=false${key ? '&key=' + key : ''}${query}`;
    const out = await http(url, 'POST', headers,
      JSON.stringify(Object.assign({ context: cfg.get('INNERTUBE_CONTEXT') }, body || {})),
      cfg.get('LOGGED_IN') ? location.origin : '');
    if (out.status < 200 || out.status >= 300) {
      throw new Error(say('YouTube Music {0} hatası ({1})', 'YouTube Music error {0} ({1})', out.status, endpoint));
    }
    return JSON.parse(out.body);
  }

  const ctokenQuery = (t) => `&ctoken=${encodeURIComponent(t)}&continuation=${encodeURIComponent(t)}&type=next`;

  // ───────────────────────────── native queue ─────────────────────────────
  function matchBrace(s, start) {
    let depth = 0, inStr = false;
    for (let i = start; i < s.length; i++) {
      const c = s[i];
      if (inStr) {
        if (c === '\\') i++;
        else if (c === '"') inStr = false;
      } else if (c === '"') inStr = true;
      else if (c === '{') depth++;
      else if (c === '}') { depth--; if (depth === 0) return i; }
    }
    return -1;
  }

  // Every playable row of a watch queue: the version that plays and, for song/video
  // pairs, its counterpart (the app can then prefer the song over the music video).
  function panelRows(root) {
    const out = [];
    (function walk(n) {
      if (!n || typeof n !== 'object') return;
      if (Array.isArray(n)) { n.forEach(walk); return; }
      const w = n.playlistPanelVideoWrapperRenderer;
      const p = n.playlistPanelVideoRenderer || w?.primaryRenderer?.playlistPanelVideoRenderer;
      if (p) {
        if (p.videoId) {
          const alt = w?.counterpart?.[0]?.counterpartRenderer?.playlistPanelVideoRenderer;
          out.push({ p, alt: alt?.videoId ? alt : null });
        }
        return;
      }
      for (const k in n) { if (!SKIP.has(k)) walk(n[k]); }
    })(root);
    return out;
  }

  const rowsToEntries = (rows) => rows.map((x, i) => queueEntry(x.p, i, x.alt));

  const rowMatchesId = (x, vid) => !!vid && (x.p.videoId === vid || x.alt?.videoId === vid);
  const rowMatchesSetId = (x, setId) => !!setId && (x.p.playlistSetVideoId === setId || x.alt?.playlistSetVideoId === setId);

  function pickQueueCurrent(rows, w) {
    if (!rows.length) return -1;
    if (w.playlistSetVideoId) {
      const bySet = rows.findIndex((x) => rowMatchesSetId(x, w.playlistSetVideoId));
      if (bySet >= 0) return bySet;
    }
    if (w.videoId) {
      const selMatch = rows.findIndex((x) => (x.p.selected || x.alt?.selected) && rowMatchesId(x, w.videoId));
      if (selMatch >= 0) return selMatch;
      return rows.findIndex((x) => rowMatchesId(x, w.videoId));
    }
    const sel = rows.findIndex((x) => x.p.selected || x.alt?.selected);
    return sel >= 0 ? sel : 0;
  }

  // Radios and mixes YouTube Music builds on its own (not its editorial "RDCLAK" lists).
  const isRadio = (id) => /^RD/.test(id || '') && !/^RDCLAK/.test(id || '');

  function panelToken(root) {
    const p = findKey(root, 'playlistPanelRenderer') || findKey(root, 'playlistPanelContinuation');
    const c = p?.continuations?.[0];
    return c?.nextRadioContinuationData?.continuation || c?.nextContinuationData?.continuation || null;
  }

  function queueEntry(p, i, alt) {
    const runs = p.longBylineText?.runs || [];
    const seen = new Set();
    const we = p.navigationEndpoint?.watchEndpoint;
    return {
      videoType: we?.watchEndpointMusicSupportedConfigs?.watchEndpointMusicConfig?.musicVideoType || null,
      alt: alt ? [queueEntry(alt, i, null)] : null,
      index: i,
      title: text(p.title),
      subtitle: text(p.shortBylineText) || text(p.longBylineText),
      duration: text(p.lengthText),
      thumbnail: bestThumb(p.thumbnail, 120),
      art: bestThumb(p.thumbnail, 544),
      selected: !!p.selected,
      videoId: p.videoId,
      endpoint: JSON.stringify({ watchEndpoint: we || { videoId: p.videoId } }),
      artists: links(runs).filter((a) => !seen.has(a.id) && seen.add(a.id)),
      album: albumLink(runs),
      like: findKey(p.menu, 'likeStatus') || 'INDIFFERENT',
    };
  }

  // ───────────────────────────── YouTube (www) ─────────────────────────────

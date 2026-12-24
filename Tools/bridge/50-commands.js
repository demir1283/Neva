  // ── Part 50: the commands the app calls by name (E), and the script's entry point. ──

  // A page whose cards sit outside any shelf (some "see all" pages): them as one row. A
  // channel's videos page that YouTube Music sends empty: the channel's videos tab on
  // YouTube instead. `shape`: what the page held when nothing was found (for the log).
  async function looseSections(r, browseId, params) {
    const row = (items, continuation, shape) => ({ sections: [{ id: nextId('s'), title: '', strapline: null,
      layout: 'cards', items, more: null, continuation: continuation || null, top: null }], shape });
    const items = collectItems(r).filter((i) => i.browseId || i.videoId);
    if (items.length) return row(items, anyToken(r), 'loose cards');
    if (browseId.startsWith('UC') && params) {
      try {
        const y = await webApi('browse', { browseId, params: 'EgZ2aWRlb3PyBgQKAjoA' });
        const videos = ytItems(y).filter((v) => !v.mix).map((v) => v.item);
        if (videos.length) return row(videos, null, 'YouTube videos tab');
      } catch (e) { /* nothing more to try */ }
    }
    const keys = new Set();
    (function walk(n, d) {
      if (!n || typeof n !== 'object' || d > 12 || keys.size > 30) return;
      for (const k in n) { if (/Renderer$|ViewModel$/.test(k)) keys.add(k); walk(n[k], d + 1); }
    })(r, 0);
    return { sections: [], shape: [...keys].join(', ') || 'empty' };
  }

  // The first page of a library list: its items with a page, and the token for the rest.
  function libraryFirstPage(r) {
    const items = [];
    let token = null;
    for (const s of extractSections(r)) {
      items.push(...s.items);
      token = token || s.continuation;
    }
    return { items: items.filter((i) => i.browseId), continuation: token || sectionListToken(r) };
  }

  const E = {
    // Regular YouTube's home feed, with its "Müzik" filter when YouTube offers it.
    async ytHome() {
      let r = await webApi('browse', { browseId: 'FEwhat_to_watch' });
      let musicOnly = false;
      const token = ytChipToken(r, MUSIC_CHIP);
      if (token) {
        try { r = await webApi('browse', { continuation: token }); musicOnly = true; } catch (e) { /* unfiltered */ }
      }
      const items = ytItems(r);
      let next = ytNextToken(r);
      // Two more pages: the home page takes only a few rows' worth from it.
      for (let i = 0; i < 2 && next && items.length < 120; i++) {
        try {
          const c = await webApi('browse', { continuation: next });
          items.push(...ytItems(c));
          next = ytNextToken(c);
        } catch (e) { break; }
      }
      return { items: uniqueYt(items), musicOnly };
    },

    // Each channel's own square picture (its avatar on regular YouTube), by channel id.
    // YouTube Music's artist pages often carry only a wide banner, which crops badly.
    // Four at a time; once YouTube says there are too many requests (429), the rest are
    // left for later (`_busy`: how many): each one sent on only brought another refusal.
    async channelPhotos({ ids }) {
      const out = {};
      const errors = new Map();
      const waiting = (ids || []).slice(0, 30);
      let busy = false;
      const reader = async () => {
        while (waiting.length && !busy) {
          const id = waiting.shift();
          try {
            const r = await webApi('browse', { browseId: id });
            out[id] = channelAvatar(r);
          } catch (e) {
            if (e.status === 429) busy = true;
            // Left out (asked again later); why, for the log.
            errors.set(e.message, (errors.get(e.message) || 0) + 1);
          }
        }
      };
      await Promise.all([reader(), reader(), reader(), reader()]);
      if (busy) out._busy = String(waiting.length);
      if (errors.size) out._why = [...errors].map(([m, n]) => `${n}× ${m}`).join('; ');
      return out;
    },

    // Latest uploads of the channels this account follows, newest first (YouTube's
    // subscriptions feed): shows which followed artists put out something lately.
    async ytSubscriptions() {
      const r = await webApi('browse', { browseId: 'FEsubscriptions' });
      const items = ytItems(r);
      let next = ytNextToken(r);
      // More pages until the uploads are over a month old (two at most: the first ones
      // hold the last weeks for most accounts, and the home page waits for this).
      for (let i = 0; i < 2 && next; i++) {
        const last = items[items.length - 1];
        if (last && last.ageDays != null && last.ageDays > 31) break;
        try {
          const c = await webApi('browse', { continuation: next });
          items.push(...ytItems(c));
          next = ytNextToken(c);
        } catch (e) { break; }
      }
      const out = { items: uniqueYt(items), musicOnly: false };
      if (!out.items.length) {
        // Nothing read: the answer's shape (keys only) for the diagnostic log.
        const tabs = findKey(r, 'tabs');
        out.summary = 'anahtarlar: ' + Object.keys(r || {}).sort().join(',')
          + (tabs ? '; sekme ' + (Array.isArray(tabs) ? tabs.length : '?') : '')
          + (findKey(r, 'richGridRenderer') ? '; richGrid' : '')
          + (findKey(r, 'lockupViewModel') ? '; lockup' : '')
          + (findKey(r, 'videoRenderer') ? '; videoRenderer' : '');
      }
      return out;
    },

    // The bell's notifications, newest first, back to `days` days (the home page marks the
    // uploads they announce as unread). Only read: nothing is marked as seen or read.
    // `summary`: what came back (counts and field names, no content), for the diagnostic log.
    async ytNotifications({ days }) {
      const endpoint = 'notification/get_notification_menu';
      const request = { notificationsMenuRequestType: 'NOTIFICATIONS_MENU_REQUEST_TYPE_INBOX' };
      const items = [];
      const kinds = {};
      let fields = '';
      let pages = 0;
      const collect = (root) => {
        (function walk(n) {
          if (!n || typeof n !== 'object') return;
          if (Array.isArray(n)) { n.forEach(walk); return; }
          if (n.notificationRenderer) {
            const r = n.notificationRenderer;
            if (!fields) fields = Object.keys(r).sort().join(',');
            const it = fromNotification(r);
            kinds[it.kind] = (kinds[it.kind] || 0) + 1;
            items.push(it);
            return;
          }
          for (const k in n) { if (!SKIP.has(k)) walk(n[k]); }
        })(root);
        pages++;
      };
      const tokenOf = (r) => findKey(r, 'getNotificationMenuEndpoint')?.ctoken
        || findKey(findKey(r, 'continuationItemRenderer'), 'continuationCommand')?.token || null;
      let r = await webApi(endpoint, request);
      collect(r);
      let next = tokenOf(r);
      for (let i = 0; i < 5 && next; i++) {
        const last = items[items.length - 1];
        if (last && last.ageDays != null && last.ageDays > days) break;
        try {
          r = await webApi(endpoint, Object.assign({ ctoken: next }, request));
          collect(r);
          const after = tokenOf(r);
          next = after === next ? null : after;
        } catch (e) { break; }
      }
      const summary = `${items.length} bildirim, ${pages} sayfa, türler ${JSON.stringify(kinds)}, alanlar [${fields}]`;
      return { items: items.filter((x) => x.ageDays == null || x.ageDays <= days), summary };
    },

    // A video's channel and YouTube category (one request): tells music channels (artists,
    // labels, festivals) from the rest.
    // A mood or genre's pictures: the covers of the first three lists on its page (so they
    // are what YouTube Music shows there, in your region), square covers first.
    async categoryCovers({ browseId, params }) {
      const r = await api('browse', params ? { browseId, params } : { browseId });
      const items = collectItems(r).filter((i) => i.thumbnail);
      const square = items.filter((i) => !i.wide && (i.kind === 'playlist' || i.kind === 'album'));
      const pick = (square.length ? square : items).map((i) => i.thumbnail);
      return [...new Set(pick)].slice(0, 3);
    },

    // The day a release came out: its first song's publish date on YouTube ("2026-11-20").
    async releaseDate({ browseId }) {
      const first = collectItems(await api('browse', { browseId })).find((i) => i.videoId);
      if (!first) return null;
      const r = await webApi('player', { videoId: first.videoId });
      const m = r.microformat?.playerMicroformatRenderer || {};
      return m.publishDate || m.uploadDate || null;
    },

    async ytVideoInfo({ videoId }) {
      const r = await webApi('player', { videoId });
      const d = r.videoDetails || {};
      const m = r.microformat?.playerMicroformatRenderer || {};
      return {
        channelId: d.channelId || m.externalChannelId || null, channel: d.author || m.ownerChannelName || '',
        category: m.category || null, seconds: +(d.lengthSeconds || 0) || 0,
      };
    },

    // Regular YouTube search, videos only; `long`: over 20 minutes (sets, live recordings).
    // `token`: the next page of a search made before.
    async ytSearch({ query, long, token }) {
      const r = await webApi('search', token ? { continuation: token }
        : { query, params: long ? 'EgIYAg%3D%3D' : 'EgIQAQ%3D%3D' });
      const next = ytNextToken(r);
      return { items: uniqueYt(ytItems(r)), musicOnly: false, continuation: next === token ? null : next };
    },

    // What regular YouTube suggests next to a video (where similar sets cluster).
    async ytRelated({ videoId }) {
      const r = await webApi('next', { videoId });
      return { items: uniqueYt(ytItems(findKey(r, 'secondaryResults') || {})), musicOnly: false };
    },

    async home({ params, browseId }) {
      const id = browseId || 'FEmusic_home';
      const r = await api('browse', params ? { browseId: id, params } : { browseId: id });
      const page = { header: null, chips: chipsOf(r), sections: extractSections(r), continuation: sectionListToken(r) };
      // The account's home: one more page (the app's home page shows as soon as it is
      // here; the rows further down come from elsewhere). Chips and categories: three.
      const pages = params || browseId ? 3 : 1;
      for (let i = 0; i < pages && page.continuation; i++) {
        try {
          const c = await api('browse', {}, ctokenQuery(page.continuation));
          page.sections.push(...extractSections(c));
          page.continuation = sectionListToken(c);
        } catch (e) { break; }
      }
      return page;
    },


    async browse({ browseId, params }) {
      // A podcast's page leaves its episodes' lengths out: its play queue, read at the same
      // time, has them, so the page comes with them.
      const podcastLengths = browseId.startsWith('MPSP')
        ? queueLengths(browseId.slice(4), null, 4).catch(() => ({})) : null;
      // A playlist's page has no play counts: its first hundred songs' come from the same
      // list on YouTube, read at the same time (not Beğenilen müzikler, which isn't one there).
      const playlistPlays = browseId.startsWith('VL') && !['VLLM', 'VLSE'].includes(browseId)
        ? webPlays(browseId.slice(2), null, 1).catch(() => ({})) : null;
      let r = await api('browse', params ? { browseId, params } : { browseId });
      let sections = extractSections(r);
      // A podcast's page ("MPSP" + its playlist id) can come back empty, with only its
      // microformat: read it again without the card's params, then as the playlist of its
      // episodes, which carries the same title, cover, author and episodes.
      if (!sections.length && browseId.startsWith('MPSP')) {
        const tries = (params ? [{ browseId }] : []).concat([{ browseId: 'VL' + browseId.slice(4) }]);
        for (const body of tries) {
          let again;
          try { again = await api('browse', body); } catch (e) { continue; }
          const found = extractSections(again);
          if (found.length) { r = again; sections = found; break; }
        }
      }
      if (browseId.startsWith('UC')) await fillLengths(sections);
      // An album's songs by other artists, named without a link: linked from its queue.
      if (browseId.startsWith('MPRE')) {
        const songs = sections.flatMap((x) => x.items).filter((i) => i.videoId);
        const unlinked = songs.filter((i) => !i.artists.length
          && i.subtitle.split(' • ').some((t) => t && !PLAYS.test(t)));
        const list = songs.find((i) => i.playlistId)?.playlistId;
        if (unlinked.length && list) {
          try {
            const found = await queueArtists(list, new Set(unlinked.map((i) => i.videoId)));
            for (const i of unlinked) if (found[i.videoId]) i.artists = found[i.videoId];
          } catch (e) { /* the names stay as plain text */ }
        }
      }
      // A playlist's music videos come without an album: from its queue, with the page.
      if (playlistPlays) {
        const albumless = sections.flatMap((x) => x.items).filter((i) => i.videoId && !i.album);
        if (albumless.length) {
          try {
            const found = await queueAlbums(browseId.slice(2), new Set(albumless.map((i) => i.videoId)), 4);
            for (const i of albumless) if (found[i.videoId]) i.album = found[i.videoId];
          } catch (e) { /* they stay without one */ }
        }
      }
      if (playlistPlays) {
        const plays = await playlistPlays;
        for (const s of sections) for (const i of s.items) {
          if (i.videoId && !i.plays && plays[i.videoId]) i.plays = plays[i.videoId];
        }
      }
      if (podcastLengths) {
        const lengths = await podcastLengths;
        for (const s of sections) for (const i of s.items) {
          if (i.videoId && !i.duration && lengths[i.videoId]) i.duration = lengths[i.videoId];
        }
      }
      let shape = null;
      if (!sections.length) ({ sections, shape } = await looseSections(r, browseId, params));
      return { header: parseHeader(r), chips: chipsOf(r), sections, continuation: sectionListToken(r), shape };
    },

    async more({ token }) {
      return nextPage(token);
    },

    async search({ query, params }) {
      const r = await api('search', params ? { query, params } : { query });
      return { header: null, chips: chipsOf(r), sections: extractSections(r), continuation: null };
    },

    // As-you-type suggestions for the search field: YouTube Music's (your recent searches,
    // completions, a few artists / songs / albums with covers) and regular YouTube's
    // completions. Either source may fail; whatever came back is used.
    async searchSuggestions({ query }) {
      const q = String(query || '').trim();
      if (!q) return { suggestions: [], items: [] };
      const hl = window.ytcfg.get('INNERTUBE_CONTEXT')?.client?.hl || 'en';
      const [music, tube] = await Promise.allSettled([
        api('music/get_search_suggestions', { input: q }),
        http('https://suggestqueries.google.com/complete/search?client=firefox&ds=yt&hl=' + encodeURIComponent(hl)
          + '&q=' + encodeURIComponent(q), 'GET', {}, '', ''),
      ]);
      const suggestions = [];
      const seen = new Set();
      const add = (t, source) => {
        const s = String(t || '').trim();
        // "tiesto" and "Tiësto" are the same suggestion.
        const key = s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLocaleLowerCase();
        if (!s || seen.has(key)) return;
        seen.add(key);
        suggestions.push({ text: s, source });
      };
      const items = [];
      if (music.status === 'fulfilled') {
        const history = [];
        const found = [];
        for (const sec of music.value.contents || []) {
          for (const e of sec.searchSuggestionsSectionRenderer?.contents || []) {
            const s = e.historySuggestionRenderer || e.searchSuggestionRenderer;
            if (s) {
              (e.historySuggestionRenderer ? history : found).push(s.navigationEndpoint?.searchEndpoint?.query || text(s.suggestion));
            } else if (e.musicResponsiveListItemRenderer) {
              const it = parseListItem(e.musicResponsiveListItemRenderer);
              if (it && it.title) items.push(it);
            }
          }
        }
        history.slice(0, 3).forEach((t) => add(t, 'history'));
        found.forEach((t) => add(t, 'music'));
      }
      if (tube.status === 'fulfilled' && tube.value.status === 200) {
        try {
          const list = JSON.parse(tube.value.body);
          (Array.isArray(list?.[1]) ? list[1] : []).forEach((t) => add(t, 'youtube'));
        } catch (e) { /* not JSON */ }
      }
      return { suggestions: suggestions.slice(0, 8), items: items.slice(0, 5) };
    },

    async searchMore({ token }) {
      let r = await api('search', {}, ctokenQuery(token));
      let items = collectItems(r);
      if (!items.length) {
        r = await api('search', { continuation: token });
        items = collectItems(r);
      }
      const next = anyToken(r);
      return { items, continuation: next === token ? null : next };
    },

    // Artist + album of a track from the watch queue (reliable, unlike the DOM byline).
    async trackMeta({ videoId }) {
      const r = await api('next', { videoId, isAudioOnly: true });
      let found = null;
      (function walk(n) {
        if (found || !n || typeof n !== 'object') return;
        if (Array.isArray(n)) { n.forEach(walk); return; }
        const p = n.playlistPanelVideoRenderer;
        if (p && p.videoId === videoId) { found = p; return; }
        for (const k in n) { if (!SKIP.has(k)) walk(n[k]); }
      })(r.contents);
      const runs = (found?.longBylineText?.runs || []).concat(found?.shortBylineText?.runs || []);
      const seen = new Set();
      const artists = links(runs).filter((a) => !seen.has(a.id) && seen.add(a.id));
      return { artists, album: albumLink(runs) };
    },

    async lyrics({ videoId }) {
      const r = await api('next', { videoId, isAudioOnly: true });
      let id = null;
      (function walk(n) {
        if (id || !n || typeof n !== 'object') return;
        if (Array.isArray(n)) { n.forEach(walk); return; }
        const be = n.browseEndpoint;
        if (be?.browseId && be.browseId.startsWith('MPLYt')) { id = be.browseId; return; }
        for (const k in n) walk(n[k]);
      })(r.contents);
      if (!id) return { text: null, source: null };
      const l = await api('browse', { browseId: id });
      const d = findKey(l, 'musicDescriptionShelfRenderer');
      return { text: d ? (text(d.description) || null) : null, source: d ? (text(d.footer) || null) : null };
    },

    async account() {
      const r = await api('account/account_menu', {});
      const h = findKey(r, 'activeAccountHeaderRenderer');
      if (!h) return null;
      return {
        name: text(h.accountName),
        handle: text(h.channelHandle) || text(h.email) || '',
        photo: bestThumb(h.accountPhoto, 96),
      };
    },

    // A page as YouTube Music shows it in another country (gl), e.g. the US explore page.
    async browseIn({ browseId, params, gl }) {
      const base = window.ytcfg.get('INNERTUBE_CONTEXT') || {};
      const context = Object.assign({}, base, { client: Object.assign({}, base.client || {}, { gl }) });
      const body = params ? { context, browseId, params } : { context, browseId };
      const r = await api('browse', body);
      return { header: parseHeader(r), chips: chipsOf(r), sections: extractSections(r), continuation: sectionListToken(r) };
    },

    // The artists this account is subscribed to.
    // Every page of it, not just the first (which ends around "A").
    async subscriptions() {
      const page = libraryFirstPage(await api('browse', { browseId: 'FEmusic_library_corpus_artists' }));
      const items = page.items;
      const seen = new Set(items.map((i) => i.browseId));
      let token = page.continuation;
      for (let n = 0; token && n < 40; n++) {
        let more;
        try { more = await nextPage(token); } catch (e) { break; }
        for (const i of more.items) {
          if (i.browseId && !seen.has(i.browseId)) { seen.add(i.browseId); items.push(i); }
        }
        token = more.continuation;
      }
      return items;
    },

    // YouTube Music's charts for the whole world ("ZZ") instead of the account's country.
    async globalCharts() {
      const r = await api('browse', { browseId: 'FEmusic_charts', formData: { selectedValues: ['ZZ'] } });
      return { header: null, chips: [], sections: extractSections(r), continuation: null };
    },

    // The first page of one library list ("FEmusic_liked_albums" …), in the given order when
    // YouTube takes one (`ordered`); the app pages through the rest with `more`.
    async libraryPage({ browseId, params }) {
      if (params) {
        try {
          const page = libraryFirstPage(await api('browse', { browseId, params }));
          if (page.items.length) return { ...page, ordered: true };
        } catch (e) { /* not for this list: plain order below */ }
      }
      return { ...libraryFirstPage(await api('browse', { browseId })), ordered: false };
    },




    bootstrap({ html, hasAuth, lang, region, forceLang, ui, phrases }) {
      uiTurkish = ui === 'tr';
      uiLang = ui || 'en';
      uiPhrases = phrases || {};
      const cfg = {};
      let parsed = false, i = 0;
      while ((i = html.indexOf('ytcfg.set(', i)) >= 0) {
        i += 10;
        if (html[i] !== '{') continue;
        const end = matchBrace(html, i);
        if (end < 0) break;
        try { Object.assign(cfg, JSON.parse(html.slice(i, end + 1))); parsed = true; } catch (e) {}
        i = end;
      }
      if (!cfg.INNERTUBE_CONTEXT || !cfg.INNERTUBE_CONTEXT.client) {
        parsed = false;
        const d = new Date();
        const p2 = (n) => String(n).padStart(2, '0');
        const ver = `1.${d.getUTCFullYear()}${p2(d.getUTCMonth() + 1)}${p2(d.getUTCDate())}.01.00`;
        cfg.INNERTUBE_CONTEXT = { client: { clientName: 'WEB_REMIX', clientVersion: ver, hl: lang || 'en', gl: region || 'US' }, user: {} };
        cfg.INNERTUBE_CLIENT_VERSION = ver;
        cfg.INNERTUBE_CONTEXT_CLIENT_NAME = 67;
        cfg.LOGGED_IN = !!hasAuth;
      }
      if (cfg.LOGGED_IN == null) cfg.LOGGED_IN = !!hasAuth;
      // A language picked in the app's Settings: YouTube's texts in that language too.
      if (forceLang && cfg.INNERTUBE_CONTEXT.client) cfg.INNERTUBE_CONTEXT.client.hl = forceLang;
      window.ytcfg = { get: (k) => cfg[k] };
      let playerJs = cfg.PLAYER_JS_URL || null;
      if (!playerJs) {
        const w = cfg.WEB_PLAYER_CONTEXT_CONFIGS || {};
        for (const k in w) { if (w[k] && w[k].jsUrl) { playerJs = w[k].jsUrl; break; } }
      }
      if (!playerJs) {
        const m = html.match(/\/s\/player\/[0-9a-fA-F]{8,}\/[^"'\s]*base\.js/);
        if (m) playerJs = m[0];
      }
      return {
        loggedIn: !!cfg.LOGGED_IN && !!hasAuth,
        visitorData: cfg.VISITOR_DATA || cfg.INNERTUBE_CONTEXT.client.visitorData || null,
        parsed,
        playerJs,
        sts: Number(cfg.STS) || null,
        // Whether the page names a channel (brand) account to act as: only yes/no, for
        // the log; the id itself never leaves the script.
        channelAccount: !!cfg.DELEGATED_SESSION_ID,
        premium: null,
      };
    },

    // The streams YouTube Music's own web player gets for this video (signed-in session,
    // so Premium accounts receive their 256 kbps stream). URLs may still be ciphered.
    async playerData({ videoId, sts }) {
      const ctx = { contentPlaybackContext: { html5Preference: 'HTML5_PREF_WANTS' } };
      if (sts) ctx.contentPlaybackContext.signatureTimestamp = sts;
      return playerAnswer(await api('player', { videoId, playbackContext: ctx, contentCheckOk: true, racyCheckOk: true }));
    },

    // The same from regular YouTube, for what YouTube Music doesn't play (YT_PLAYERS).
    async ytPlayerData({ videoId, sts }) {
      const ctx = { contentPlaybackContext: { html5Preference: 'HTML5_PREF_WANTS' } };
      if (sts) ctx.contentPlaybackContext.signatureTimestamp = sts;
      const why = [];
      let last = null;
      for (const p of YT_PLAYERS) {
        const name = p.client.clientName;
        try {
          const a = playerAnswer(await ytPlayer(p, { videoId, playbackContext: ctx, contentCheckOk: true, racyCheckOk: true }));
          a.client = name;
          const file = a.formats.some((f) => f.mimeType.startsWith('audio/mp4') && !f.drc && f.isDefault && (f.url || f.cipher));
          if (a.status === 'OK' && file && (!a.videoId || a.videoId === videoId)) return a;
          last = a;
          why.push(`${name}: ${a.status !== 'OK' ? a.reason || a.status : a.sabr ? 'SABR' : '-'}`);
        } catch (e) { why.push(`${name}: ${e.message}`); }
      }
      return Object.assign(last || playerAnswer({}), { status: 'NONE', reason: why.join(', ') });
    },

    // The queue YouTube Music would build for this endpoint (playlist, album, radio…).
    async watchQueue({ endpoint, context }) {
      const ep = typeof endpoint === 'string' ? JSON.parse(endpoint) : endpoint;
      const w = Object.assign({}, ep.watchEndpoint || ep.watchPlaylistEndpoint || {});
      if (ep.watchEndpoint && context && !w.playlistId) w.playlistId = context;
      const body = { isAudioOnly: true, enablePersistentPlaylistPanel: true, tunerSettingValue: 'AUTOMIX_SETTING_NORMAL' };
      for (const k of ['videoId', 'playlistId', 'params', 'index', 'playlistSetVideoId', 'watchEndpointMusicSupportedConfigs']) {
        if (w[k] != null) body[k] = w[k];
      }
      let r = await api('next', body);
      let rows = panelRows(r.contents);
      if (w.videoId && rows.length <= 1) {
        // A single song: continue with YouTube Music's automix (radio), like the web player.
        const wpe = findKey(r, 'automixPlaylistVideoRenderer')?.navigationEndpoint?.watchPlaylistEndpoint;
        const pl = wpe?.playlistId || ('RDAMVM' + w.videoId);
        try {
          const r2 = await api('next', Object.assign({}, body, { playlistId: pl, params: wpe?.params || body.params }));
          const more = panelRows(r2.contents);
          if (more.length > rows.length) { rows = more; r = r2; }
        } catch (e) { /* keep the single song */ }
      }
      let current = pickQueueCurrent(rows, w);
      if (current < 0 && w.videoId && body.playlistId && (w.params != null || w.index != null || w.playlistSetVideoId != null)) {
        try {
          const retryBody = {
            videoId: w.videoId,
            playlistId: body.playlistId,
            isAudioOnly: true,
            enablePersistentPlaylistPanel: true,
            tunerSettingValue: 'AUTOMIX_SETTING_NORMAL',
          };
          const r2 = await api('next', retryBody);
          const more = panelRows(r2.contents);
          if (more.length) {
            const c2 = pickQueueCurrent(more, { videoId: w.videoId });
            if (c2 >= 0) { rows = more; r = r2; current = c2; }
          }
        } catch (e) { /* fall back below */ }
      }
      if (current < 0) current = 0;
      const listId = findKey(r, 'playlistPanelRenderer')?.playlistId || body.playlistId || '';
      return {
        items: rowsToEntries(rows), current, continuation: panelToken(r),
        radio: isRadio(listId),
      };
    },

    // Where a link leads, as YouTube reads it: handles (youtube.com/@name), podcast and
    // other addresses the app doesn't read itself. YouTube Music first, then YouTube.
    async resolveLink({ url }) {
      let r;
      try { r = await api('navigation/resolve_url', { url }); } catch (e) { r = await webApi('navigation/resolve_url', { url }); }
      const ep = r.endpoint || {};
      if (ep.watchEndpoint) return { videoId: ep.watchEndpoint.videoId || null, playlistId: ep.watchEndpoint.playlistId || null };
      if (ep.watchPlaylistEndpoint) return { playlistId: ep.watchPlaylistEndpoint.playlistId || null };
      const b = ep.browseEndpoint;
      if (b && b.browseId) {
        return { browseId: b.browseId,
          pageType: b.browseEndpointContextSupportedConfigs?.browseEndpointContextMusicConfig?.pageType || null };
      }
      throw new Error(say('Bağlantının gittiği yer bulunamadı', 'Nothing was found behind this link'));
    },

    // A long video's set list: YouTube's own chapters, else the description, else the top
    // comments (one more request, only when the first two have none). `duration` in seconds.
    async parseTracklist({ text: t, duration }) { return parseTracklist(t, duration); },
    async parseNumberedList({ text: t }) { return parseNumberedList(t); },
    async parseUntimedList({ text: t }) { return parseUntimedList(t); },
    async parseTlPage({ html }) { return parseTlPage(html); },
    async distributorOf({ text: t }) { return distributorOf(t); },

    // Lengths ("4:25", "1:02:33") of videos whose cards came without one (e.g. YouTube
    // Music's wide 16:9 shelves), read from their watch queue. One request per video,
    // twenty at most; a video that couldn't be read is left out.
    async videoDurations({ videoIds }) {
      const out = {};
      const ids = [...new Set((videoIds || []).filter(Boolean))].slice(0, 20);
      await Promise.all(ids.map(async (videoId) => {
        try {
          const r = await api('next', { videoId, isAudioOnly: true });
          let found = null;
          (function walk(n) {
            if (found || !n || typeof n !== 'object') return;
            if (Array.isArray(n)) { n.forEach(walk); return; }
            const p = n.playlistPanelVideoRenderer;
            if (p && p.videoId === videoId) {
              const l = text(p.lengthText);
              if (l) found = l;
              return;
            }
            for (const k in n) { if (!SKIP.has(k)) walk(n[k]); }
          })(r.contents);
          out[videoId] = found;
        } catch (e) { /* left out: asked again next time */ }
      }));
      return out;
    },

    // Who delivered each video to YouTube (see distributorOf), for telling an artist's own
    // releases from ones put under their name by someone else. One request per video,
    // twelve at most; a video that couldn't be read is left out.
    async distributors({ videoIds }) {
      const out = {};
      const ids = [...new Set(videoIds || [])].slice(0, 12);
      await Promise.all(ids.map(async (videoId) => {
        try {
          const r = await webApi('next', { videoId });
          const d = findKey(r, 'attributedDescriptionBodyText')?.content
            || findKey(r, 'attributedDescription')?.content || text(findKey(r, 'description')) || '';
          out[videoId] = distributorOf(d);
        } catch (e) { /* left out: asked again next time */ }
      }));
      return out;
    },

    async tracklist({ videoId, duration }) {
      const r = await webApi('next', { videoId });
      const why = [];
      const chapters = [];
      const markers = [];
      (function walk(n, panel) {
        if (!n || typeof n !== 'object') return;
        if (Array.isArray(n)) { n.forEach((x) => walk(x, panel)); return; }
        const c = n.chapterRenderer;
        if (c && c.timeRangeStartMillis != null) {
          chapters.push({ t: Math.round(c.timeRangeStartMillis / 1000), title: text(c.title) });
          return;
        }
        // The chapters panel beside the video ("In this video"); YouTube's own guessed
        // "key moments" (auto chapters) aren't songs and are left out.
        const p = n.engagementPanelSectionListRenderer;
        if (p) panel = `${p.targetId || ''} ${p.panelIdentifier || ''}`;
        const m = n.macroMarkersListItemRenderer;
        if (m) {
          const t = m.onTap?.watchEndpoint?.startTimeSeconds;
          if (t != null && !/auto/i.test(panel || '')) markers.push({ t: Number(t), title: text(m.title) });
          return;
        }
        for (const k in n) { if (!SKIP.has(k)) walk(n[k], panel); }
      })(r, '');
      const ordered = (list) => {
        const seenT = new Set();
        return list.filter((c) => !seenT.has(c.t) && seenT.add(c.t)).sort((a, b) => a.t - b.t);
      };
      const chapterList = ordered(chapters.length >= 3 ? chapters : markers);
      why.push(`bölüm ${chapters.length}/${markers.length}`);
      if (chapterList.length >= 3) return { entries: chapterList, source: 'chapters', why: why.join(', ') };

      const description = findKey(r, 'attributedDescriptionBodyText')?.content
        || findKey(r, 'attributedDescription')?.content || text(findKey(r, 'description')) || '';
      const fromDescription = parseTracklist(description, duration);
      why.push(`açıklama ${description.length} harf`);
      if (fromDescription.length) return { entries: fromDescription, source: 'description', why: why.join(', ') };
      // A list without times: kept, in case no list with times turns up in the comments.
      const plainDescription = parseUntimedList(description);
      let untimed = plainDescription.length ? { entries: plainDescription, source: 'description' } : null;

      // The comments: the token for their first page sits in the watch page; a few pages
      // (top comments first) until a list turns up.
      let token = null;
      (function walk(n) {
        if (token || !n || typeof n !== 'object') return;
        if (Array.isArray(n)) { n.forEach(walk); return; }
        if (n.itemSectionRenderer && /comment/i.test(n.itemSectionRenderer.sectionIdentifier || '')) {
          token = findKey(n.itemSectionRenderer, 'continuationCommand')?.token || null;
          return;
        }
        for (const k in n) { if (!SKIP.has(k)) walk(n[k]); }
      })(r);
      // In this order, a list with times first wherever it is:
      //   1. a list with times in the comments (the first few pages, top comments first);
      //   2. 1001Tracklists' list, if it has times;
      //   3. more pages of comments, for a list with times;
      //   4. a list without times: 1001Tracklists' (checked by its community), then one
      //      from the description or the comments.
      let best = { entries: [], source: null };
      let read = 0;
      let pages = 0;
      const scan = async (upTo) => {
        while (token && pages < upTo && !best.entries.length) {
          let c;
          try { c = await webApi('next', { continuation: token }); } catch (e) { why.push(`yorum hatası: ${e.message}`); token = null; break; }
          pages += 1;
          const found = commentsOf(c);
          read += found.length;
          for (const cm of found) {
            const list = parseTracklist(cm.text, duration);
            if (list.length > best.entries.length) best = { entries: list, source: `comment:${cm.author}` };
            if (!untimed) {
              const plain = parseUntimedList(cm.text);
              if (plain.length) untimed = { entries: plain, source: `comment:${cm.author}` };
            }
          }
          const next = commentsNextToken(c);
          token = next && next !== token ? next : null;
        }
      };
      const done = (result) => {
        why.push(token || pages ? `${pages} sayfada ${read} yorum` : 'yorum yok');
        return { ...result, why: why.join(', ') };
      };
      await scan(4);
      if (best.entries.length) return done(best);
      const tl = await tracklistFrom1001(videoId, why).catch((e) => { why.push(`1001TL: ${e.message}`); return null; });
      if (tl && tl.entries.some((e) => e.t >= 0)) return done(tl);
      if (token) {
        why.push(tl ? '1001TL zamansız, yorumlara devam' : 'yorumlara devam');
        await scan(10);
        if (best.entries.length) return done(best);
      }
      if (tl) return done(tl);
      if (untimed) { why.push('zamansız liste'); return done(untimed); }
      return done({ entries: [], source: null });
    },

    // Albums a list's page left out (its music videos'), from its play queue.
    async albumsFor({ playlistId, videoIds }) {
      const want = new Set(videoIds || []);
      if (!playlistId || !want.size) return {};
      return queueAlbums(playlistId, want, 8);
    },

    // Play counts a list's page left out, from the same list on YouTube (see webPlays).
    async playCounts({ playlistId, videoIds, albumId }) {
      const want = new Set(videoIds || []);
      if (!playlistId || !want.size) return {};
      const why = [];
      const out = await webPlays(playlistId, new Set(want), 10).catch((e) => { why.push(`liste: ${e.message}`); return {}; });
      // Songs the list on YouTube doesn't show a count for (other artists' songs on an
      // album, say): first on their own release's page on YouTube Music, then each one's
      // own view count on YouTube — a handful at most.
      let rest = [...want].filter((v) => !(v in out));
      if (rest.length) Object.assign(out, await ownReleasePlays(rest.slice(0, 20), albumId || null, why));
      rest = rest.filter((v) => !(v in out));
      if (rest.length) Object.assign(out, await viewCounts(rest.slice(0, 20), why));
      // What went wrong, for the app's log (not a song).
      if ([...want].some((v) => !(v in out)) && why.length) out._why = why.slice(0, 16).join(' | ');
      return out;
    },

    // The lengths of a list's songs or episodes that its page left out (podcast episodes
    // come without one), from the list's play queue (see queueLengths).
    async lengths({ playlistId, videoIds }) {
      const want = new Set(videoIds || []);
      if (!playlistId || !want.size) return {};
      return queueLengths(playlistId, want, 8);
    },

    async queueMore({ token }) {
      const r = await api('next', { isAudioOnly: true, enablePersistentPlaylistPanel: true }, ctokenQuery(token));
      const next = panelToken(r.continuationContents);
      return { items: rowsToEntries(panelRows(r.continuationContents)), current: 0, continuation: next === token ? null : next };
    },

    // ── playlists ──
    async addToPlaylistOptions({ videoId }) {
      const r = await api('playlist/get_add_to_playlist', { videoIds: [videoId], excludeWatchLater: true });
      const out = [], seen = new Set();
      (function walk(n) {
        if (!n || typeof n !== 'object') return;
        if (Array.isArray(n)) { n.forEach(walk); return; }
        const o = n.playlistAddToOptionRenderer;
        if (o && o.playlistId) {
          if (!seen.has(o.playlistId)) {
            seen.add(o.playlistId);
            const c = String(o.containsSelectedVideos || '').toUpperCase();
            out.push({
              playlistId: o.playlistId,
              title: text(o.title),
              thumbnail: bestThumb(o.thumbnail || o.thumbnailRenderer || o.playlistThumbnail, 120),
              // "ALL" (or "SOME" for several songs) = already in this playlist.
              contains: c === 'ALL' || c === 'SOME' || o.isSelected === true,
              privacy: o.privacy || null,
              raw: c || null,
            });
          }
          return;
        }
        for (const k in n) walk(n[k]);
      })(r);
      return out;
    },

    // Every song of one playlist (ids, titles, first artist): the app builds its own
    // "which of my playlists contain this song" index from these, because YouTube's
    // add-to-playlist data lists only a few recent playlists and no membership.
    async playlistIndex({ playlistId }) {
      const r = await api('browse', { browseId: 'VL' + plId(playlistId) });
      const header = parseHeader(r);
      const main = extractSections(r).find((s) => s.items.some((i) => i.videoId));
      const items = main ? main.items.slice() : [];
      let token = main ? main.continuation : null;
      if (!items.length) {
        // Now and then the first answer has the list without its songs, only the token for
        // them. (The list's own token: the page may suggest other songs, with theirs.)
        const list = findKey(r, 'musicPlaylistShelfRenderer');
        if (list) token = parseShelf('musicPlaylistShelfRenderer', list).continuation;
      }
      // False: a later page couldn't be read, so songs are missing.
      let complete = true;
      for (let i = 0; i < 40 && token; i++) {
        let m;
        try { m = await E.more({ token }); } catch (e) { complete = false; break; }
        if (!m.items.length) break;
        items.push(...m.items);
        token = m.continuation === token ? null : m.continuation;
      }
      return {
        editable: editInfo(r).editable,
        title: header?.title || '',
        thumbnail: header?.thumbnail || null,
        complete,
        // No songs: what the answer was made of (names of its parts, no content), for the log.
        shape: items.length ? null : partNames(r).join(','),
        tracks: items.filter((i) => i.videoId).map((i) => ({
          v: i.videoId, t: i.title, a: i.artists[0]?.name || (i.subtitle || '').split(' • ')[0] || '',
        })),
      };
    },

    async createPlaylist({ title, description, privacy, videoIds }) {
      const body = { title, description: description || '', privacyStatus: privacy || 'PRIVATE' };
      if (videoIds && videoIds.length) body.videoIds = videoIds;
      const r = await api('playlist/create', body);
      if (!r.playlistId) throw new Error(say('Çalma listesi oluşturulamadı', 'The playlist could not be created'));
      return r.playlistId;
    },

    async addToPlaylist({ playlistId, videoId }) {
      await editPlaylist(playlistId, [{ action: 'ACTION_ADD_VIDEO', addedVideoId: videoId, dedupeOption: 'DEDUPE_OPTION_SKIP' }]);
      return true;
    },

    async removeFromPlaylist({ playlistId, videoId, setVideoId }) {
      await editPlaylist(playlistId, [{ action: 'ACTION_REMOVE_VIDEO', setVideoId, removedVideoId: videoId }]);
      return true;
    },

    // Moves an entry before another one (or to the end when `beforeSetVideoId` is empty).
    async movePlaylistItem({ playlistId, setVideoId, beforeSetVideoId }) {
      const a = { action: 'ACTION_MOVE_VIDEO_BEFORE', setVideoId };
      if (beforeSetVideoId) a.movedSetVideoIdSuccessor = beforeSetVideoId;
      await editPlaylist(playlistId, [a]);
      return true;
    },

    async updatePlaylist({ playlistId, title, description, privacy }) {
      const actions = [];
      if (title != null) actions.push({ action: 'ACTION_SET_PLAYLIST_NAME', playlistName: title });
      if (description != null) actions.push({ action: 'ACTION_SET_PLAYLIST_DESCRIPTION', playlistDescription: description });
      if (privacy) actions.push({ action: 'ACTION_SET_PLAYLIST_PRIVACY', playlistPrivacy: privacy });
      if (actions.length) await editPlaylist(playlistId, actions);
      return true;
    },

    async deletePlaylist({ playlistId }) {
      await api('playlist/delete', { playlistId: plId(playlistId) });
      return true;
    },

    // Subscribe to / unsubscribe from an artist's channel (YouTube Music's Abone ol button).
    // From a list (the library, a ••• menu) there are no params, and the list's id may not be
    // the channel the button acts on: both are taken from the artist's own page, as its
    // Abone ol button has them.
    async subscribe({ channelId, on, params }) {
      let id = channelId, p = params || null;
      if (!p) {
        try {
          const h = parseHeader(await api('browse', { browseId: channelId }));
          if (h?.channelId) id = h.channelId;
          p = (on ? h?.subscribeParams : h?.unsubscribeParams) || null;
        } catch (e) { /* try with the list's id alone */ }
      }
      const body = { channelIds: [id] };
      if (p) body.params = p;
      await api(on ? 'subscription/subscribe' : 'subscription/unsubscribe', body);
      return true;
    },

    // Keep an album or someone else's playlist in the library, or take it out. An album is
    // kept by its own playlist ("OLAK5uy…"), found in its play button or its page.
    async saveToLibrary({ browseId, playlistId, play, on }) {
      let id = playlistId || null;
      if (!id && play) {
        try { const p = JSON.parse(play); id = p.watchPlaylistEndpoint?.playlistId || p.watchEndpoint?.playlistId || null; } catch (e) { /* no id there */ }
      }
      if (!id && browseId && browseId.startsWith('MPRE')) {
        const r = await api('browse', { browseId });
        id = findKey(r, 'audioPlaylistId') || findKey(r, 'playlistId');
      }
      if (!id && browseId && browseId.startsWith('VL')) id = browseId;
      // A podcast is kept by the playlist of its episodes ("MPSP" + its id).
      if (!id && browseId && browseId.startsWith('MPSP')) id = browseId.slice(4);
      if (!id) throw new Error(say('Bu içeriğin çalma listesi bulunamadı', 'No playlist was found for this item'));
      await api(on ? 'like/like' : 'like/removelike', { target: { playlistId: plId(id) } });
      return true;
    },

    async rate({ videoId, status }) {
      const ep = status === 'LIKE' ? 'like/like' : (status === 'DISLIKE' ? 'like/dislike' : 'like/removelike');
      await api(ep, { target: { videoId } });
      return true;
    },

    // Listening reports, as the official player sends them, so the account's history and
    // recommendations know what was really listened to: a "playback" report once a song has
    // been heard for a while, then "watchtime" reports with the stretches actually heard
    // (a song skipped after 20 seconds reads as skipped, not as listened).
    async trackStart({ videoId }) {
      const cfg = window.ytcfg;
      if (!cfg.get('LOGGED_IN')) return { session: null };
      const r = await api('player', { videoId, playbackContext: { contentPlaybackContext: { html5Preference: 'HTML5_PREF_WANTS' } } });
      const pt = r.playbackTracking || {};
      const base = pt.videostatsPlaybackUrl?.baseUrl;
      if (!base) return { session: null };
      const A = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
      let cpn = '';
      for (let i = 0; i < 16; i++) cpn += A[Math.floor(Math.random() * 64)];
      await statsPing(base, `&cpn=${cpn}`);
      const watch = pt.videostatsWatchtimeUrl?.baseUrl;
      if (watch) {
        listens.set(cpn, watch);
        while (listens.size > 6) listens.delete(listens.keys().next().value);
      }
      return { session: cpn };
    },

    async trackWatch({ session, st, et }) {
      const watch = listens.get(session);
      if (!watch) return false;
      const f = (x) => Math.max(0, Number(x) || 0).toFixed(3);
      await statsPing(watch, `&cpn=${session}&cmt=${f(et)}&st=${f(st)}&et=${f(et)}`);
      return true;
    },

  };

  window.__ytmusic = {
    async call(name, argsJSON) {
      const fn = E[name];
      if (!fn) throw new Error(say('Bilinmeyen komut: {0}', 'Unknown command: {0}', name));
      const res = await fn(argsJSON ? JSON.parse(argsJSON) : {});
      return JSON.stringify(res === undefined ? null : res);
    },
  };
})();

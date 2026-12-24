  // ── Part 30: the same account on www.youtube.com (feeds, notifications), listening
  // reports, and what list pages leave out (lengths, play counts, albums). ──

  // The same account on regular YouTube: its home feed and "up next" are where DJ sets,
  // live recordings and mixes get recommended. Same cookies, YouTube's WEB client.
  const WEB_ORIGIN = 'https://www.youtube.com';
  const WEB_VERSION = '2.20251114.01.00';

  // A channel page's avatar, as large as YouTube serves it (its "=s176" size raised).
  function channelAvatar(r) {
    const fromList = (list) => (Array.isArray(list) && list.length ? list[list.length - 1].url : null);
    const url = fromList(r?.metadata?.channelMetadataRenderer?.avatar?.thumbnails)
      || fromList(findKey(r, 'decoratedAvatarViewModel')?.avatar?.avatarViewModel?.image?.sources)
      || fromList(findKey(r, 'c4TabbedHeaderRenderer')?.avatar?.thumbnails);
    if (!url) return null;
    return (url.startsWith('//') ? 'https:' + url : url).replace(/=s\d+(-[^/]*)?$/, '=s512$1');
  }

  async function webApi(endpoint, body) {
    const cfg = window.ytcfg;
    const base = cfg.get('INNERTUBE_CONTEXT') || {};
    const client = Object.assign({}, base.client || {}, { clientName: 'WEB', clientVersion: WEB_VERSION, originalUrl: WEB_ORIGIN + '/' });
    delete client.musicAppInfo;
    const context = Object.assign({}, base, { client });
    const headers = {
      'Content-Type': 'application/json',
      'X-Goog-AuthUser': String(cfg.get('SESSION_INDEX') ?? 0),
      'X-Origin': WEB_ORIGIN,
      'X-Youtube-Client-Name': '1',
      'X-Youtube-Client-Version': WEB_VERSION,
      Origin: WEB_ORIGIN,
      Referer: WEB_ORIGIN + '/',
    };
    const visitor = cfg.get('VISITOR_DATA');
    if (visitor) headers['X-Goog-Visitor-Id'] = visitor;
    const pageId = cfg.get('DELEGATED_SESSION_ID');
    if (pageId) headers['X-Goog-PageId'] = pageId;
    const out = await http(`${WEB_ORIGIN}/youtubei/v1/${endpoint}?prettyPrint=false`, 'POST', headers,
      JSON.stringify(Object.assign({ context }, body || {})), cfg.get('LOGGED_IN') ? WEB_ORIGIN : '');
    if (out.status < 200 || out.status >= 300) {
      // YouTube's own reason ("Request contains an invalid argument." …), for the log.
      let reason = '';
      try { reason = JSON.parse(out.body)?.error?.message || ''; } catch (e) { /* not JSON */ }
      throw Object.assign(new Error(say('YouTube {0} hatası ({1})', 'YouTube error {0} ({1})', out.status, endpoint)
        + (reason ? ': ' + reason : '')), { status: out.status });
    }
    return JSON.parse(out.body);
  }

  // Regular YouTube's own players, asked with the account for videos YouTube Music doesn't
  // play (not music, or kept off it). The first one that gives a plain AAC file is used:
  // the TV one needs neither another player script nor a proof-of-origin token; the web ones
  // need no such token on Premium. Names and versions as in yt-dlp (2026.12.12).
  const YT_PLAYERS = [
    { id: '7', client: { clientName: 'TVHTML5', clientVersion: '5.20260707', deviceMake: 'Samsung', deviceModel: 'UKS9800', osName: 'Tizen', osVersion: '2.4.0',
      userAgent: 'Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1' } },
    { id: '1', client: { clientName: 'WEB', clientVersion: '2.20260708.00.00' } },
    { id: '62', client: { clientName: 'WEB_CREATOR', clientVersion: '1.20260708.06.00' } },
  ];

  async function ytPlayer(player, body) {
    const cfg = window.ytcfg;
    const base = cfg.get('INNERTUBE_CONTEXT') || {};
    const visitor = cfg.get('VISITOR_DATA') || base.client?.visitorData;
    const client = Object.assign({ hl: base.client?.hl || 'en', gl: base.client?.gl }, visitor ? { visitorData: visitor } : {}, player.client);
    const headers = {
      'Content-Type': 'application/json',
      'X-Goog-AuthUser': String(cfg.get('SESSION_INDEX') ?? 0),
      'X-Origin': WEB_ORIGIN,
      'X-Youtube-Client-Name': player.id,
      'X-Youtube-Client-Version': player.client.clientVersion,
      Origin: WEB_ORIGIN,
      Referer: WEB_ORIGIN + '/',
    };
    if (player.client.userAgent) headers['User-Agent'] = player.client.userAgent;
    if (visitor) headers['X-Goog-Visitor-Id'] = visitor;
    const pageId = cfg.get('DELEGATED_SESSION_ID');
    if (pageId) headers['X-Goog-PageId'] = pageId;
    const context = { client, user: base.user || {}, request: { useSsl: true } };
    const out = await http(`${WEB_ORIGIN}/youtubei/v1/player?prettyPrint=false`, 'POST', headers,
      JSON.stringify(Object.assign({ context }, body)), cfg.get('LOGGED_IN') ? WEB_ORIGIN : '');
    if (out.status < 200 || out.status >= 300) throw new Error('HTTP ' + out.status);
    return JSON.parse(out.body);
  }

  // What the app needs of a player's answer: may it be played, and its audio files.
  function playerAnswer(r) {
    const ps = r.playabilityStatus || {};
    const sd = r.streamingData || {};
    return {
      status: ps.status || '',
      reason: ps.reason || text(ps.errorScreen?.playerErrorMessageRenderer?.reason) || '',
      videoId: r.videoDetails?.videoId || null,
      length: Number(r.videoDetails?.lengthSeconds) || 0,
      formats: (sd.adaptiveFormats || []).filter((f) => String(f.mimeType || '').startsWith('audio/')).map((f) => ({
        itag: f.itag || 0,
        mimeType: f.mimeType || '',
        bitrate: f.bitrate || 0,
        averageBitrate: f.averageBitrate || 0,
        url: f.url || null,
        cipher: f.signatureCipher || f.cipher || null,
        approxDurationMs: f.approxDurationMs || null,
        // Where the file's header and its index (time → byte table) sit.
        initRange: f.initRange ? [Number(f.initRange.start), Number(f.initRange.end)] : null,
        indexRange: f.indexRange ? [Number(f.indexRange.start), Number(f.indexRange.end)] : null,
        drc: !!f.isDrc,
        isDefault: f.audioTrack ? f.audioTrack.audioIsDefault !== false : true,
        // How much louder than YouTube's reference level this file is (dB).
        loudnessDb: typeof f.loudnessDb === 'number' ? f.loudnessDb : null,
      })),
      loudnessDb: typeof r.playerConfig?.audioConfig?.loudnessDb === 'number' ? r.playerConfig.audioConfig.loudnessDb : null,
      hls: sd.hlsManifestUrl || null,
      sabr: !!sd.serverAbrStreamingUrl,
    };
  }

  // "1:02:33" → 3753; anything else (live, premieres, "Mix") → 0.
  function clockSeconds(t) {
    const m = String(t || '').trim().match(/^(\d+):(\d{2})(?::(\d{2}))?$/);
    if (!m) return 0;
    return m[3] != null ? (+m[1] * 3600 + +m[2] * 60 + +m[3]) : (+m[1] * 60 + +m[2]);
  }

  // How each language writes a unit of time after a number, in days (hours and minutes
  // included, so uploads of the same day still come in order). Long words first.
  const AGE = [
    [1 / 86400, 'saniye|seconds?|segundos?|secondes?|sekunden?|second[oi]|секунд[аыу]?', '秒|초'],
    [1 / 1440, 'dakika|minut(?:es|en|os|[eoi])?|минут[аыу]?', '分|분'],
    [1 / 24, 'saat|hours?|horas?|heures?|stunden?|or[ae]|час(?:а|ов)?', '時間|시간'],
    [1, 'gün|days?|d[ií]as?|jours?|tag(?:en|e)?|giorn[oi]|день|дня|дней', '日|일'],
    [7, 'hafta|weeks?|semanas?|semaines?|wochen?|settiman[ae]|недел[юиья]', '週間|주'],
    [30, 'ay|months?|m[eê]s(?:es)?|mois|monat(?:en|e)?|mes[ei]|месяц(?:а|ев)?', 'か月|ヶ月|カ月|개월|달'],
    [365, 'yıl|years?|años?|anos?|ans?|jahr(?:en|e)?|ann[oi]|года?|лет', '年|년'],
  ].map(([days, words, cjk]) => [days, new RegExp(`(\\d+)\\s*(?:(?:${words})(?![\\p{L}])|(?:${cjk}))`, 'u')]);

  // "3 gün önce", "2 weeks ago", "hace 3 días", "3 日前" → days (0 for minutes and hours);
  // null when not shown.
  function ageDays(t) {
    const s = String(t || '').toLowerCase();
    for (const [days, re] of AGE) {
      const m = s.match(re);
      if (m) return +m[1] * days;
    }
    return null;
  }

  // The channels behind a video: several for a collaboration ("A ve B"), from the parts of
  // the byline that link to a channel or the dialog YouTube opens to list them; failing
  // names there, the text is split and matched to the channel ids in order. When unsure,
  // just the first channel, named by the whole text.
  function channelsOf(root, label, firstId) {
    const out = [];
    const add = (id, name) => {
      if (!id || !/^UC/.test(id)) return;
      const known = out.find((c) => c.id === id);
      if (known) { if (!known.name && name) known.name = name; } else out.push({ id, name: name || '' });
    };
    (function walk(n) {
      if (!n || typeof n !== 'object') return;
      if (Array.isArray(n)) { n.forEach(walk); return; }
      if (n.listItemViewModel) add(findKey(n.listItemViewModel, 'browseEndpoint')?.browseId, n.listItemViewModel.title?.content || '');
      if (typeof n.text === 'string' && n.navigationEndpoint?.browseEndpoint) add(n.navigationEndpoint.browseEndpoint.browseId, n.text);
      if (n.browseEndpoint) add(n.browseEndpoint.browseId, '');
      for (const k in n) walk(n[k]);
    })(root);
    const single = firstId ? [{ id: firstId, name: label }] : [];
    if (out.length < 2) return single;
    const parts = String(label).split(/\s*(?:,|、|&| ve | and | und | et | y | e | и | 및 | x )\s*/i).filter(Boolean);
    out.forEach((c, i) => { if (!c.name && parts.length === out.length) c.name = parts[i]; });
    const named = out.filter((c) => c.name);
    return named.length >= 2 ? named : single;
  }

  function ytVideo(id, title, channel, channelId, length, thumb, age, avatar, channels) {
    const seconds = clockSeconds(length);
    if (!id || !title || !seconds) return null;
    return {
      channel, channelId: channelId || null, seconds, mix: false, ageDays: ageDays(age), avatar: avatar || null,
      item: {
        uid: nextId('yt'), kind: 'video', title, subtitle: [channel, length].filter(Boolean).join(' • '),
        thumbnail: thumb || `https://i.ytimg.com/vi/${id}/mqdefault.jpg`, videoId: id, browseId: null, params: null,
        playlistId: null, artists: channels || (channelId ? [{ id: channelId, name: channel }] : []), album: null,
        duration: length, explicit: false,
        play: JSON.stringify({ watchEndpoint: { videoId: id } }), wide: true, color: null,
      },
    };
  }

  // A YouTube Mix (an "RD…" list YouTube builds around a song or artist).
  function ytMix(listId, firstVideo, title, channel, thumb) {
    if (!listId || !firstVideo || !title) return null;
    return {
      channel: channel || '', channelId: null, seconds: 0, mix: true, ageDays: null,
      item: {
        uid: nextId('ytmix'), kind: 'mix', title, subtitle: channel || 'YouTube Mix',
        thumbnail: thumb || `https://i.ytimg.com/vi/${firstVideo}/mqdefault.jpg`, videoId: null, browseId: null, params: null,
        playlistId: listId, artists: [], album: null, duration: null, explicit: false,
        play: JSON.stringify({ watchEndpoint: { videoId: firstVideo, playlistId: listId } }), wide: true, color: null,
      },
    };
  }

  function fromVideoRenderer(v) {
    const owner = v.ownerText || v.shortBylineText || v.longBylineText;
    const length = text(v.lengthText) || text(findKey(v.thumbnailOverlays, 'thumbnailOverlayTimeStatusRenderer')?.text);
    const firstId = owner?.runs?.[0]?.navigationEndpoint?.browseEndpoint?.browseId;
    return ytVideo(v.videoId, text(v.title), text(owner), firstId, length, bestThumb(v.thumbnail, 720),
      text(v.publishedTimeText), bestThumb(v.channelThumbnailSupportedRenderers || v.channelThumbnail, 176),
      channelsOf(owner, text(owner), firstId));
  }

  function fromLockup(l) {
    const meta = l.metadata?.lockupMetadataViewModel;
    const title = meta?.title?.content || '';
    const rows = meta?.metadata?.contentMetadataViewModel?.metadataRows || [];
    const parts = rows.flatMap((r) => (r.metadataParts || []).map((p) => p.text?.content || '')).filter(Boolean);
    const thumb = bestThumb(l.contentImage, 720);
    if (l.contentType === 'LOCKUP_CONTENT_TYPE_VIDEO') {
      const badge = findKey(l.contentImage, 'thumbnailBadgeViewModel');
      // The channel's picture: view models list it under "sources" (largest last).
      const sources = findKey(meta?.image, 'sources');
      const avatar = Array.isArray(sources) && sources.length ? sources[sources.length - 1].url : null;
      const firstId = findKey(meta, 'browseEndpoint')?.browseId;
      return ytVideo(l.contentId, title, parts[0] || '', firstId, badge?.text || '', thumb,
        parts.find((p) => ageDays(p) != null) || '', avatar, channelsOf(meta, parts[0] || '', firstId));
    }
    if (l.contentType === 'LOCKUP_CONTENT_TYPE_PLAYLIST' && /^RD/.test(l.contentId || '')) {
      return ytMix(l.contentId, findKey(l, 'watchEndpoint')?.videoId, title, parts[0] || '', thumb);
    }
    return null;
  }

  // Videos and YouTube Mixes in a response; Shorts, ads, live streams and the rest left out.
  const YT_SKIP = ['reelShelfRenderer', 'reelItemRenderer', 'shortsLockupViewModel', 'adSlotRenderer',
    'promotedSparklesWebRenderer', 'feedFilterChipBarRenderer', 'chipCloudRenderer', 'statementBannerRenderer',
    'brandVideoShelfRenderer', 'movieRenderer', 'radioRenderer'];

  function ytItems(root) {
    const out = [];
    (function walk(n) {
      if (!n || typeof n !== 'object') return;
      if (Array.isArray(n)) { n.forEach(walk); return; }
      for (const k of YT_SKIP) if (n[k]) return;
      const v = n.videoRenderer || n.compactVideoRenderer || n.gridVideoRenderer;
      if (v && v.videoId) { const it = fromVideoRenderer(v); if (it) out.push(it); return; }
      if (n.lockupViewModel && n.lockupViewModel.contentId) { const it = fromLockup(n.lockupViewModel); if (it) out.push(it); return; }
      for (const k in n) { if (!SKIP.has(k)) walk(n[k]); }
    })(root);
    return out;
  }

  // One entry of the bell menu. kind: video (an upload, premiere or live stream), short,
  // comment (a reply or mention under a video), post (community) or other.
  function fromNotification(n) {
    const ep = n.navigationEndpoint || {};
    const url = ep.commandMetadata?.webCommandMetadata?.url || '';
    const videoId = ep.watchEndpoint?.videoId || (url.match(/[?&]v=([\w-]{11})/) || [])[1] || null;
    let kind = 'other';
    if (ep.reelWatchEndpoint || /\/shorts\//.test(url)) kind = 'short';
    else if (videoId && /[?&]lc=/.test(url)) kind = 'comment';
    else if (videoId) kind = 'video';
    else if (ep.browseEndpoint || /\/post\//.test(url)) kind = 'post';
    // "Tomorrowland yükledi: Title" → lead "Tomorrowland yükledi", title "Title".
    const message = text(n.shortMessage);
    const sep = message.indexOf(': ');
    const age = text(n.sentTimeText);
    return {
      kind, videoId: kind === 'video' ? videoId : null,
      title: sep > 0 ? message.slice(sep + 2) : message, lead: sep > 0 ? message.slice(0, sep) : '',
      ageDays: ageDays(age), ageText: age, read: !!n.read,
      thumbnail: bestThumb(n.videoThumbnail, 720), avatar: bestThumb(n.thumbnail, 176),
    };
  }

  const ytKey = (x) => x.item.videoId || x.item.playlistId;
  function uniqueYt(list) {
    const seen = new Set();
    return list.filter((x) => !seen.has(ytKey(x)) && seen.add(ytKey(x)));
  }

  const MUSIC_CHIP = /^(müzik|music|musik|musique|música|musica|muziek|muzyka|музыка|音楽|음악)$/i;

  function ytChipToken(r, re) {
    const bar = findKey(r, 'feedFilterChipBarRenderer');
    for (const c of bar?.contents || []) {
      const ch = c.chipCloudChipRenderer;
      if (ch && re.test(text(ch.text).trim())) return findKey(ch.navigationEndpoint, 'continuationCommand')?.token || null;
    }
    return null;
  }

  const ytNextToken = (r) => findKey(findKey(r, 'continuationItemRenderer'), 'continuationCommand')?.token || null;

  // Listening sessions: report id (cpn) → the song's watchtime address.
  const listens = new Map();

  function statsPing(base, extra) {
    const cfg = window.ytcfg;
    return http(`${base}&ver=2&c=WEB_REMIX${extra}`, 'GET',
      { 'X-Goog-AuthUser': String(cfg.get('SESSION_INDEX') ?? 0), Origin: location.origin, Referer: location.origin + '/' }, '', location.origin);
  }

  // The page after `token` of a long list (a library grid, a playlist, search results).
  async function nextPage(token) {
    let r = await api('browse', { continuation: token });
    let items = collectItems(r);
    if (!items.length) {
      r = await api('browse', {}, ctokenQuery(token));
      items = collectItems(r);
    }
    const next = anyToken(r);
    return { items, continuation: next === token ? null : next };
  }

  // An artist's top songs often come without their lengths; the playlist behind the list's
  // "Tümünü göster" has them. Whatever is still missing stays empty.
  async function fillLengths(sections) {
    await Promise.all(sections.map(async (s) => {
      const missing = s.items.filter((i) => i.videoId && !i.duration);
      const id = s.more?.browseId;
      if (!missing.length || !id || !id.startsWith('VL')) return;
      try {
        const lengths = new Map();
        for (const i of collectItems(await api('browse', { browseId: id }))) {
          if (i.videoId && i.duration) lengths.set(i.videoId, i.duration);
        }
        for (const i of missing) i.duration = lengths.get(i.videoId) || i.duration;
        // That list can come without lengths too: its play queue always has them.
        const still = missing.filter((i) => !i.duration);
        if (still.length) {
          const found = await queueLengths(id.slice(2), new Set(still.map((i) => i.videoId)), 2);
          for (const i of still) i.duration = found[i.videoId] || null;
        }
      } catch (e) { /* the list stays as it came */ }
    }));
  }

  // A list's lengths from its play queue, which has them where the list's page doesn't
  // (podcast episodes): page by page until every one in `want` is found (or, with no
  // `want`, all of the first `pages` pages).
  async function queueLengths(playlistId, want, pages) {
    const out = {};
    const base = { isAudioOnly: true, enablePersistentPlaylistPanel: true };
    const r = await api('next', Object.assign({ playlistId: plId(playlistId) }, base));
    let rows = panelRows(r.contents);
    let token = panelToken(r);
    for (let page = 0; page < pages; page++) {
      for (const { p } of rows) {
        const length = text(p.lengthText);
        if (!length || (want && !want.has(p.videoId))) continue;
        out[p.videoId] = length;
        if (want) want.delete(p.videoId);
      }
      if ((want && !want.size) || !token) break;
      let c;
      try { c = await api('next', base, ctokenQuery(token)); } catch (e) { break; }
      rows = panelRows(c.continuationContents);
      const next = panelToken(c.continuationContents);
      token = next === token ? null : next;
    }
    return out;
  }

  // The artists of some of a list's songs, with their pages, from the list's play queue:
  // an album's page names the artists of other people's songs (a soundtrack's) without a
  // link to them; the queue links each one.
  async function queueArtists(playlistId, want) {
    const out = {};
    const base = { isAudioOnly: true, enablePersistentPlaylistPanel: true };
    const r = await api('next', Object.assign({ playlistId: plId(playlistId) }, base));
    let rows = panelRows(r.contents);
    let token = panelToken(r);
    for (let page = 0; page < 3; page++) {
      for (const { p } of rows) {
        if (!want.has(p.videoId)) continue;
        const seen = new Set();
        const artists = links(p.longBylineText?.runs).filter((a) => !seen.has(a.id) && seen.add(a.id));
        if (artists.length) { out[p.videoId] = artists; want.delete(p.videoId); }
      }
      if (!want.size || !token) break;
      let c;
      try { c = await api('next', base, ctokenQuery(token)); } catch (e) { break; }
      rows = panelRows(c.continuationContents);
      const next = panelToken(c.continuationContents);
      token = next === token ? null : next;
    }
    return out;
  }

  // Songs' play counts on YouTube Music pages that list them with one: their own release's
  // page (a single or album of theirs, not the album asked about, `skipAlbum`), then their
  // artists' pages (top songs). The song's queue row names both, with links.
  async function ownReleasePlays(ids, skipAlbum, why) {
    const out = {};
    const pages = new Map();   // browseId → its songs (read once, shared by the songs)
    const songsOf = (browseId) => {
      if (!pages.has(browseId)) {
        pages.set(browseId, api('browse', { browseId })
          .then((r) => collectItems(r).filter((i) => i.videoId && i.plays))
          .catch(() => []));
      }
      return pages.get(browseId);
    };
    const norm = (t) => String(t || '').toLowerCase().replace(/\s*[([].*$/, '').trim();
    await Promise.all(ids.map(async (id) => {
      try {
        const r = await api('next', { videoId: id, isAudioOnly: true });
        const row = panelRows(r.contents).find((x) => x.p.videoId === id)?.p;
        if (!row) { why.push(`${id}: sıra satırı yok`); return; }
        const runs = row.longBylineText?.runs;
        const title = norm(text(row.title));
        const album = albumLink(runs);
        const places = [];
        if (album && album.id !== skipAlbum) places.push(album.id);
        for (const a of links(runs)) places.push(a.id);
        const seen = [];
        const match = (songs) => songs.find((i) => i.videoId === id) || songs.find((i) => norm(i.title) === title);
        for (const place of places) {
          const songs = await songsOf(place);
          const same = match(songs);
          if (same) { out[id] = same.plays; return; }
          seen.push(`${place.slice(0, 8)}:${songs.length}`);
        }
        // Last, YouTube Music's search for the song and its artists: its rows carry counts.
        const query = `${text(row.title)} ${links(runs).map((a) => a.name).join(' ')}`.trim();
        try {
          const found = collectItems(await api('search', { query })).filter((i) => i.videoId && i.plays);
          const same = match(found);
          if (same) { out[id] = same.plays; return; }
          seen.push(`arama:${found.length}`);
        } catch (e) { seen.push(`arama: ${e.message}`); }
        why.push(`${id} "${title}": yok (${seen.join(', ')})`);
      } catch (e) { why.push(`${id}: ${e.message}`); }
    }));
    return out;
  }

  // Videos' own view counts, written as YouTube Music writes play counts ("1,6 Mr").
  async function viewCounts(ids, why = []) {
    const out = {};
    const fmt = new Intl.NumberFormat(uiLang, { notation: 'compact', maximumFractionDigits: 1 });
    await Promise.all(ids.map(async (id) => {
      // The watch page's short count ("1,6 Mr görüntüleme") first: YouTube asks less of it
      // than of the player data, which can come back refused.
      try {
        const page = await webApi('next', { videoId: id });
        const vc = findKey(page, 'videoViewCountRenderer');
        const short = text(vc?.shortViewCount) || text(vc?.extraShortViewCount);
        if (short && /\d/.test(short)) { out[id] = playNumber(short); return; }
        const fact = findKey(page, 'viewCountFactoidRenderer');
        const full = Number((vc?.originalViewCount || text(vc?.viewCount)
          || text(findKey(fact, 'value')) || '').toString().replace(/\D/g, ''));
        if (full > 0) { out[id] = fmt.format(full); return; }
        why.push(`${id}: izleme sayfasında sayı yok`);
      } catch (e) { why.push(`${id}: izleme sayfası ${e.message}`); }
      try {
        const r = await webApi('player', { videoId: id });
        const n = Number(r.videoDetails?.viewCount || 0);
        if (n > 0) out[id] = fmt.format(n);
        else why.push(`${id}: oynatıcı ${r.playabilityStatus?.status || 'sayı yok'}`);
      } catch (e) { why.push(`${id}: oynatıcı ${e.message}`); }
    }));
    return out;
  }

  // The albums of a list's music videos, which its page leaves without one: the list's play
  // queue names each one's album when it has one (a live recording or a DJ set has none).
  async function queueAlbums(playlistId, want, pages) {
    const out = {};
    const base = { isAudioOnly: true, enablePersistentPlaylistPanel: true };
    const r = await api('next', Object.assign({ playlistId: plId(playlistId) }, base));
    let rows = panelRows(r.contents);
    let token = panelToken(r);
    for (let page = 0; page < pages; page++) {
      for (const { p } of rows) {
        if (!want.has(p.videoId)) continue;
        const album = albumLink(p.longBylineText?.runs);
        if (album) { out[p.videoId] = album; want.delete(p.videoId); }
      }
      if (!want.size || !token) break;
      let c;
      try { c = await api('next', base, ctokenQuery(token)); } catch (e) { break; }
      rows = panelRows(c.continuationContents);
      const next = panelToken(c.continuationContents);
      token = next === token ? null : next;
    }
    return out;
  }

  // Play counts of a playlist's songs from the same list on YouTube, whose rows carry the
  // views that YouTube Music's playlist page leaves out: page by page until every one in
  // `want` is found (or, with no `want`, all of the first `pages` pages).
  async function webPlays(playlistId, want, pages) {
    const out = {};
    let r = await webApi('browse', { browseId: 'VL' + plId(playlistId) });
    for (let page = 0; page < pages && r; page++) {
      (function walk(n) {
        if (!n || typeof n !== 'object') return;
        if (Array.isArray(n)) { n.forEach(walk); return; }
        const pv = n.playlistVideoRenderer;
        const lv = n.lockupViewModel;
        let id = null, info = '';
        if (pv && pv.videoId) { id = pv.videoId; info = text(pv.videoInfo); }
        else if (lv && lv.contentId) {
          id = lv.contentId;
          const rows = findKey(lv, 'metadataRows') || [];
          info = rows.flatMap((row) => (row.metadataParts || []).map((x) => x.text?.content || '')).join(' • ');
        }
        if (id) {
          const part = info.split(/\s*•\s*/).find((t) => PLAYS.test(t));
          if (part && !(id in out) && (!want || want.has(id))) out[id] = playNumber(part);
          return;
        }
        for (const k in n) { if (!SKIP.has(k)) walk(n[k]); }
      })(r);
      if (want && [...want].every((v) => v in out)) break;
      const token = ytNextToken(r);
      if (!token) break;
      try { r = await webApi('browse', { continuation: token }); } catch (e) { break; }
    }
    return out;
  }


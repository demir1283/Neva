// Generated from Tools/bridge/*.js — YouTube Music's data API, run by the app in its own
// JavaScriptCore context (NativeCore). No web page is involved.

enum BridgeScript {
    static let source: String = #"""
// The data script the app runs in its own JavaScriptCore context (NativeCore). It is one
// function, kept in parts that Tools/gen-bridge.sh joins in file-name order into
// Sources/Neva/Engine/BridgeScript.swift (the tests join them the same way), so a part
// isn't a script on its own: this one opens the function, 50-commands.js closes it.
// This part: HTTP through the app, ids, text and thumbnail helpers.
(() => {
  'use strict';
  if (window.__ytmusic) return;

  // Runs inside the app's own JavaScript engine (JavaScriptCore) — there is no web
  // page. The app supplies HTTP (with the account's cookies) through __nativeHttp.
  const location = { origin: 'https://music.youtube.com', hostname: 'music.youtube.com' };
  const http = (url, method, headers, body, auth) => new Promise((resolve, reject) => {
    // auth: the origin to sign the request for ('' = no Authorization header).
    window.__nativeHttp(url, method, JSON.stringify(headers || {}), body || '', auth || '',
      (status, text) => resolve({ status, body: text }), (m) => reject(new Error(String(m))));
  });

  // ───────────────────────────── helpers ─────────────────────────────
  const SALT = Math.random().toString(36).slice(2, 7);
  let counter = 0;
  // The app's own language, for the few messages written here (set by bootstrap).
  let uiTurkish = true;
  let uiLang = 'tr';
  let uiPhrases = {};
  // A message of this script in the app's language; {0}, {1} are the values' places.
  const say = (tr, en, ...values) => (uiTurkish ? tr : (uiPhrases[en] || en))
    .replace(/\{(\d)\}/g, (m, i) => (values[i] == null ? m : String(values[i])));
  const nextId = (p) => `${p}${SALT}${++counter}`;
  const num = (x) => (Number.isFinite(x) ? x : 0);

  const rawText = (t) => {
    if (!t) return '';
    if (typeof t === 'string') return t;
    if (t.simpleText != null) return String(t.simpleText);
    if (Array.isArray(t.runs)) return t.runs.map((r) => r.text || '').join('');
    return '';
  };
  // YouTube's Turkish says "Oynatma listesi" where the app (and YouTube Music) say "Çalma
  // listesi": one word for playlists throughout.
  const text = (t) => {
    const s = rawText(t);
    return uiTurkish && s.includes('ynatma liste') ? s.replace(/Oynatma liste/g, 'Çalma liste').replace(/oynatma liste/g, 'çalma liste') : s;
  };

  const SKIP = new Set(['responseContext', 'frameworkUpdates', 'trackingParams', 'clickTrackingParams']);

  function findKey(obj, key, depth = 0) {
    if (!obj || typeof obj !== 'object' || depth > 45) return null;
    if (Array.isArray(obj)) {
      for (const x of obj) { const r = findKey(x, key, depth + 1); if (r) return r; }
      return null;
    }
    if (Object.prototype.hasOwnProperty.call(obj, key)) return obj[key];
    for (const k in obj) {
      if (SKIP.has(k)) continue;
      const r = findKey(obj[k], key, depth + 1);
      if (r) return r;
    }
    return null;
  }

  function upgradeThumb(url, size = 544) {
    if (!url) return null;
    if (url.startsWith('//')) url = 'https:' + url;
    if (/googleusercontent\.com|ggpht\.com/.test(url)) {
      url = url.replace(/=w\d+-h\d+/, `=w${size}-h${size}`).replace(/=s\d+/, `=s${size}`);
    }
    return url;
  }

  // The kinds of parts an answer has ("messageRenderer" …), each once, at most `most`.
  function partNames(root, most = 14) {
    const names = new Set();
    (function walk(n, d) {
      if (!n || typeof n !== 'object' || d > 40 || names.size >= most) return;
      for (const k in n) {
        if (/Renderer$|ViewModel$/.test(k) && names.size < most) names.add(k);
        walk(n[k], d + 1);
      }
    })(root, 0);
    return [...names];
  }

  function bestThumb(obj, size = 544) {
    const t = findKey(obj, 'thumbnails');
    if (!Array.isArray(t) || !t.length) return null;
    const last = t[t.length - 1];
    let url = last.url || null;
    if (!url) return null;
    if (url.startsWith('//')) url = 'https:' + url;
    if (last.width && last.height && last.width === last.height && last.width < size) url = upgradeThumb(url, size);
    return url;
  }

  // ── Part 10: YouTube Music's renderers read into the app's shapes: items, rows,
  // page headers, library and subscription state. ──

  const PT = {
    MUSIC_PAGE_TYPE_ALBUM: 'album',
    MUSIC_PAGE_TYPE_AUDIOBOOK: 'album',
    MUSIC_PAGE_TYPE_PLAYLIST: 'playlist',
    MUSIC_PAGE_TYPE_ARTIST: 'artist',
    MUSIC_PAGE_TYPE_USER_CHANNEL: 'artist',
    MUSIC_PAGE_TYPE_LIBRARY_ARTIST: 'artist',
    MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE: 'podcast',
    MUSIC_PAGE_TYPE_NON_MUSIC_AUDIO_TRACK_PAGE: 'episode',
  };

  const pageTypeOf = (ep) =>
    ep?.browseEndpoint?.browseEndpointContextSupportedConfigs?.browseEndpointContextMusicConfig?.pageType || '';

  function videoKind(we) {
    const t = we?.watchEndpointMusicSupportedConfigs?.watchEndpointMusicConfig?.musicVideoType || '';
    if (t.includes('ATV')) return 'song';
    if (t.includes('PODCAST')) return 'episode';
    if (t) return 'video';
    return 'song';
  }

  const fixArtistId = (id) => (id && id.startsWith('MPLA') ? id.slice(4) : id);

  function links(runs) {
    const out = [];
    for (const r of runs || []) {
      const be = r.navigationEndpoint?.browseEndpoint;
      if (!be?.browseId) continue;
      if (PT[pageTypeOf({ browseEndpoint: be })] === 'artist') out.push({ name: r.text || '', id: fixArtistId(be.browseId) });
    }
    return out;
  }

  function albumLink(runs) {
    for (const r of runs || []) {
      const be = r.navigationEndpoint?.browseEndpoint;
      if (be?.browseId && PT[pageTypeOf({ browseEndpoint: be })] === 'album') return { name: r.text || '', id: be.browseId };
    }
    return null;
  }

  function findEndpoint(obj) {
    const w = findKey(obj, 'watchEndpoint');
    if (w) return { watchEndpoint: w };
    const wp = findKey(obj, 'watchPlaylistEndpoint');
    if (wp) return { watchPlaylistEndpoint: wp };
    return null;
  }

  const clean = (ep) => {
    if (!ep) return null;
    if (ep.watchEndpoint) return JSON.stringify({ watchEndpoint: ep.watchEndpoint });
    if (ep.watchPlaylistEndpoint) return JSON.stringify({ watchPlaylistEndpoint: ep.watchPlaylistEndpoint });
    return null;
  };

  function mk(o) {
    return Object.assign({
      uid: nextId('i'), kind: 'unknown', title: '', subtitle: '', thumbnail: null,
      videoId: null, browseId: null, params: null, playlistId: null,
      artists: [], album: null, duration: null, explicit: false,
      play: null, wide: false, color: null, setVideoId: null, plays: null,
    }, o);
  }

  function setBrowse(it, be, pt) {
    it.kind = PT[pt] || 'unknown';
    let id = be.browseId || null;
    if (pt === 'MUSIC_PAGE_TYPE_LIBRARY_ARTIST') id = fixArtistId(id);
    it.browseId = id;
    it.params = be.params || null;
    if (it.kind === 'playlist' && id && id.startsWith('VL')) it.playlistId = id.slice(2);
  }

  const isExplicit = (badges) =>
    !!(badges || []).some((b) => b.musicInlineBadgeRenderer?.icon?.iconType === 'MUSIC_EXPLICIT_BADGE');

  const DUR = /^\d{1,2}:\d{2}(:\d{2})?$/;

  // ───────────────────────────── item parsers ─────────────────────────────
  function parseTwoRow(r) {
    const nav = r.navigationEndpoint || {};
    const titleRuns = r.title?.runs || [];
    const be = nav.browseEndpoint || titleRuns[0]?.navigationEndpoint?.browseEndpoint;
    const playEp = r.thumbnailOverlay?.musicItemThumbnailOverlayRenderer?.content?.musicPlayButtonRenderer?.playNavigationEndpoint || null;
    const it = mk({
      title: text(r.title),
      subtitle: text(r.subtitle),
      thumbnail: bestThumb(r.thumbnailRenderer),
      artists: links(r.subtitle?.runs),
      wide: String(r.aspectRatio || '').includes('16_9'),
      explicit: isExplicit(r.subtitleBadges),
    });
    if (nav.watchEndpoint) {
      it.kind = videoKind(nav.watchEndpoint);
      it.videoId = nav.watchEndpoint.videoId || null;
      it.playlistId = nav.watchEndpoint.playlistId || null;
      it.play = clean({ watchEndpoint: nav.watchEndpoint });
    } else if (be) {
      setBrowse(it, be, pageTypeOf({ browseEndpoint: be }));
      it.play = clean(playEp);
      asEpisode(it, playEp);
    }
    return it;
  }

  // Podcast / long-form episodes link to an episode page ("MPED…"), which has nothing to
  // show; they are really videos, so make them play directly.
  function asEpisode(it, playEp) {
    const id = it.browseId || '';
    if (it.kind !== 'episode' && !id.startsWith('MPED')) return;
    const vid = playEp?.watchEndpoint?.videoId || (id.startsWith('MPED') ? id.slice(4) : null);
    if (!vid) return;
    it.kind = 'episode';
    it.videoId = vid;
    it.browseId = null;
    it.play = clean(playEp?.watchEndpoint ? playEp : { watchEndpoint: { videoId: vid } });
  }

  function parseListItem(r) {
    const cols = (r.flexColumns || []).map((c) => c.musicResponsiveListItemFlexColumnRenderer?.text?.runs || []);
    const titleRuns = cols[0] || [];
    const rest = cols.slice(1).flat();
    const fixed = (r.fixedColumns || []).map((c) => text(c.musicResponsiveListItemFixedColumnRenderer?.text)).filter(Boolean);
    const playEp = r.overlay?.musicItemThumbnailOverlayRenderer?.content?.musicPlayButtonRenderer?.playNavigationEndpoint || null;
    const titleNav = titleRuns[0]?.navigationEndpoint;
    const watch = playEp?.watchEndpoint || titleNav?.watchEndpoint || null;
    const videoId = r.playlistItemData?.videoId || watch?.videoId || null;
    const setVideoId = r.playlistItemData?.playlistSetVideoId || null;

    const it = mk({
      title: titleRuns.map((x) => x.text || '').join(''),
      thumbnail: bestThumb(r.thumbnail, 226),
      artists: links(rest),
      album: albumLink(rest),
      explicit: isExplicit(r.badges),
      setVideoId,
    });

    let dur = fixed.find((t) => DUR.test(t)) || null;
    if (!dur) dur = rest.map((x) => (x.text || '').trim()).find((t) => DUR.test(t)) || null;
    it.duration = dur;

    if (videoId) {
      it.kind = videoKind(watch);
      it.videoId = videoId;
      it.playlistId = watch?.playlistId || null;
      it.play = clean(playEp?.watchEndpoint ? playEp : { watchEndpoint: watch || { videoId } });
    } else {
      const be = r.navigationEndpoint?.browseEndpoint || titleNav?.browseEndpoint;
      if (be) setBrowse(it, be, pageTypeOf({ browseEndpoint: be }));
      it.play = clean(playEp);
      asEpisode(it, playEp);
    }

    const parts = [];
    for (const c of cols.slice(1)) {
      const t = c.map((x) => x.text || '').join('').trim();
      if (t && !DUR.test(t)) parts.push(t);
    }
    it.subtitle = parts.join(' • ').replace(/\s*•\s*\d{1,2}:\d{2}(:\d{2})?\s*$/, '');
    // "4,3 Mn dinlenme" (album pages): the count on its own, for the Plays column.
    const counted = it.subtitle.split(' • ').find((t) => PLAYS.test(t));
    if (counted) it.plays = playNumber(counted);
    return it;
  }

  // A play / view count's words, in the app's languages: "4,3 Mn dinlenme", "12 B görüntüleme",
  // "3 M de vues", "1,2 тыс. просмотров", "12万 回再生", "조회수 1.2만회".
  const COUNT_WORDS = 'dinlenme|görüntüleme|izlenme|plays?|views?|aufrufe?|wiedergaben?|visualizaciones|visualización|vistas?'
    + '|reproducciones|reproducción|vues?|lectures?|écoutes?|visualizzazion[ei]|riproduzion[ei]|visualizações|visualização'
    + '|reproduções|reprodução|просмотр(?:а|ов)?|прослушивани[йея]|воспроизведени[йея]';
  const CJK_COUNT = '回?(?:再生|視聴)|회(?: (?:재생|시청))?';
  const PLAYS = new RegExp(`\\d.*(?:(?<![\\p{L}])(?:${COUNT_WORDS})(?![\\p{L}])|(?:${CJK_COUNT}))|^(?:조회수|재생수?)\\s*\\d`, 'iu');
  const playNumber = (t) => t.replace(/^\s*(?:조회수|재생수?)\s*/, '')
    .replace(new RegExp(`\\s*(?:(?:de|di) )?(?:${COUNT_WORDS}|${CJK_COUNT})\\s*$`, 'iu'), '').trim();

  function parseNavButton(r) {
    const be = r.clickCommand?.browseEndpoint;
    const c = r.solid?.leftStripeColor;
    return mk({
      kind: 'category',
      title: text(r.buttonText),
      browseId: be?.browseId || null,
      params: be?.params || null,
      color: c != null ? '#' + ((Number(c) >>> 0) & 0xffffff).toString(16).padStart(6, '0') : null,
    });
  }

  function parseMultiRow(r) {
    const ep = r.onTap?.watchEndpoint ? { watchEndpoint: r.onTap.watchEndpoint } : findEndpoint(r.overlay);
    const it = mk({ kind: 'episode', title: text(r.title), subtitle: text(r.subtitle), thumbnail: bestThumb(r.thumbnail, 226) });
    if (ep?.watchEndpoint) { it.videoId = ep.watchEndpoint.videoId || null; it.play = clean(ep); }
    return it;
  }

  function parseCard(c) {
    const titleRun = c.title?.runs?.[0];
    const nav = titleRun?.navigationEndpoint || c.onTap || {};
    const it = mk({
      title: text(c.title),
      subtitle: text(c.subtitle),
      thumbnail: bestThumb(c.thumbnail, 544),
      artists: links(c.subtitle?.runs),
    });
    if (nav.watchEndpoint) {
      it.kind = videoKind(nav.watchEndpoint);
      it.videoId = nav.watchEndpoint.videoId || null;
      it.play = clean({ watchEndpoint: nav.watchEndpoint });
    } else if (nav.browseEndpoint) {
      setBrowse(it, nav.browseEndpoint, pageTypeOf(nav));
    }
    if (!it.play) {
      const p = findKey(c.thumbnailOverlay, 'playNavigationEndpoint') || findKey(c.buttons, 'playNavigationEndpoint');
      it.play = clean(p) || clean(findEndpoint(c.buttons));
    }
    return it;
  }

  function parseEntry(e) {
    if (!e || typeof e !== 'object') return null;
    if (e.musicTwoRowItemRenderer) return parseTwoRow(e.musicTwoRowItemRenderer);
    if (e.musicResponsiveListItemRenderer) return parseListItem(e.musicResponsiveListItemRenderer);
    if (e.musicNavigationButtonRenderer) return parseNavButton(e.musicNavigationButtonRenderer);
    if (e.musicMultiRowListItemRenderer) return parseMultiRow(e.musicMultiRowListItemRenderer);
    return null;
  }

  // ───────────────────────────── shelves ─────────────────────────────
  const SHELVES = new Set([
    'musicCarouselShelfRenderer', 'musicImmersiveCarouselShelfRenderer', 'musicShelfRenderer',
    'musicPlaylistShelfRenderer', 'gridRenderer', 'musicCardShelfRenderer',
  ]);

  function parseShelf(key, s) {
    const h = s.header || {};
    const hh = h.musicCarouselShelfBasicHeaderRenderer || h.musicImmersiveCarouselShelfBasicHeaderRenderer
      || h.gridHeaderRenderer || h.musicCardShelfHeaderBasicRenderer || {};
    const isCard = key === 'musicCardShelfRenderer';
    const title = isCard ? text(hh.title) : (text(hh.title) || text(s.title));
    const moreEp = hh.moreContentButton?.buttonRenderer?.navigationEndpoint || s.bottomEndpoint
      || hh.title?.runs?.[0]?.navigationEndpoint || (isCard ? null : s.title?.runs?.[0]?.navigationEndpoint) || null;

    const sec = {
      id: nextId('s'), title, strapline: text(hh.strapline) || null, layout: 'cards',
      items: [], more: null, continuation: null, top: null,
    };
    if (moreEp?.browseEndpoint?.browseId) {
      sec.more = { browseId: moreEp.browseEndpoint.browseId, params: moreEp.browseEndpoint.params || null, pageType: pageTypeOf(moreEp) || null, query: null };
    } else if (moreEp?.searchEndpoint) {
      sec.more = { browseId: null, params: moreEp.searchEndpoint.params || null, pageType: null, query: moreEp.searchEndpoint.query || null };
    }

    if (isCard) { sec.layout = 'top'; sec.top = parseCard(s); }

    const entries = s.contents || s.items || [];
    for (const e of entries) {
      if (e.continuationItemRenderer) {
        sec.continuation = e.continuationItemRenderer.continuationEndpoint?.continuationCommand?.token || null;
        continue;
      }
      const it = parseEntry(e);
      if (it) sec.items.push(it);
    }
    if (!sec.continuation) sec.continuation = s.continuations?.[0]?.nextContinuationData?.continuation || null;

    if (!isCard) {
      const first = entries.find((e) => !e.continuationItemRenderer) || {};
      if (first.musicResponsiveListItemRenderer || first.musicMultiRowListItemRenderer) sec.layout = 'list';
      else if (first.musicNavigationButtonRenderer) sec.layout = 'nav';
      else sec.layout = 'cards';
    }
    return sec;
  }

  function extractSections(root) {
    const out = [];
    (function walk(n, d) {
      if (!n || typeof n !== 'object' || d > 60) return;
      if (Array.isArray(n)) { for (const x of n) walk(x, d + 1); return; }
      for (const k in n) {
        if (SKIP.has(k)) continue;
        if (d === 0 && k === 'header') continue;
        if (SHELVES.has(k)) {
          const s = parseShelf(k, n[k]);
          if (s.items.length || s.top) out.push(s);
          continue;
        }
        walk(n[k], d + 1);
      }
    })(root, 0);
    return out;
  }

  function collectItems(root) {
    const out = [];
    (function walk(n, d) {
      if (!n || typeof n !== 'object' || d > 60) return;
      if (Array.isArray(n)) { for (const x of n) walk(x, d + 1); return; }
      if (n.musicResponsiveListItemRenderer || n.musicTwoRowItemRenderer || n.musicMultiRowListItemRenderer) {
        const it = parseEntry(n);
        if (it) out.push(it);
        return;
      }
      for (const k in n) { if (!SKIP.has(k)) walk(n[k], d + 1); }
    })(root, 0);
    return out;
  }

  function anyToken(root) {
    const c = findKey(root, 'continuationCommand');
    if (c?.token) return c.token;
    const n = findKey(root, 'nextContinuationData');
    return n?.continuation || null;
  }

  function sectionListToken(r) {
    const sl = findKey(r, 'sectionListContinuation') || findKey(r, 'sectionListRenderer');
    return sl?.continuations?.[0]?.nextContinuationData?.continuation || null;
  }

  function chipsOf(r) {
    const cc = findKey(r, 'chipCloudRenderer');
    const out = [];
    for (const c of cc?.chips || []) {
      const x = c.chipCloudChipRenderer;
      if (!x) continue;
      // The endpoint may sit in navigationEndpoint or in a select/deselect command.
      const se = x.navigationEndpoint?.searchEndpoint || findKey(x, 'searchEndpoint');
      const be = x.navigationEndpoint?.browseEndpoint || findKey(x, 'browseEndpoint');
      out.push({ title: text(x.text), params: se?.params || be?.params || null, browseId: be?.browseId || null, selected: !!x.isSelected });
    }
    return out;
  }

  function collectButtons(h) {
    const found = {};
    (function walk(n, d) {
      if (!n || typeof n !== 'object' || d > 25) return;
      if (Array.isArray(n)) { n.forEach((x) => walk(x, d + 1)); return; }
      if (n.musicPlayButtonRenderer?.playNavigationEndpoint && !found.PLAY_ARROW) {
        found.PLAY_ARROW = clean(n.musicPlayButtonRenderer.playNavigationEndpoint);
      }
      const icon = n.icon?.iconType;
      if (icon && !found[icon]) {
        const ep = n.navigationEndpoint || n.command || n.onTap || n.serviceEndpoint;
        const e = ep ? clean(ep.watchEndpoint || ep.watchPlaylistEndpoint ? ep : findEndpoint(ep)) : null;
        if (e) found[icon] = e;
      }
      for (const k in n) { if (!SKIP.has(k)) walk(n[k], d + 1); }
    })(h, 0);
    return found;
  }

  function parseHeader(resp) {
    const keys = ['musicResponsiveHeaderRenderer', 'musicDetailHeaderRenderer', 'musicImmersiveHeaderRenderer', 'musicVisualHeaderRenderer', 'musicHeaderRenderer'];
    let h = null, hk = null;
    for (const k of keys) { h = findKey(resp, k); if (h) { hk = k; break; } }
    if (!h) return null;
    const style = (hk === 'musicImmersiveHeaderRenderer' || hk === 'musicVisualHeaderRenderer') ? 'artist'
      : (hk === 'musicHeaderRenderer' ? 'plain' : 'collection');
    const btns = collectButtons(h);
    const sub = h.subscriptionButton?.subscribeButtonRenderer;
    return {
      style,
      title: text(h.title),
      subtitle: text(h.subtitle),
      secondSubtitle: text(h.secondSubtitle),
      strapline: text(h.straplineTextOne),
      description: text(h.description?.musicDescriptionShelfRenderer?.description) || text(h.description),
      // A podcast's header can come without its cover; the page's microformat has it.
      thumbnail: style === 'artist' ? bestThumb(h.thumbnail || h.foregroundThumbnail, 1200)
        : (bestThumb(h.thumbnail, 800) || bestThumb(findKey(resp, 'microformatDataRenderer')?.thumbnail, 800)),
      portrait: style === 'artist' && !bestThumb(h.thumbnail) ? true : null,
      strapThumb: bestThumb(h.straplineThumbnail, 96),
      subscribers: text(sub?.longSubscriberCountText) || text(sub?.subscriberCountText) || text(h.monthlyListenerCount) || '',
      play: btns.PLAY_ARROW || null,
      shuffle: btns.MUSIC_SHUFFLE || null,
      radio: btns.MIX || null,
      artists: links(h.straplineTextOne?.runs).concat(links(h.subtitle?.runs)),
      saved: librarySaved(h),
      ...subscription(sub),
      ...editInfo(resp),
    };
  }

  // Albums and others' playlists: whether the account keeps them in its library. The
  // header's save button is a toggle (LIBRARY_ADD ↔ LIBRARY_SAVED); some pages carry a
  // like button for the list instead. null: the page doesn't say.
  function librarySaved(h) {
    let saved = null;
    (function walk(n, d) {
      if (saved !== null || !n || typeof n !== 'object' || d > 25) return;
      if (Array.isArray(n)) { n.forEach((x) => walk(x, d + 1)); return; }
      const t = n.toggleButtonRenderer;
      if (t && /LIBRARY_(ADD|SAVED|REMOVE)/.test(`${t.defaultIcon?.iconType} ${t.toggledIcon?.iconType}`)) {
        saved = !!t.isToggled;
        return;
      }
      const l = n.likeButtonRenderer;
      if (l && l.target?.playlistId && l.likeStatus) { saved = l.likeStatus === 'LIKE'; return; }
      for (const k in n) { if (!SKIP.has(k)) walk(n[k], d + 1); }
    })(h, 0);
    return saved;
  }

  // Artist channels: whether the account is subscribed, and what (un)subscribing needs.
  function subscription(sub) {
    if (!sub) return { channelId: null, subscribed: null };
    return {
      channelId: sub.channelId || findKey(sub, 'channelIds')?.[0] || null,
      subscribed: !!sub.subscribed,
      subscriberShort: text(sub.shortSubscriberCountText) || text(sub.subscriberCountText) || null,
      subscribeParams: findKey(sub, 'subscribeEndpoint')?.params || null,
      unsubscribeParams: findKey(sub, 'unsubscribeEndpoint')?.params || null,
    };
  }

  // Playlists the account owns come with an edit header (name, description, privacy).
  function editInfo(resp) {
    const ed = findKey(resp, 'musicEditablePlaylistDetailHeaderRenderer');
    if (!ed) return { editable: false, privacy: null, playlistId: null, rawDescription: null };
    const eh = findKey(ed.editHeader || ed, 'musicPlaylistEditHeaderRenderer') || {};
    const playlistId = eh.playlistId || findKey(ed, 'playlistId') || null;
    return {
      editable: true,
      privacy: eh.privacy || null,
      playlistId: playlistId ? String(playlistId).replace(/^VL/, '') : null,
      rawDescription: text(eh.editDescription) || null,
    };
  }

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

  // ── Part 40: DJ set lists, from timestamps, numbered lists, comments and
  // 1001Tracklists. ──

  // ── Set lists ──
  // A long set's songs and where each starts, written as timestamps ("[12:34] Artist - Song",
  // "1:02:33 Song", "Song (45:10)"): at least three, each later than the one before.
  const STAMPS = /(?:^|[\s\[(])((?:\d{1,2}:)?\d{1,2}:\d{2})(?=$|[\s\])\-–—|.,:])/g;
  const seconds = (stamp) => stamp.split(':').map(Number).reduce((a, b) => a * 60 + b, 0);
  const songTitle = (s) => s.replace(/[\[(]?(?:\d{1,2}:)?\d{1,2}:\d{2}[\])]?/g, ' ')
    .replace(/^\s*(?:\d{1,3}[.)]|#\d{1,3})\s+/, '')
    .replace(/^[\s\-–—|:.•~>,;]+|[\s\-–—|:.•~<,;]+$/g, '')
    .replace(/\s{2,}/g, ' ').trim();
  // A line may hold several songs ("0:00 One 3:45 Two 7:30 Three", or "One 0:00, Two 3:45"):
  // each timestamp starts (or ends) a song. A range
  // ("12:34 - 15:20 Song") is one song, at its first time.
  function stampedParts(line) {
    const hits = [...line.matchAll(STAMPS)].map((m) => {
      const at = m.index + m[0].indexOf(m[1]);
      return { t: seconds(m[1]), at, end: at + m[1].length };
    });
    if (hits.length <= 1) {
      return hits.length ? [{ t: hits[0].t, title: songTitle(line) }] : [];
    }
    // Words after the last time: the times come before their songs (anything before the
    // first, such as "Tracklist:", is left out); none: each song comes before its time.
    const leading = !!songTitle(line.slice(hits[hits.length - 1].end));
    const out = [];
    let carried = null;
    hits.forEach((h, i) => {
      const piece = leading ? line.slice(h.at, i + 1 < hits.length ? hits[i + 1].at : line.length)
                            : line.slice(i ? hits[i - 1].end : 0, h.end);
      const title = songTitle(piece);
      const t = carried ?? h.t;
      if (!title) { if (leading && carried == null) carried = h.t; return; }
      carried = null;
      out.push({ t, title });
    });
    return out;
  }
  function parseTracklist(textBlock, duration) {
    const out = [];
    for (const raw of String(textBlock || '').split(/\r?\n/)) {
      for (const e of stampedParts(raw.trim())) {
        if (e.title.length > 140) continue;     // a paragraph that mentions a time, not a song
        out.push(e);
      }
    }
    // Only a run that moves forward counts; a list that starts far in is no tracklist.
    const list = [];
    for (const e of out) {
      if (list.length && e.t <= list[list.length - 1].t) continue;
      if (duration && e.t > duration + 30) continue;
      list.push(e);
    }
    if (list.length < 3 || list[0].t > 15 * 60) return [];
    return list.map((e, i) => ({ t: e.t, title: e.title || say('Parça {0}', 'Track {0}', i + 1) }));
  }

  // "Provided to YouTube by <distributor>": the first line of an auto-generated song's
  // description, naming who delivered it to YouTube.
  function distributorOf(description) {
    const m = String(description || '').match(/Provided to YouTube by\s+([^\n\r]+)/i);
    return m ? m[1].trim().replace(/\s+/g, ' ') : null;
  }

  // ── 1001Tracklists ──
  // When YouTube itself has no list with times, the set is looked for on 1001Tracklists by
  // its YouTube address (as the site's own search does), and the list page found is read:
  // one search and one page per set, at most. Nothing of the account is sent there (its
  // cookies belong to YouTube's sites); when the site asks to slow down, it isn't asked
  // again for half an hour.
  const TL_BASE = 'https://www.1001tracklists.com';
  let tlPausedUntil = 0;
  const entities = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
  const unescapeHtml = (t) => String(t || '')
    .replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCodePoint(parseInt(h, 16)))
    .replace(/&#(\d+);/g, (_, d) => String.fromCodePoint(Number(d)))
    .replace(/&([a-z]+);/gi, (m, n) => entities[n.toLowerCase()] ?? m);
  const tlLimited = (res) => res.status === 429
    || /sent too many requests|captcha to unblock/i.test(res.body || '');

  // A list page's songs: each main row (not the parts of a mashup, not one playing
  // over another) with its name and, when someone has set it, the second it starts.
  function parseTlPage(html) {
    const out = [];
    const src = String(html || '');
    // Each row starts at a <div> whose classes include tlpItem (in any order, its id
    // before or after them) and runs to the next row or "Player N" heading.
    const starts = [...src.matchAll(/<div\b[^>]*\bclass="([^"]*)"[^>]*>/g)]
      .filter((m) => /\b(?:tlpItem|bItmH)\b/.test(m[1]))
      .map((m) => ({ at: m.index, cls: m[1], id: (m[0].match(/\bid="([^"]+)"/) || [])[1] || '' }));
    // The times the page's own player uses: a script block listing, for each row that has
    // one, its seconds and the id of the row's content ("cueValuesEntry.seconds = 1172; …
    // ids[0] = 'tlp6_content'"). Rows it leaves out have no time yet. The id is that of the
    // song's block inside the row (<div id="tlp6_content" itemprop="tracks">), which the
    // row itself (<div id="tlp_12852452" … data-trno="6">) only names by its number; older
    // pages gave the row that id.
    const cues = new Map();
    for (const m of src.matchAll(/cueValuesEntry\.seconds\s*=\s*([\d.]+)\s*;([\s\S]*?)cueValueData\.push/g)) {
      for (const id of m[2].matchAll(/ids\[\d+\]\s*=\s*'([^']+)'/g)) cues.set(id[1], Math.round(Number(m[1])));
    }
    for (let i = 0; i < starts.length; i++) {
      const { at, cls } = starts[i];
      if (!/\btlpItem\b/.test(cls) || !/\btlpTog\b/.test(cls) || /\b(?:con|tlpSubTog)\b/.test(cls)) continue;
      const row = src.slice(at, Math.min(i + 1 < starts.length ? starts[i + 1].at : src.length, at + 8000));
      let title = unescapeHtml((row.match(/<meta\s+itemprop="name"\s+content="([^"]*)"/) || [])[1] || '');
      if (!title) {
        const value = (row.match(/<span[^>]*class="[^"]*\btrackValue\b[^"]*"[^>]*>([\s\S]*?)<\/span>\s*(?:<\/|<span[^>]*class="[^"]*\b(?:trackStatus|trackLabel)\b)/) || [])[1] || '';
        title = unescapeHtml(value.replace(/<[^>]+>/g, ' ')).replace(/\s+/g, ' ')
          .replace(/\(\s+/g, '(').replace(/\s+\)/g, ')').trim();
      }
      if (!title) continue;
      let t = -1;
      if (cues.size) {
        const trno = (src.slice(at, at + 600).match(/^<div\b[^>]*\bdata-trno="(\d+)"/) || [])[1];
        const keys = [starts[i].id, trno != null ? `tlp${trno}_content` : null,
          ...[...row.matchAll(/\bid="(tlp\d+_content)"/g)].map((m) => m[1])];
        const key = keys.find((k) => k && cues.has(k));
        if (key) t = cues.get(key);
      } else {
        // No script block: the row's own hidden field, unless its visible cue box is empty
        // (nobody has said where this song starts).
        const cueValue = (row.match(/id="[^"]*_cue_seconds"[^>]*value="([\d.]*)"/) || row.match(/value="([\d.]*)"[^>]*id="[^"]*_cue_seconds"/) || [])[1];
        const shown = row.match(/<div[^>]*onclick="[^"]*toggleCue[^"]*"[^>]*>([\s\S]*?)<\/div>/);
        const unset = cueValue == null || (shown && !shown[1].replace(/<[^>]+>/g, '').trim());
        if (!unset) t = Math.round(Number(cueValue) || 0);
      }
      out.push({ t, title });
    }
    // Times must move forward; one that doesn't is dropped (the song stays, untimed).
    let last = -1;
    for (const e of out) {
      if (e.t >= 0 && e.t <= last && !(e.t === 0 && last < 0)) e.t = -1;
      if (e.t >= 0) last = e.t;
    }
    return out;
  }

  async function tracklistFrom1001(videoId, why) {
    if (Date.now() < tlPausedUntil) { why.push('1001TL: beklemede'); return null; }
    const pause = () => { tlPausedUntil = Date.now() + 30 * 60 * 1000; why.push('1001TL: yavaşla dedi, 30 dk ara'); return null; };
    const youtubeUrl = `https://www.youtube.com/watch?v=${videoId}`;
    let res;
    try {
      res = await http(`${TL_BASE}/search/result.php`, 'POST', {
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
        Origin: TL_BASE, Referer: `${TL_BASE}/search/`,
      }, `main_search=${encodeURIComponent(youtubeUrl)}&search_selection=9`, '');
    } catch (e) { why.push(`1001TL arama hatası: ${e.message}`); return null; }
    if (tlLimited(res)) return pause();
    // Any success counts (the site answers some pages with 206).
    const ok = (r) => r.status >= 200 && r.status < 300;
    if (!ok(res)) { why.push(`1001TL arama ${res.status}`); return null; }
    // The search may lead straight to the list page; otherwise its first result.
    let page = /class="tlpItem\b/.test(res.body) ? res.body : null;
    let href = null;
    if (!page) {
      href = (res.body.match(/href="(\/tracklist\/[^"\/]+\/[^"]*)"/) || [])[1] || null;
      if (!href) { why.push('1001TL: sonuç yok'); return null; }
      try { res = await http(TL_BASE + href, 'GET', { Referer: `${TL_BASE}/search/` }, '', ''); } catch (e) { why.push(`1001TL sayfa hatası: ${e.message}`); return null; }
      if (tlLimited(res)) return pause();
      if (!ok(res)) { why.push(`1001TL sayfa ${res.status}`); return null; }
      page = res.body;
      why.push(`1001TL sayfa ${res.status}, ${Math.round(page.length / 1024)} KB`);
    }
    // For a video it doesn't know, the site's search still answers with some list. The set's
    // own page has the video in it (its player's address): without that, it's another set.
    if (!page.includes(videoId)) { why.push('1001TL: bulunan liste bu videonun değil'); return null; }
    if (!href) {
      href = (page.match(/<link\s+rel="canonical"\s+href="https?:\/\/www\.1001tracklists\.com(\/tracklist\/[^"]+)"/) || [])[1] || null;
    }
    let entries = parseTlPage(page);
    const timed = entries.filter((e) => e.t >= 0).length;
    // Most songs without a start: the list in its order, numbered, without the few times.
    if (timed * 2 < entries.length) entries = entries.map((e) => ({ t: -1, title: e.title }));
    why.push(`1001TL: ${entries.length} şarkı, ${timed} zamanlı (betikte ${(page.match(/cueValuesEntry\.seconds/g) || []).length} zaman)`);
    if (entries.length < 3) {
      if (!entries.length) {
        // What the page held instead, for the log: a sign-in wall, a short page…
        const rows = (page.match(/class="[^"]*\btlpItem\b/g) || []).length;
        const login = /login-form|please log in/i.test(page);
        why.push(`1001TL: sayfada şarkı satırı yok (tlpItem ${rows}${login ? ', giriş istiyor' : ''})`);
        // A few counts, should the page change: where its songs and times went.
        const count = (re) => (page.match(re) || []).length;
        why.push(`1001TL işaretler: name ${count(/itemprop="name"/g)}, cue ${count(/_cue_seconds/g)}`);
      }
      return null;
    }
    return { entries, source: '1001tracklists', link: href ? TL_BASE + href : null };
  }

  // The next page of a video's comments (not a thread's replies): the last item of the list.
  function commentsNextToken(c) {
    for (const ep of c?.onResponseReceivedEndpoints || []) {
      const items = (ep.reloadContinuationItemsCommand || ep.appendContinuationItemsAction)?.continuationItems || [];
      const last = items[items.length - 1]?.continuationItemRenderer;
      const token = last && findKey(last, 'continuationCommand')?.token;
      if (token) return token;
    }
    return null;
  }

  // A set list without times, numbered in order ("001 - Song", "1. Song", "02) Song"), on
  // lines of its own or run together on one: at least five, counting up from 1. Each
  // entry's time is -1 (unknown), so the app shows the list without jumping or following.
  function parseNumberedList(textBlock) {
    const src = String(textBlock || '');
    const hits = [...src.matchAll(/(?:^|[\s>•|])0*(\d{1,3})\s*[-–—.)]\s+/g)]
      .map((m) => ({ n: Number(m[1]), start: m.index + (/^[\s>•|]/.test(m[0]) ? 1 : 0), end: m.index + m[0].length }));
    let best = [];
    for (let i = 0; i < hits.length; i++) {
      if (hits[i].n !== 1) continue;
      const run = [hits[i]];
      for (let j = i + 1; j < hits.length; j++) {
        if (hits[j].n === run[run.length - 1].n + 1) run.push(hits[j]);
      }
      if (run.length > best.length) best = run;
    }
    if (best.length < 5) return [];
    const out = best.map((h, k) => {
      const stop = k + 1 < best.length ? best[k + 1].start : src.length;
      let title = src.slice(h.end, stop).split(/\r?\n/)[0];
      title = title.replace(/^[\s\-–—|:.•~>,;]+|[\s\-–—|:.•~<,;]+$/g, '').replace(/\s{2,}/g, ' ').trim();
      return { t: -1, title };
    });
    // Titles of songs, not paragraphs.
    if (out.some((e) => !e.title || e.title.length > 140)) return [];
    return out;
  }

  // A set list of plain lines, neither timed nor numbered: under a heading ("Tracklist :",
  // "Set list", "Tracks:"), the lines that read "Artist - Song", one after another; five at
  // least. Without a heading, eight such lines in a row. Times are -1 (unknown).
  const LIST_HEADING = /^\W*(?:track\s*-?\s*list(?:ing)?|set\s*-?\s*list|tracks|tl)\b\s*[:：\-–—]?\s*/i;
  function parseLinedList(textBlock) {
    const lines = String(textBlock || '').split(/\r?\n/).map((l) => l.trim());
    const song = (l) => l.length > 2 && l.length <= 140 && /\S\s+[-–—]\s+\S/.test(l) && !/https?:|www\./i.test(l);
    const clean = (l) => l.replace(/^[\s•·\-–—*>|]+/, '').replace(/\s{2,}/g, ' ').trim();
    const runFrom = (start) => {
      const out = [];
      for (let i = start; i < lines.length; i++) {
        if (!lines[i]) { if (out.length) break; continue; }   // a blank line ends the list
        if (!song(clean(lines[i]))) break;
        out.push(clean(lines[i]));
      }
      return out;
    };
    let best = [];
    lines.forEach((l, i) => {
      const m = l.match(LIST_HEADING);
      if (!m) return;
      // The first song may sit on the heading's own line ("Tracklist : Artist - Song").
      const rest = clean(l.slice(m[0].length));
      const run = (rest && song(rest) ? [rest] : []).concat(rest && !song(rest) ? [] : runFrom(i + 1));
      if (run.length > best.length) best = run;
    });
    if (best.length < 5) {
      best = [];
      for (let i = 0; i < lines.length; i++) {
        const run = runFrom(i);
        if (run.length > best.length) best = run;
        if (run.length) i += run.length;
      }
      if (best.length < 8) return [];
    }
    return best.map((title) => ({ t: -1, title }));
  }

  // A set list without times: numbered, or plain lines under a heading.
  function parseUntimedList(textBlock) {
    const numbered = parseNumberedList(textBlock);
    return numbered.length ? numbered : parseLinedList(textBlock);
  }

  // The words of a comment, in either of YouTube's comment formats.
  function commentsOf(r) {
    const out = [];
    const muts = r?.frameworkUpdates?.entityBatchUpdate?.mutations || [];
    for (const m of muts) {
      const p = m.payload?.commentEntityPayload;
      if (p) out.push({ text: p.properties?.content?.content || '', author: p.author?.displayName || '' });
    }
    (function walk(n) {
      if (!n || typeof n !== 'object') return;
      if (Array.isArray(n)) { n.forEach(walk); return; }
      if (n.commentRenderer) {
        out.push({ text: text(n.commentRenderer.contentText), author: text(n.commentRenderer.authorText) });
        return;
      }
      for (const k in n) { if (!SKIP.has(k)) walk(n[k]); }
    })(r?.onResponseReceivedEndpoints || r);
    return out;
  }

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
"""#

    /// Evaluated before `source`: the one browser global the script expects.
    static let nativePrelude = "var window = globalThis;"
}

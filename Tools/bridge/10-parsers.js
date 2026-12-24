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


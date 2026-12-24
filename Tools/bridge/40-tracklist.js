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


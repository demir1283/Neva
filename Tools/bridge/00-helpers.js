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


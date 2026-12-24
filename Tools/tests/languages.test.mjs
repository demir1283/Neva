// Every text the app writes (M.t, M.count, Greeting's lines, the data script's messages) has
// its translation in Resources/lang, with the same values in it. A new text in the code
// fails here until each language has it.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
const languages = ['de', 'es', 'fr', 'it', 'pt', 'ru', 'ja', 'ko'];
const forms = { ru: 3, ja: 1, ko: 1 };

// Swift files, without the generated script.
const swift = readdirSync(join(root, 'Sources/Neva'), { recursive: true })
  .filter((f) => f.endsWith('.swift') && !f.endsWith('BridgeScript.swift'))
  .map((f) => readFileSync(join(root, 'Sources/Neva', f), 'utf8'));

// The Swift string that starts at s[i] ('"'), as Phrase writes it ("{0}" for a value), and
// where it ends.
function literal(s, i) {
  let out = '';
  let values = 0;
  for (i++; s[i] !== '"';) {
    if (s[i] === '\\' && s[i + 1] === '(') {
      let depth = 1;
      for (i += 2; depth;) {
        if (s[i] === '"') { i = literal(s, i).end; continue; }
        if (s[i] === '(') depth++;
        if (s[i] === ')') depth--;
        i++;
      }
      out += `{${values++}}`;
    } else if (s[i] === '\\') {
      out += { n: '\n', t: '\t' }[s[i + 1]] || s[i + 1];
      i += 2;
    } else out += s[i++];
  }
  return { text: out, end: i + 1 };
}

const phrases = new Set();
const counts = new Set();
for (const s of swift) {
  for (const m of s.matchAll(/\bM\.t\(\s*(?=")/g)) {
    const tr = literal(s, m.index + m[0].length);
    const comma = /^\s*,\s*(?=")/.exec(s.slice(tr.end));
    assert.ok(comma, `İki metin de yazılı olmalı: ${s.slice(m.index, m.index + 80)}`);
    phrases.add(literal(s, tr.end + comma[0].length).text);
  }
  for (const m of s.matchAll(/\bM\.count\([^"]*?"([^"]+)", "([^"]+)"\)/g)) counts.add(`${m[1]}|${m[2]}`);
  for (const m of s.matchAll(/\bLine\(tr: "(?:[^"\\]|\\.)*", en: "((?:[^"\\]|\\.)*)"/g)) phrases.add(m[1]);
}
phrases.delete('{0}');   // M.count alone

const bridge = new Set();
for (const f of readdirSync(join(root, 'Tools/bridge'))) {
  for (const m of readFileSync(join(root, 'Tools/bridge', f), 'utf8').matchAll(/\bsay\('(?:[^'\\]|\\.)*', '((?:[^'\\]|\\.)*)'/g)) bridge.add(m[1]);
}

const values = (t) => (t.match(/\{\d\}/g) || []).sort().join();

test('the texts are found in the code', () => {
  assert.ok(phrases.size > 400 && counts.size >= 2 && bridge.size >= 8);
});

for (const code of languages) {
  test(`${code}: every text is translated`, () => {
    const file = JSON.parse(readFileSync(join(root, `Resources/lang/${code}.json`), 'utf8'));
    for (const [kind, wanted] of [['phrases', phrases], ['bridge', bridge]]) {
      const have = file[kind];
      assert.deepEqual([...wanted].filter((k) => !have[k]?.trim()), [], `${kind}: eksik`);
      assert.deepEqual(Object.keys(have).filter((k) => !wanted.has(k)), [], `${kind}: kullanılmıyor`);
      for (const k of wanted) assert.equal(values(have[k]), values(k), `${kind}: ${k}`);
    }
    assert.deepEqual(Object.keys(file.counts).sort(), [...counts].sort());
    for (const f of Object.values(file.counts)) {
      assert.equal(f.length, forms[code] || 2);
      assert.ok(f.every((x) => x.includes('{0}')));
    }
  });
}

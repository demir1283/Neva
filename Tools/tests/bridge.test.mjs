// Tests for Tools/bridge/*.js, the script that reads YouTube Music's answers.
// Run with:  node --test Tools/tests/
// Each test loads the script afresh with a fake HTTP layer answering canned JSON.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

// The script's parts, joined in file-name order as Tools/gen-bridge.sh joins them.
const partsDir = new URL('../bridge/', import.meta.url);
const source = fs.readdirSync(partsDir).filter((f) => f.endsWith('.js')).sort()
  .map((f) => fs.readFileSync(new URL(f, partsDir), 'utf8')).join('');

function loadBridge(answer, cfg) {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  delete globalThis.ytcfg;
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => ok(200, JSON.stringify(answer));
  if (cfg) globalThis.ytcfg = { get: (k) => cfg[k] };
  (0, eval)(source);
  return globalThis.__ytmusic;
}

const loggedIn = {
  INNERTUBE_CONTEXT: { client: { clientName: 'WEB_REMIX', clientVersion: '1.2', hl: 'tr' } },
  LOGGED_IN: true,
  SESSION_INDEX: 0,
};

// --- Subscriptions feed: one card per upload, with every channel of a joint upload.

const listItem = (name, id) => ({ listItemViewModel: { title: { content: name },
  rendererContext: { commandContext: { onTap: { innertubeCommand: { browseEndpoint: { browseId: id } } } } } } });

const lockup = (vid, channelText, avatarCommand) => ({ lockupViewModel: {
  contentId: vid, contentType: 'LOCKUP_CONTENT_TYPE_VIDEO',
  contentImage: { thumbnailViewModel: { image: { sources: [{ url: `https://i.ytimg.com/vi/${vid}/hq.jpg` }] },
    overlays: [{ thumbnailOverlayBadgeViewModel: { thumbnailBadges: [{ thumbnailBadgeViewModel: { text: '3:45' } }] } }] } },
  metadata: { lockupMetadataViewModel: { title: { content: `Song ${vid}` },
    image: { decoratedAvatarViewModel: { avatar: { avatarViewModel: { image: { sources: [{ url: 'https://yt3/a' }] } } },
      rendererContext: { commandContext: { onTap: { innertubeCommand: avatarCommand } } } } },
    metadata: { contentMetadataViewModel: { metadataRows: [
      { metadataParts: [{ text: { content: channelText } }] },
      { metadataParts: [{ text: { content: '12 B görüntüleme' } }, { text: { content: '2 gün önce' } }] }] } } } } } });

const feed = { contents: { x: [
  lockup('aaaaaaaaaaa', 'ARTBAT ve Afterlife', { showDialogCommand: { panelLoadingStrategy: { inlineContent: { dialogViewModel: {
    customContent: { listViewModel: { listItems: [listItem('ARTBAT', 'UCartbat'), listItem('Afterlife', 'UCafter')] } } } } } } }),
  lockup('bbbbbbbbbbb', 'Tale Of Us ve Anyma', { showDialogCommand: { x: [
    { browseEndpoint: { browseId: 'UCtale' } }, { browseEndpoint: { browseId: 'UCanyma' } }] } }),
  lockup('ccccccccccc', 'Tomorrowland', { browseEndpoint: { browseId: 'UCtml' } }),
  { videoRenderer: { videoId: 'ddddddddddd', title: { runs: [{ text: 'Old style' }] }, lengthText: { simpleText: '4:00' },
    publishedTimeText: { simpleText: '3 gün önce' },
    ownerText: { runs: [
      { text: 'Solomun', navigationEndpoint: { browseEndpoint: { browseId: 'UCsol' } } },
      { text: ' ve ' },
      { text: 'Adam Port', navigationEndpoint: { browseEndpoint: { browseId: 'UCadam' } } }] } } },
] } };

async function subscriptions() {
  const bridge = loadBridge(feed, loggedIn);
  const r = JSON.parse(await bridge.call('ytSubscriptions', '{}'));
  return Object.fromEntries(r.items.map((v) => [v.item.videoId, v.item.artists]));
}

test('a joint upload names every channel, from its dialog', async () => {
  const byVideo = await subscriptions();
  assert.deepEqual(byVideo.aaaaaaaaaaa, [{ id: 'UCartbat', name: 'ARTBAT' }, { id: 'UCafter', name: 'Afterlife' }]);
});

test('a joint upload without names in its dialog takes them from the label', async () => {
  const byVideo = await subscriptions();
  assert.deepEqual(byVideo.bbbbbbbbbbb, [{ id: 'UCtale', name: 'Tale Of Us' }, { id: 'UCanyma', name: 'Anyma' }]);
});

test('a single channel stays one channel', async () => {
  const byVideo = await subscriptions();
  assert.deepEqual(byVideo.ccccccccccc, [{ id: 'UCtml', name: 'Tomorrowland' }]);
});

test('the older video layout links each channel of its owner line', async () => {
  const byVideo = await subscriptions();
  assert.deepEqual(byVideo.ddddddddddd, [{ id: 'UCsol', name: 'Solomun' }, { id: 'UCadam', name: 'Adam Port' }]);
});

// --- Start-up: the language picked in Settings is the one asked of YouTube.

const page = '<script>ytcfg.set({"INNERTUBE_CONTEXT":{"client":{"clientName":"WEB_REMIX","clientVersion":"1.2","hl":"tr","gl":"TR"}},"LOGGED_IN":true});</script>';

async function languageAfterBootstrap(forceLang, ui) {
  const bridge = loadBridge({});
  await bridge.call('bootstrap', JSON.stringify({ html: page, hasAuth: true, lang: 'tr', region: 'TR', forceLang, ui }));
  return globalThis.ytcfg.get('INNERTUBE_CONTEXT').client.hl;
}

test("without a chosen language YouTube's own stays", async () => {
  assert.equal(await languageAfterBootstrap('', 'tr'), 'tr');
});

test('a chosen language replaces it', async () => {
  assert.equal(await languageAfterBootstrap('en', 'en'), 'en');
});

// --- Player data: each song's loudness reaches the app (volume leveling).

test("each format's loudness and the song's overall loudness are passed on", async () => {
  const bridge = loadBridge({
    playabilityStatus: { status: 'OK' },
    videoDetails: { videoId: 'vvvvvvvvvvv', lengthSeconds: '200' },
    playerConfig: { audioConfig: { loudnessDb: 4.5 } },
    streamingData: { adaptiveFormats: [
      { itag: 141, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 260000, url: 'https://a', loudnessDb: 5.25 },
      { itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 130000, url: 'https://b' },
      { itag: 137, mimeType: 'video/mp4', bitrate: 4000000, url: 'https://v' },
    ] },
  }, loggedIn);
  const r = JSON.parse(await bridge.call('playerData', JSON.stringify({ videoId: 'vvvvvvvvvvv' })));
  assert.equal(r.loudnessDb, 4.5);
  assert.deepEqual(r.formats.map((f) => f.loudnessDb), [5.25, null]);
});

// --- Channel pictures: the channel's own avatar, not its banner.

test("a channel's photo is its avatar, asked for large", async () => {
  const bridge = loadBridge({
    metadata: { channelMetadataRenderer: { avatar: { thumbnails: [
      { url: 'https://yt3.ggpht.com/abc=s48-c-k-c0x00ffffff-no-rj' },
      { url: 'https://yt3.ggpht.com/abc=s176-c-k-c0x00ffffff-no-rj' }] } } },
    header: { pageHeaderRenderer: { banner: { imageBannerViewModel: { image: { sources: [{ url: 'https://yt3.ggpht.com/banner=w2560' }] } } } } },
  }, loggedIn);
  const r = JSON.parse(await bridge.call('channelPhotos', JSON.stringify({ ids: ['UCx'] })));
  assert.equal(r.UCx, 'https://yt3.ggpht.com/abc=s512-c-k-c0x00ffffff-no-rj');
});

test('channel pictures: a 429 leaves the rest for later', async () => {
  const bridge = loadBridge({}, loggedIn);
  const asked = [];
  let open = 0, most = 0;
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const id = JSON.parse(body).browseId;
    asked.push(id);
    most = Math.max(most, ++open);
    setTimeout(() => { open--; ok(id === 'UC5' ? 429 : 200, '{}'); }, 1);
  };
  const ids = Array.from({ length: 30 }, (_, i) => `UC${i}`);
  const r = JSON.parse(await bridge.call('channelPhotos', JSON.stringify({ ids })));
  assert.equal(most, 4);
  assert.ok(asked.length <= 9, `${asked.length} asked`);
  assert.equal(Number(r._busy), 30 - asked.length);
  assert.match(r._why, /429/);
  assert.ok(!('UC5' in r));
  assert.ok('UC0' in r);
});

test('channel pictures: all are read when YouTube answers', async () => {
  const bridge = loadBridge({ metadata: {} }, loggedIn);
  const ids = Array.from({ length: 12 }, (_, i) => `UC${i}`);
  const r = JSON.parse(await bridge.call('channelPhotos', JSON.stringify({ ids })));
  assert.deepEqual(Object.keys(r).sort(), ids.sort());
});

test('a channel without a picture is left empty', async () => {
  const bridge = loadBridge({ metadata: {} }, loggedIn);
  const r = JSON.parse(await bridge.call('channelPhotos', JSON.stringify({ ids: ['UCy'] })));
  assert.equal(r.UCy, null);
});

// --- Library: whether an album or someone else's playlist is kept, from its page's save button.

const albumPage = (toggled) => ({ contents: { x: { musicResponsiveHeaderRenderer: {
  title: { runs: [{ text: 'An Album' }] },
  buttons: [
    { toggleButtonRenderer: { isToggled: toggled, defaultIcon: { iconType: 'LIBRARY_ADD' }, toggledIcon: { iconType: 'LIBRARY_SAVED' } } },
  ] } } } });

test("an album page says whether it is in the library", async () => {
  for (const kept of [true, false]) {
    const bridge = loadBridge(albumPage(kept), loggedIn);
    const r = JSON.parse(await bridge.call('browse', JSON.stringify({ browseId: 'MPREb_x' })));
    assert.equal(r.header.saved, kept);
  }
});

test("a page without a save button leaves it unknown", async () => {
  const bridge = loadBridge({ contents: { x: { musicResponsiveHeaderRenderer: { title: { runs: [{ text: 'A' }] } } } } }, loggedIn);
  const r = JSON.parse(await bridge.call('browse', JSON.stringify({ browseId: 'VLPLx' })));
  assert.equal(r.header.saved, null);
});

// --- Podcasts: a show page that comes back empty is read as the playlist of its episodes.

test("an empty podcast page falls back to its episodes' playlist", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const asked = [];
  const episodes = { header: { musicResponsiveHeaderRenderer: { title: { runs: [{ text: 'A Show' }] } } },
    contents: { x: { musicShelfRenderer: { contents: [1, 2].map((n) => ({ musicResponsiveListItemRenderer: {
      playlistItemData: { videoId: `episode000${n}` },
      flexColumns: [{ musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: `Episode ${n}` }] } } }] } })) } } } };
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const b = JSON.parse(body || '{}');
    if (!url.includes('/browse')) { ok(200, '{}'); return; }
    asked.push(b.browseId + (b.params ? '+params' : ''));
    ok(200, JSON.stringify(b.browseId === 'VLPLshow' ? episodes : { microformat: { microformatDataRenderer: {} } }));
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('browse', JSON.stringify({ browseId: 'MPSPPLshow', params: 'p' })));
  assert.deepEqual(asked, ['MPSPPLshow+params', 'MPSPPLshow', 'VLPLshow']);
  assert.equal(r.header.title, 'A Show');
  assert.deepEqual(r.sections[0].items.map((i) => i.videoId), ['episode0001', 'episode0002']);
});

test("a podcast without a cover in its header takes the page's microformat picture", async () => {
  const bridge = loadBridge({
    header: { musicResponsiveHeaderRenderer: { title: { runs: [{ text: 'A Show' }] } } },
    microformat: { microformatDataRenderer: { thumbnail: { thumbnails: [{ url: 'https://yt3/show=s544', width: 544, height: 544 }] } } },
    contents: { x: { musicShelfRenderer: { contents: [{ musicResponsiveListItemRenderer: {
      playlistItemData: { videoId: 'episode0001' },
      flexColumns: [{ musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Episode' }] } } }] } }] } } },
  }, loggedIn);
  const r = JSON.parse(await bridge.call('browse', JSON.stringify({ browseId: 'MPSPPLshow' })));
  assert.ok(r.header.thumbnail.startsWith('https://yt3/show'));
});

test('a podcast is kept in the library by its episodes playlist', async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const bodies = [];
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => { bodies.push([url, JSON.parse(body || '{}')]); ok(200, '{}'); };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  await globalThis.__ytmusic.call('saveToLibrary', JSON.stringify({ browseId: 'MPSPPLshow', playlistId: '', play: '', on: true }));
  const like = bodies.find(([url]) => url.includes('like/like'));
  assert.equal(like[1].target.playlistId, 'PLshow');
});

// --- Lengths: episodes' lengths come from the list's play queue, across its pages.

test("missing lengths are read from the list's play queue", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const row = (v, l) => ({ playlistPanelVideoRenderer: { videoId: v, lengthText: { runs: [{ text: l }] } } });
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const page = url.includes('ctoken') || url.includes('continuation')
      ? { continuationContents: { playlistPanelContinuation: { contents: [row('bbbbbbbbbbb', '3:26:23')] } } }
      : { contents: { x: { playlistPanelRenderer: { contents: [row('aaaaaaaaaaa', '1:02:03')],
          continuations: [{ nextContinuationData: { continuation: 'more' } }] } } } };
    ok(200, JSON.stringify(page));
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('lengths',
    JSON.stringify({ playlistId: 'PLshow', videoIds: ['aaaaaaaaaaa', 'bbbbbbbbbbb'] })));
  assert.deepEqual(r, { aaaaaaaaaaa: '1:02:03', bbbbbbbbbbb: '3:26:23' });
});

test("a podcast's page comes with its episodes' lengths", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const page = { header: { musicResponsiveHeaderRenderer: { title: { runs: [{ text: 'A Show' }] } } },
    contents: { x: { musicShelfRenderer: { contents: [{ musicResponsiveListItemRenderer: {
      playlistItemData: { videoId: 'aaaaaaaaaaa' },
      flexColumns: [{ musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Episode' }] } } }] } }] } } } };
  const queue = { contents: { x: { playlistPanelRenderer: { contents: [
    { playlistPanelVideoRenderer: { videoId: 'aaaaaaaaaaa', lengthText: { runs: [{ text: '2:25:28' }] } } }] } } } };
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => ok(200, JSON.stringify(url.includes('/next') ? queue : page));
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('browse', JSON.stringify({ browseId: 'MPSPPLshow' })));
  assert.equal(r.sections[0].items[0].duration, '2:25:28');
});

// --- Links: what YouTube says a link leads to.

test('a channel handle link resolves to its page', async () => {
  const bridge = loadBridge({ endpoint: { browseEndpoint: { browseId: 'UCchannel',
    browseEndpointContextSupportedConfigs: { browseEndpointContextMusicConfig: { pageType: 'MUSIC_PAGE_TYPE_ARTIST' } } } } }, loggedIn);
  const r = JSON.parse(await bridge.call('resolveLink', JSON.stringify({ url: 'https://www.youtube.com/@someone' })));
  assert.deepEqual(r, { browseId: 'UCchannel', pageType: 'MUSIC_PAGE_TYPE_ARTIST' });
});

test('a video link resolves to the video', async () => {
  const bridge = loadBridge({ endpoint: { watchEndpoint: { videoId: 'aaaaaaaaaaa' } } }, loggedIn);
  const r = JSON.parse(await bridge.call('resolveLink', JSON.stringify({ url: 'https://youtube.com/x' })));
  assert.deepEqual(r, { videoId: 'aaaaaaaaaaa', playlistId: null });
});

// --- Play counts: on album rows, and for playlists from the same list on YouTube.

test("an album row's play count is kept on its own", async () => {
  const bridge = loadBridge({ contents: { x: { musicShelfRenderer: { contents: [{ musicResponsiveListItemRenderer: {
    playlistItemData: { videoId: 'aaaaaaaaaaa' },
    flexColumns: [
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Song' }] } } },
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Justice' }] } } },
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: '4,3 Mn dinlenme' }] } } }] } }] } } } }, loggedIn);
  const r = JSON.parse(await bridge.call('browse', JSON.stringify({ browseId: 'MPREb_x' })));
  assert.equal(r.sections[0].items[0].plays, '4,3 Mn');
});

test("a playlist's play counts come from the same list on YouTube", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const page = { contents: { x: { musicShelfRenderer: { contents: [{ musicResponsiveListItemRenderer: {
    playlistItemData: { videoId: 'aaaaaaaaaaa' },
    flexColumns: [{ musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Song' }] } } }] } }] } } } };
  const web = { contents: { x: { playlistVideoRenderer: { videoId: 'aaaaaaaaaaa',
    videoInfo: { runs: [{ text: '12 Mn görüntüleme' }, { text: ' • ' }, { text: '2 yıl önce' }] } } } } };
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) =>
    ok(200, JSON.stringify(url.includes('music.youtube.com') ? page : web));
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('browse', JSON.stringify({ browseId: 'VLPLlist' })));
  assert.equal(r.sections[0].items[0].plays, '12 Mn');
});

test("an album's songs by other artists get links to them from the album's queue", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const page = { contents: { x: { musicShelfRenderer: { contents: [{ musicResponsiveListItemRenderer: {
    playlistItemData: { videoId: 'aaaaaaaaaaa' },
    overlay: { musicItemThumbnailOverlayRenderer: { content: { musicPlayButtonRenderer: { playNavigationEndpoint: {
      watchEndpoint: { videoId: 'aaaaaaaaaaa', playlistId: 'OLAK5uy_album' } } } } } },
    flexColumns: [
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Song' }] } } },
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Justice' }] } } },
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: '4,3 Mn dinlenme' }] } } }] } }] } } } };
  const artistRun = { text: 'Justice', navigationEndpoint: { browseEndpoint: { browseId: 'UCjustice',
    browseEndpointContextSupportedConfigs: { browseEndpointContextMusicConfig: { pageType: 'MUSIC_PAGE_TYPE_ARTIST' } } } } };
  const queue = { contents: { x: { playlistPanelRenderer: { contents: [
    { playlistPanelVideoRenderer: { videoId: 'aaaaaaaaaaa', longBylineText: { runs: [artistRun] } } }] } } } };
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => ok(200, JSON.stringify(url.includes('/next') ? queue : page));
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('browse', JSON.stringify({ browseId: 'MPREb_x' })));
  assert.deepEqual(r.sections[0].items[0].artists, [{ name: 'Justice', id: 'UCjustice' }]);
});

test("an artist's top songs get their lengths from the list's queue when its page has none", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const song = { musicResponsiveListItemRenderer: { playlistItemData: { videoId: 'aaaaaaaaaaa' },
    flexColumns: [{ musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Song' }] } } }] } };
  const artist = { contents: { x: { musicShelfRenderer: { contents: [song],
    bottomEndpoint: { browseEndpoint: { browseId: 'VLPLtop' } },
    title: { runs: [{ text: 'Top songs', navigationEndpoint: { browseEndpoint: { browseId: 'VLPLtop' } } }] } } } } };
  const queue = { contents: { x: { playlistPanelRenderer: { contents: [
    { playlistPanelVideoRenderer: { videoId: 'aaaaaaaaaaa', lengthText: { runs: [{ text: '4:25' }] } } }] } } } };
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const b = JSON.parse(body || '{}');
    if (url.includes('/next')) return ok(200, JSON.stringify(queue));
    ok(200, JSON.stringify(b.browseId === 'VLPLtop' ? { contents: { x: { musicShelfRenderer: { contents: [song] } } } } : artist));
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('browse', JSON.stringify({ browseId: 'UCartist' })));
  const item = r.sections.flatMap((s) => s.items).find((i) => i.videoId === 'aaaaaaaaaaa');
  assert.equal(item.duration, '4:25');
});

test("a song the list on YouTube shows no count for gets its own view count", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) =>
    ok(200, JSON.stringify(url.includes('/player') ? { videoDetails: { viewCount: '1612345678' } } : { contents: {} }));
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('playCounts',
    JSON.stringify({ playlistId: 'OLAK5uy_album', videoIds: ['aaaaaaaaaaa'] })));
  assert.match(r.aaaaaaaaaaa, /^1[,.]6\s?(Mr|B)$/);
});

test("a view count is read from the watch page first", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => ok(200, JSON.stringify(url.includes('/next')
    ? { contents: { x: { videoViewCountRenderer: { shortViewCount: { simpleText: '1,6 Mr görüntüleme' } } } } }
    : { contents: {} }));
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('playCounts',
    JSON.stringify({ playlistId: 'OLAK5uy_album', videoIds: ['aaaaaaaaaaa'] })));
  assert.equal(r.aaaaaaaaaaa, '1,6 Mr');
});

test("a playlist's music videos get their albums from its queue", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const page = { contents: { x: { musicShelfRenderer: { contents: [{ musicResponsiveListItemRenderer: {
    playlistItemData: { videoId: 'aaaaaaaaaaa' },
    flexColumns: [{ musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'Song' }] } } }] } }] } } } };
  const albumRun = { text: 'An Album', navigationEndpoint: { browseEndpoint: { browseId: 'MPREb_album',
    browseEndpointContextSupportedConfigs: { browseEndpointContextMusicConfig: { pageType: 'MUSIC_PAGE_TYPE_ALBUM' } } } } };
  const queue = { contents: { x: { playlistPanelRenderer: { contents: [
    { playlistPanelVideoRenderer: { videoId: 'aaaaaaaaaaa', longBylineText: { runs: [{ text: 'Artist' }, { text: ' • ' }, albumRun] } } }] } } } };
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    if (!url.includes('music.youtube.com')) return ok(200, '{}');
    ok(200, JSON.stringify(url.includes('/next') ? queue : page));
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('browse', JSON.stringify({ browseId: 'VLPLlist' })));
  assert.deepEqual(r.sections[0].items[0].album, { name: 'An Album', id: 'MPREb_album' });
});

test("a song's play count comes from its own release's page", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const albumRun = { text: 'One Kiss', navigationEndpoint: { browseEndpoint: { browseId: 'MPREb_single',
    browseEndpointContextSupportedConfigs: { browseEndpointContextMusicConfig: { pageType: 'MUSIC_PAGE_TYPE_ALBUM' } } } } };
  const queue = { contents: { x: { playlistPanelRenderer: { contents: [
    { playlistPanelVideoRenderer: { videoId: 'aaaaaaaaaaa', title: { runs: [{ text: 'One Kiss' }] },
      longBylineText: { runs: [{ text: 'Calvin Harris' }, { text: ' • ' }, albumRun] } } }] } } } };
  const single = { contents: { x: { musicShelfRenderer: { contents: [{ musicResponsiveListItemRenderer: {
    playlistItemData: { videoId: 'bbbbbbbbbbb' },
    flexColumns: [
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'One Kiss' }] } } },
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: '1,6 Mr dinlenme' }] } } }] } }] } } } };
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    if (!url.includes('music.youtube.com')) return ok(200, '{}');
    ok(200, JSON.stringify(url.includes('/next') ? queue : single));
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('playCounts',
    JSON.stringify({ playlistId: 'OLAK5uy_album', videoIds: ['aaaaaaaaaaa'] })));
  assert.equal(r.aaaaaaaaaaa, '1,6 Mr');
});

test("a song on another artist's album gets its count from its artist's page", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const run = (name, id, type) => ({ text: name, navigationEndpoint: { browseEndpoint: { browseId: id,
    browseEndpointContextSupportedConfigs: { browseEndpointContextMusicConfig: { pageType: type } } } } });
  const queue = { contents: { x: { playlistPanelRenderer: { contents: [
    { playlistPanelVideoRenderer: { videoId: 'aaaaaaaaaaa', title: { runs: [{ text: 'One Kiss' }] },
      longBylineText: { runs: [run('Calvin Harris', 'UCcalvin', 'MUSIC_PAGE_TYPE_ARTIST'), { text: ' • ' },
        run('Live From Mexico', 'MPREb_live', 'MUSIC_PAGE_TYPE_ALBUM')] } } }] } } } };
  const artist = { contents: { x: { musicShelfRenderer: { contents: [{ musicResponsiveListItemRenderer: {
    playlistItemData: { videoId: 'aaaaaaaaaaa' },
    flexColumns: [
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: 'One Kiss' }] } } },
      { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: '1,6 Mr dinlenme' }] } } }] } }] } } } };
  const asked = [];
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    if (!url.includes('music.youtube.com')) return ok(200, '{}');
    if (url.includes('/next')) return ok(200, JSON.stringify(queue));
    const b = JSON.parse(body || '{}'); asked.push(b.browseId);
    ok(200, JSON.stringify(b.browseId === 'UCcalvin' ? artist : { contents: {} }));
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('playCounts',
    JSON.stringify({ playlistId: 'OLAK5uy_live', videoIds: ['aaaaaaaaaaa'], albumId: 'MPREb_live' })));
  assert.equal(r.aaaaaaaaaaa, '1,6 Mr');
  assert.ok(!asked.includes('MPREb_live'));
});

// --- Set lists of long videos.

test('a tracklist is read from timestamped lines in any common form', async () => {
  const bridge = loadBridge({}, loggedIn);
  const text = [
    'Tracklist:',
    '[00:00] Artbat - Horizon',
    '04:35 Anyma – Eternity',
    '3. Tale Of Us | Nova (12:10)',
    '1:02:33 Mind Against - Walking Away',
    'Thanks for listening! Follow me at 12:00 every Friday',
  ].join('\n');
  const r = JSON.parse(await bridge.call('parseTracklist', JSON.stringify({ text, duration: 5400 })));
  assert.deepEqual(r.map((e) => e.t), [0, 275, 730, 3753]);
  assert.deepEqual(r.slice(0, 4).map((e) => e.title),
    ['Artbat - Horizon', 'Anyma – Eternity', 'Tale Of Us | Nova', 'Mind Against - Walking Away']);
});

test('fewer than three timestamps is no tracklist', async () => {
  const bridge = loadBridge({}, loggedIn);
  const r = JSON.parse(await bridge.call('parseTracklist', JSON.stringify({ text: 'Best part at 12:30\nand 45:00', duration: 3600 })));
  assert.deepEqual(r, []);
});

test("a set's YouTube chapters come first", async () => {
  const ch = (ms, t) => ({ chapterRenderer: { title: { simpleText: t }, timeRangeStartMillis: ms } });
  const bridge = loadBridge({ playerOverlays: { x: { markersMap: [{ value: { chapters: [ch(0, 'Intro'), ch(300000, 'Second'), ch(900000, 'Third')] } }] } } }, loggedIn);
  const r = JSON.parse(await bridge.call('tracklist', JSON.stringify({ videoId: 'aaaaaaaaaaa', duration: 3600 })));
  assert.equal(r.source, 'chapters');
  assert.deepEqual(r.entries.map((e) => e.t), [0, 300, 900]);
});

test("a set's tracklist is found in its comments when the description has none", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const watch = { contents: { x: { itemSectionRenderer: { sectionIdentifier: 'comment-item-section',
    contents: [{ continuationItemRenderer: { continuationEndpoint: { continuationCommand: { token: 'comments' } } } }] } } } };
  const comments = { frameworkUpdates: { entityBatchUpdate: { mutations: [
    { payload: { commentEntityPayload: { properties: { content: { content: 'great set!' } }, author: { displayName: '@a' } } } },
    { payload: { commentEntityPayload: { properties: { content: { content: '[0:00] One\n[5:00] Two\n[10:00] Three' } }, author: { displayName: '@b' } } } },
  ] } } };
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const b = JSON.parse(body || '{}');
    ok(200, JSON.stringify(b.continuation ? comments : watch));
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('tracklist', JSON.stringify({ videoId: 'aaaaaaaaaaa', duration: 3600 })));
  assert.equal(r.source, 'comment:@b');
  assert.deepEqual(r.entries.map((e) => e.title), ['One', 'Two', 'Three']);
});

test('a tracklist written on one line, or with time ranges, is split into its songs', async () => {
  const bridge = loadBridge({}, loggedIn);
  const inline = JSON.parse(await bridge.call('parseTracklist', JSON.stringify({
    text: 'Tracklist: 0:00 Artbat - Horizon 4:35 Anyma - Eternity 12:10 Tale Of Us - Nova', duration: 3600 })));
  assert.deepEqual(inline.map((e) => [e.t, e.title]),
    [[0, 'Artbat - Horizon'], [275, 'Anyma - Eternity'], [730, 'Tale Of Us - Nova']]);
  const after = JSON.parse(await bridge.call('parseTracklist', JSON.stringify({
    text: 'Horizon 0:00, Eternity 4:35, Nova 12:10', duration: 3600 })));
  assert.deepEqual(after.map((e) => [e.t, e.title]), [[0, 'Horizon'], [275, 'Eternity'], [730, 'Nova']]);
  const ranges = JSON.parse(await bridge.call('parseTracklist', JSON.stringify({
    text: '0:00 - 4:35 One\n4:35 - 12:10 Two\n12:10 - 20:00 Three', duration: 3600 })));
  assert.deepEqual(ranges.map((e) => [e.t, e.title]), [[0, 'One'], [275, 'Two'], [730, 'Three']]);
});

test("a set's chapters panel counts as chapters, YouTube's guessed key moments don't", async () => {
  const mk = (t, title) => ({ macroMarkersListItemRenderer: { title: { simpleText: title }, onTap: { watchEndpoint: { startTimeSeconds: t } } } });
  const panel = (id) => ({ engagementPanelSectionListRenderer: { targetId: id, content: { x: { contents: [mk(0, 'A'), mk(300, 'B'), mk(900, 'C')] } } } });
  const bridge = loadBridge({ engagementPanels: [panel('engagement-panel-macro-markers-description-chapters')] }, loggedIn);
  const r = JSON.parse(await bridge.call('tracklist', JSON.stringify({ videoId: 'aaaaaaaaaaa', duration: 3600 })));
  assert.equal(r.source, 'chapters');
  assert.deepEqual(r.entries.map((e) => e.title), ['A', 'B', 'C']);
  const auto = loadBridge({ engagementPanels: [panel('engagement-panel-macro-markers-auto-chapters')] }, loggedIn);
  const a = JSON.parse(await auto.call('tracklist', JSON.stringify({ videoId: 'aaaaaaaaaaa', duration: 3600 })));
  assert.equal(a.entries.length, 0);
});

test("a set's tracklist further down the comments is found on their next pages", async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const watch = { contents: { x: { itemSectionRenderer: { sectionIdentifier: 'comment-item-section',
    contents: [{ continuationItemRenderer: { continuationEndpoint: { continuationCommand: { token: 'p1' } } } }] } } } };
  const comment = (txt, who) => ({ payload: { commentEntityPayload: { properties: { content: { content: txt } }, author: { displayName: who } } } });
  const page1 = { onResponseReceivedEndpoints: [{ reloadContinuationItemsCommand: { continuationItems: [
      { commentThreadRenderer: { replies: { commentRepliesRenderer: { contents: [{ continuationItemRenderer: { continuationEndpoint: { continuationCommand: { token: 'replies' } } } }] } } } },
      { continuationItemRenderer: { continuationEndpoint: { continuationCommand: { token: 'p2' } } } }] } }],
    frameworkUpdates: { entityBatchUpdate: { mutations: [comment('great set!', '@a')] } } };
  const page2 = { onResponseReceivedEndpoints: [{ appendContinuationItemsAction: { continuationItems: [] } }],
    frameworkUpdates: { entityBatchUpdate: { mutations: [comment('0:00 One\n5:00 Two\n10:00 Three', '@c')] } } };
  const asked = [];
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const b = JSON.parse(body || '{}');
    asked.push(b.continuation || 'watch');
    ok(200, JSON.stringify(b.continuation === 'p1' ? page1 : b.continuation === 'p2' ? page2 : b.continuation ? {} : watch));
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('tracklist', JSON.stringify({ videoId: 'aaaaaaaaaaa', duration: 3600 })));
  assert.equal(r.source, 'comment:@c');
  assert.deepEqual(asked, ['watch', 'p1', 'p2']);
  assert.match(r.why, /2 sayfada 2 yorum/);
});

test('a numbered set list without times is read in order, on one line or many', async () => {
  const bridge = loadBridge({}, loggedIn);
  const line = '001 - Cello Tears - Boris Brejcha feat. Sascha Kid (Intro Edit) [Unreleased] 002 - Last Call - Boris Brejcha (Original) [Unreleased] 003 - Endor - Boris Brejcha (Original) 004 - Midnight Bells - Boris Brejcha 005 - Concussion - Boris Brejcha 006 - Bad Girl - Boris Brejcha';
  const r = JSON.parse(await bridge.call('parseNumberedList', JSON.stringify({ text: line })));
  assert.equal(r.length, 6);
  assert.equal(r[0].title, 'Cello Tears - Boris Brejcha feat. Sascha Kid (Intro Edit) [Unreleased]');
  assert.equal(r[3].title, 'Midnight Bells - Boris Brejcha');
  assert.ok(r.every((e) => e.t === -1));
  const lines = JSON.parse(await bridge.call('parseNumberedList', JSON.stringify({
    text: 'Tracklist:\n1. One\n2. Two\n3. Three\n4. Four\n5. Five\n\nFollow me!' })));
  assert.deepEqual(lines.map((e) => e.title), ['One', 'Two', 'Three', 'Four', 'Five']);
  const few = JSON.parse(await bridge.call('parseNumberedList', JSON.stringify({ text: '1. Like\n2. Subscribe\n3. Share' })));
  assert.deepEqual(few, []);
});

test('a plain set list under a heading is read line by line', async () => {
  const bridge = loadBridge({}, loggedIn);
  const text = [
    'Thanks for watching 👁️',
    '',
    'Tracklist : Argy & SOLANCE - Assunto',
    'Argy - Follow The Echo',
    'Argy, Alok, Adam Beyer - Keep Up',
    'Goom Gum - March',
    'Argy & 7skies - MURDA',
    'Tiësto - Love Comes Again (Zarka remix)',
    '',
    'Follow Argy: https://instagram.com/argy',
  ].join('\n');
  const r = JSON.parse(await bridge.call('parseUntimedList', JSON.stringify({ text })));
  assert.deepEqual(r.map((e) => e.title), ['Argy & SOLANCE - Assunto', 'Argy - Follow The Echo',
    'Argy, Alok, Adam Beyer - Keep Up', 'Goom Gum - March', 'Argy & 7skies - MURDA', 'Tiësto - Love Comes Again (Zarka remix)']);
  assert.ok(r.every((e) => e.t === -1));
  // Without a heading, a few "A - B" lines (credits) are no set list.
  const credits = JSON.parse(await bridge.call('parseUntimedList', JSON.stringify({
    text: 'Mix - Someone\nMaster - Someone Else\nVideo - A Studio' })));
  assert.deepEqual(credits, []);
});

// --- 1001Tracklists, when YouTube has no list with times.

const tlRow = (cls, name, cue, shown) =>
  `<div class="tlpItem ${cls}" id="tlp_${cue}"><div class="cue noWrap action mt5" onclick="toggleCue(event);">${shown}</div>`
  + `<input id="tlp_${cue}_cue_seconds" value="${cue}">`
  + (name ? `<meta itemprop="name" content="${name}">` : '')
  + `<span class="trackValue">ID <span>-</span> ID</span><span class="trackLabel">X</span></div>`;

test("a 1001Tracklists page's songs are read with their times, mashup parts left out", async () => {
  const bridge = loadBridge({}, loggedIn);
  const html = '<html><link rel="canonical" href="https://www.1001tracklists.com/tracklist/2abc/argy.html">'
    + tlRow('tlpTog', 'Argy &amp; SOLANCE - Assunto', 0, '00:00')
    + tlRow('tlpTog', 'Argy - Follow The Echo', 245, '04:05')
    + tlRow('tlpSubTog con', 'Some - Acappella', 0, '')
    + tlRow('tlpTog', 'Goom Gum - March', 0, '')
    + tlRow('tlpTog', '', 610, '10:10')
    + '</html>';
  const r = JSON.parse(await bridge.call('parseTlPage', JSON.stringify({ html })));
  assert.deepEqual(r.map((e) => [e.t, e.title]),
    [[0, 'Argy & SOLANCE - Assunto'], [245, 'Argy - Follow The Echo'], [-1, 'Goom Gum - March'], [610, 'ID - ID']]);
});

// The set's video, as a list page holds it.
const tlVideo = (id) => `<meta itemprop="embedUrl" content="https://www.youtube.com/embed/${id}">`;

function loadWithHttp(routes) {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const asked = [];
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    asked.push({ url, body, auth });
    for (const [match, reply] of routes) {
      if (match(url, body)) { const [status, text] = reply(); ok(status, text); return; }
    }
    ok(200, '{}');
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  return { bridge: globalThis.__ytmusic, asked };
}

test('a set with nothing on YouTube is looked up on 1001Tracklists by its address', async () => {
  const page = tlVideo('9HnbBwI-uCI') + tlRow('tlpTog', 'One - A', 0, '00:00') + tlRow('tlpTog', 'Two - B', 300, '05:00') + tlRow('tlpTog', 'Three - C', 600, '10:00');
  const { bridge, asked } = loadWithHttp([
    [(u) => u.includes('search/result.php'), () => [200, '<div class="bItm "><a href="/tracklist/2abc/argy-set.html">Argy</a></div>']],
    [(u) => u.includes('/tracklist/2abc/'), () => [200, page]],
  ]);
  const r = JSON.parse(await bridge.call('tracklist', JSON.stringify({ videoId: '9HnbBwI-uCI', duration: 3600 })));
  assert.equal(r.source, '1001tracklists');
  assert.equal(r.link, 'https://www.1001tracklists.com/tracklist/2abc/argy-set.html');
  assert.deepEqual(r.entries.map((e) => e.t), [0, 300, 600]);
  const search = asked.find((a) => a.url.includes('search/result.php'));
  assert.match(search.body, /main_search=https%3A%2F%2Fwww\.youtube\.com%2Fwatch%3Fv%3D9HnbBwI-uCI/);
  // Nothing of the account goes there.
  assert.ok(asked.filter((a) => a.url.includes('1001tracklists')).every((a) => !a.auth));
});

test("another set's list, found for a video 1001Tracklists doesn't know, is not used", async () => {
  const page = tlVideo('zzzzzzzzzzz') + tlRow('tlpTog', 'One - A', 0, '00:00') + tlRow('tlpTog', 'Two - B', 300, '05:00') + tlRow('tlpTog', 'Three - C', 600, '10:00');
  const { bridge } = loadWithHttp([
    [(u) => u.includes('search/result.php'), () => [200, '<div class="bItm "><a href="/tracklist/2abc/other.html">Other</a></div>']],
    [(u) => u.includes('/tracklist/2abc/'), () => [200, page]],
  ]);
  const r = JSON.parse(await bridge.call('tracklist', JSON.stringify({ videoId: 'fffffffffff', duration: 3600 })));
  assert.equal(r.entries.length, 0);
  assert.match(r.why, /bu videonun değil/);
});

test('when 1001Tracklists asks to slow down, it is left alone for a while', async () => {
  const { bridge, asked } = loadWithHttp([
    [(u) => u.includes('search/result.php'), () => [200, 'You have sent too many requests. Solve the captcha to unblock.']],
  ]);
  const a = JSON.parse(await bridge.call('tracklist', JSON.stringify({ videoId: 'aaaaaaaaaaa', duration: 3600 })));
  assert.equal(a.entries.length, 0);
  assert.match(a.why, /yavaşla/);
  const b = JSON.parse(await bridge.call('tracklist', JSON.stringify({ videoId: 'bbbbbbbbbbb', duration: 3600 })));
  assert.match(b.why, /beklemede/);
  assert.equal(asked.filter((x) => x.url.includes('search/result.php')).length, 1);
});

test("a 1001Tracklists page answered with 206 is still read", async () => {
  const page = tlVideo('ccccccccccc') + tlRow('tlpTog', 'One - A', 0, '00:00') + tlRow('tlpTog', 'Two - B', 300, '05:00') + tlRow('tlpTog', 'Three - C', 600, '10:00');
  const { bridge } = loadWithHttp([
    [(u) => u.includes('search/result.php'), () => [200, '<div class="bItm "><a href="/tracklist/2abc/argy-set.html">Argy</a></div>']],
    [(u) => u.includes('/tracklist/2abc/'), () => [206, page]],
  ]);
  const r = JSON.parse(await bridge.call('tracklist', JSON.stringify({ videoId: 'ccccccccccc', duration: 3600 })));
  assert.equal(r.source, '1001tracklists');
  assert.equal(r.entries.length, 3);
});

test("a 1001Tracklists row is found whatever order its id and classes come in", async () => {
  const bridge = loadBridge({}, loggedIn);
  const row = (n, name, cue) => `<div id="tlp${n}_content" class="bItm tlpItem tlpTog oddRow" data-trno="${n}">`
    + `<div class="cue noWrap action mt5" onclick="toggleCue(event);">x</div><input type="hidden" id="tlp${n}_cue_seconds" value="${cue}">`
    + `<meta itemprop="name" content="${name}"></div>`;
  const html = row(0, 'Argy &amp; SOLANCE - Assunto', 0) + row(1, 'Argy - Follow The Echo', 245) + row(2, 'Goom Gum - March', 1172)
    + '<div class="bItm tlpItem tlpTog con" id="tlp3_content"><input id="tlp3_cue_seconds" value="1200"><meta itemprop="name" content="Over - Lay"></div>';
  const r = JSON.parse(await bridge.call('parseTlPage', JSON.stringify({ html })));
  assert.deepEqual(r.map((e) => [e.t, e.title]),
    [[0, 'Argy & SOLANCE - Assunto'], [245, 'Argy - Follow The Echo'], [1172, 'Goom Gum - March']]);
});

test("a 1001Tracklists page's times come from its own cue list, rows it leaves out stay untimed", async () => {
  const bridge = loadBridge({}, loggedIn);
  const row = (n, name) => `<div id="tlp${n}_content" class="bItm tlpItem tlpTog">`
    + `<div class="cue noWrap action mt5" onclick="toggleCue(event);"></div><input type="hidden" id="tlp${n}_cue_seconds" value="0">`
    + `<meta itemprop="name" content="${name}"></div>`;
  const cue = (n, sec) => `cueValuesEntry = {}; cueValuesEntry.seconds = ${sec}; cueValuesEntry.number = '${n}'; cueValuesEntry.idPlayer = ''; `
    + `cueValuesEntry.ids = []; cueValuesEntry.ids[0] = 'tlp${n}_content'; cueValueData.push(cueValuesEntry); cueValues.push(${sec});`;
  const html = row(0, 'A - One') + row(1, 'B - Two') + row(2, 'C - Three')
    + `<script>var cueValueData = []; var cueValues = []; ${cue(0, 0)} ${cue(2, 1172)}</script>`;
  const r = JSON.parse(await bridge.call('parseTlPage', JSON.stringify({ html })));
  assert.deepEqual(r.map((e) => e.t), [0, -1, 1172]);
});

test("a 1001Tracklists page's times reach its rows through the song block inside each row", async () => {
  // As the site writes it now (December 2026): the row is named by the song's id in its
  // database and its number; the cue list names the song block inside the row.
  const bridge = loadBridge({}, loggedIn);
  const row = (n, db, name, extra = '') => `<div id="tlp_${db}" class="tlpTog bItm tlpItem trRow${n + 1}${extra}" data-trno="${n}" data-id="${db}">`
    + `<div class="cue noWrap action mt5" onclick="toggleCue(event);">x</div>`
    + `<input id="tlp${db}_cue_seconds" type="hidden" value="0" form=frmEditTracklist>`
    + `<div class="bCont tl"><div id="tlp${n}_content" class="fontL" itemprop="tracks"><meta itemprop="name" content="${name}"></div></div></div>`;
  const cue = (sec, ...ns) => `cueValuesEntry = {}; cueValuesEntry.seconds = ${sec}; cueValuesEntry.number = '${ns[0] + 1}'; `
    + `cueValuesEntry.idPlayer = 'abc'; cueValuesEntry.ids = []; `
    + ns.map((n, i) => `cueValuesEntry.ids[${i}] = 'tlp${n}_content'; `).join('') + 'cueValueData.push(cueValuesEntry);';
  const html = row(0, 12852446, 'A - Intro') + row(1, 12852447, 'B - Ice Veins') + row(2, 12852448, 'C - Payback')
    + row(3, 12854272, 'D - Acappella', ' con') + row(4, 12852449, 'E - ID')
    + `<script>var cueValueData = []; ${cue(12, 0)} ${cue(260, 1)} ${cue(2342, 2, 3)}</script>`;
  const r = JSON.parse(await bridge.call('parseTlPage', JSON.stringify({ html })));
  assert.deepEqual(r.map((e) => [e.t, e.title]), [[12, 'A - Intro'], [260, 'B - Ice Veins'], [2342, 'C - Payback'], [-1, 'E - ID']]);
});

test('a 1001Tracklists list with few times is shown numbered, in its order', async () => {
  const page = tlVideo('ddddddddddd') + tlRow('tlpTog', 'One - A', 0, '') + tlRow('tlpTog', 'Two - B', 0, '') + tlRow('tlpTog', 'Three - C', 1172, '19:32')
    + tlRow('tlpTog', 'Four - D', 0, '');
  const { bridge } = loadWithHttp([
    [(u) => u.includes('search/result.php'), () => [200, '<div class="bItm "><a href="/tracklist/2abc/x.html">X</a></div>']],
    [(u) => u.includes('/tracklist/2abc/'), () => [200, page]],
  ]);
  const r = JSON.parse(await bridge.call('tracklist', JSON.stringify({ videoId: 'ddddddddddd', duration: 3600 })));
  assert.equal(r.source, '1001tracklists');
  assert.deepEqual(r.entries.map((e) => e.t), [-1, -1, -1, -1]);
  assert.deepEqual(r.entries.map((e) => e.title), ['One - A', 'Two - B', 'Three - C', 'Four - D']);
});

test('a list with times further down the comments comes before 1001Tracklists\' list without times', async () => {
  const untimedPage = tlVideo('eeeeeeeeeee') + tlRow('tlpTog', 'One - A', 0, '') + tlRow('tlpTog', 'Two - B', 0, '') + tlRow('tlpTog', 'Three - C', 0, '');
  const more = (token) => ({ continuationItemRenderer: { continuationEndpoint: { continuationCommand: { token } } } });
  const commentsPage = (k, text) => JSON.stringify({
    onResponseReceivedEndpoints: [{ appendContinuationItemsAction: { continuationItems: [{ commentThreadRenderer: {} }, more(`c${k + 1}`)] } }],
    frameworkUpdates: { entityBatchUpdate: { mutations: [
      { payload: { commentEntityPayload: { properties: { content: { content: text } }, author: { displayName: `@fan${k}` } } } },
    ] } },
  });
  const { bridge, asked } = loadWithHttp([
    [(u) => u.includes('search/result.php'), () => [200, '<div class="bItm "><a href="/tracklist/2abc/x.html">X</a></div>']],
    [(u) => u.includes('/tracklist/2abc/'), () => [200, untimedPage]],
    [(u, b) => u.includes('/next') && b.includes('"videoId"'), () => [200, JSON.stringify({
      contents: { itemSectionRenderer: { sectionIdentifier: 'comment-item-section', contents: [more('c1')] } } })]],
  ]);
  // Comment pages by their token: the sixth holds the list with times.
  globalThis.__nativeHttp = ((inner) => (url, method, headers, body, auth, ok, fail) => {
    const m = String(body).match(/"continuation":"c(\d+)"/);
    if (url.includes('/next') && m) {
      const k = Number(m[1]);
      asked.push({ url, body, auth });
      ok(200, commentsPage(k, k === 6 ? '0:00 A - One\n4:00 B - Two\n8:00 C - Three' : 'what a set'));
      return;
    }
    inner(url, method, headers, body, auth, ok, fail);
  })(globalThis.__nativeHttp);
  const r = JSON.parse(await bridge.call('tracklist', JSON.stringify({ videoId: 'eeeeeeeeeee', duration: 3600 })));
  assert.equal(r.source, 'comment:@fan6');
  assert.deepEqual(r.entries.map((e) => e.t), [0, 240, 480]);
  assert.match(r.why, /1001TL zamansız, yorumlara devam/);
  // 1001Tracklists was asked once, after the first four pages.
  assert.equal(asked.filter((a) => a.url.includes('search/result.php')).length, 1);
});

// --- Video durations for wide 16:9 video cards that came without a length.

test('videoDurations reads each unique video length and records null when missing', async () => {
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  const asked = [];
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const b = JSON.parse(body || '{}');
    asked.push(b.videoId);
    if (b.videoId === 'aaaaaaaaaaa') {
      ok(200, JSON.stringify({ contents: { x: { playlistPanelRenderer: { contents: [
        { playlistPanelVideoRenderer: { videoId: 'aaaaaaaaaaa', lengthText: { runs: [{ text: '1:02:33' }] } } },
      ] } } } }));
    } else if (b.videoId === 'bbbbbbbbbbb') {
      ok(200, JSON.stringify({ contents: { x: { playlistPanelRenderer: { contents: [
        { playlistPanelVideoRenderer: { videoId: 'bbbbbbbbbbb' } },
      ] } } } }));
    } else {
      ok(500, 'error');
    }
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('videoDurations',
    JSON.stringify({ videoIds: ['aaaaaaaaaaa', 'aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc'] })));
  assert.deepEqual(asked.sort(), ['aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc']);
  assert.deepEqual(r, { aaaaaaaaaaa: '1:02:33', bbbbbbbbbbb: null });
});

test("who delivered a song to YouTube is read from its description", async () => {
  const bridge = loadBridge({}, loggedIn);
  const d = (t) => bridge.call('distributorOf', JSON.stringify({ text: t })).then(JSON.parse);
  assert.equal(await d('Provided to YouTube by DistroKid\n\nOrman · Nun Sultan\n\n℗ 2025 Nun Sultan'), 'DistroKid');
  assert.equal(await d('Provided to YouTube by Eglence Fabrikasi\n\nDöngü · Nun Sultan'), 'Eglence Fabrikasi');
  assert.equal(await d('Official video. Follow us!'), null);
});

// --- Watch queue: starting the clicked song or music video instead of track #1.

const panelItem = (videoId, extra = {}) => ({
  playlistPanelVideoRenderer: Object.assign({ videoId, title: { runs: [{ text: videoId }] }, lengthText: { runs: [{ text: '3:00' }] } }, extra),
});

test('watchQueue prefers requested videoId over mismatched selected row', async () => {
  const bridge = loadBridge({ contents: { x: { playlistPanelRenderer: { playlistId: 'PLtest', contents: [
    panelItem('track1', { selected: true }),
    panelItem('track2'),
    panelItem('track3'),
  ] } } } }, loggedIn);
  const r = JSON.parse(await bridge.call('watchQueue', JSON.stringify({
    endpoint: { watchEndpoint: { videoId: 'track3', playlistId: 'PLtest' } },
  })));
  assert.equal(r.current, 2);
});

test('watchQueue matches clicked music video inside counterpart alt row', async () => {
  const bridge = loadBridge({ contents: { x: { playlistPanelRenderer: { playlistId: 'PLtest', contents: [
    panelItem('track1', { selected: true }),
    panelItem('track2'),
    { playlistPanelVideoWrapperRenderer: {
      primaryRenderer: panelItem('audio3'),
      counterpart: [{ counterpartRenderer: panelItem('video3') }],
    } },
  ] } } } }, loggedIn);
  const r = JSON.parse(await bridge.call('watchQueue', JSON.stringify({
    endpoint: { watchEndpoint: { videoId: 'video3', playlistId: 'PLtest' } },
  })));
  assert.equal(r.current, 2);
  assert.equal(r.items[2].videoId, 'audio3');
});

test('watchQueue matches exact playlist occurrence via playlistSetVideoId', async () => {
  const bridge = loadBridge({ contents: { x: { playlistPanelRenderer: { playlistId: 'PLtest', contents: [
    panelItem('dup1', { selected: true, playlistSetVideoId: 'setA' }),
    panelItem('other'),
    panelItem('dup1', { playlistSetVideoId: 'setB' }),
  ] } } } }, loggedIn);
  const r = JSON.parse(await bridge.call('watchQueue', JSON.stringify({
    endpoint: { watchEndpoint: { videoId: 'dup1', playlistId: 'PLtest', playlistSetVideoId: 'setB' } },
  })));
  assert.equal(r.current, 2);
});

test('watchQueue retries without params/index/playlistSetVideoId when videoId is missing from first answer', async () => {
  const bodies = [];
  globalThis.window = globalThis;
  delete globalThis.__ytmusic;
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const b = JSON.parse(body || '{}');
    bodies.push(b);
    if (bodies.length === 1) {
      ok(200, JSON.stringify({ contents: { x: { playlistPanelRenderer: { playlistId: 'PLtest', contents: [
        panelItem('track1', { selected: true }),
        panelItem('track2'),
      ] } } } }));
    } else {
      ok(200, JSON.stringify({ contents: { x: { playlistPanelRenderer: { playlistId: 'PLtest', contents: [
        panelItem('track1'),
        panelItem('track2'),
        panelItem('track3', { selected: true }),
      ] } } } }));
    }
  };
  globalThis.ytcfg = { get: (k) => loggedIn[k] };
  (0, eval)(source);
  const r = JSON.parse(await globalThis.__ytmusic.call('watchQueue', JSON.stringify({
    endpoint: { watchEndpoint: { videoId: 'track3', playlistId: 'PLtest', index: 2, params: 'wAEB', playlistSetVideoId: 'stale' } },
  })));
  assert.equal(bodies.length, 2);
  assert.equal(bodies[1].index, undefined);
  assert.equal(bodies[1].params, undefined);
  assert.equal(bodies[1].playlistSetVideoId, undefined);
  assert.equal(r.current, 2);
});

// --- YouTube writes ages and counts in the app's language.

const ages = [
  ['tr', '3 gün önce', 3], ['en', '2 weeks ago', 14], ['de', 'vor 3 Tagen', 3], ['de', 'vor 1 Monat', 30],
  ['es', 'hace 3 días', 3], ['es', 'hace 2 meses', 60], ['es', 'hace 1 mes', 30], ['fr', 'il y a 3 jours', 3], ['fr', 'il y a 1 an', 365],
  ['fr', 'il y a 2 mois', 60], ['it', '3 giorni fa', 3], ['it', '2 mesi fa', 60], ['it', '5 minuti fa', 5 / 1440],
  ['pt', 'há 3 dias', 3], ['pt', 'há 1 mês', 30], ['ru', '3 дня назад', 3], ['ru', '5 лет назад', 1825], ['ru', '2 месяца назад', 60],
  ['ru', '5 минут назад', 5 / 1440], ['ja', '3 日前', 3], ['ja', '2 か月前', 60], ['ja', '2 週間前', 14], ['ja', '5 時間前', 5 / 24],
  ['ko', '3일 전', 3], ['ko', '2개월 전', 60], ['ko', '2주 전', 14], ['ko', '5시간 전', 5 / 24],
  ['en', '12K views', null], ['de', '3 Mio. Aufrufe', null], ['fr', '3 M de vues', null], ['pt', '3 mi de visualizações', null],
  ['ru', '12 тыс. просмотров', null], ['ja', '12万 回視聴', null], ['ko', '조회수 12만회', null], ['es', '12 mil visualizaciones', null],
];
for (const [code, written, days] of ages) {
  test(`${code}: "${written}" is ${days} days`, async () => {
    const bridge = loadBridge({ x: [{ notificationRenderer: { shortMessage: { simpleText: 'A: B' }, sentTimeText: { simpleText: written },
      navigationEndpoint: { watchEndpoint: { videoId: 'aaaaaaaaaaa' } } } }] }, loggedIn);
    const r = JSON.parse(await bridge.call('ytNotifications', JSON.stringify({ days: 9999 })));
    if (days == null) assert.equal(r.items[0].ageDays, null);
    else assert.ok(Math.abs(r.items[0].ageDays - days) < 1e-9, String(r.items[0].ageDays));
  });
}

const plays = [
  ['4,3 Mn dinlenme', '4,3 Mn'], ['1.2M plays', '1.2M'], ['3 Mio. Aufrufe', '3 Mio.'], ['12.345 Wiedergaben', '12.345'],
  ['3 M de reproducciones', '3 M'], ['12 mil visualizaciones', '12 mil'], ['3 M de vues', '3 M'], ['12 k écoutes', '12 k'],
  ['3 Mln di riproduzioni', '3 Mln'], ['3 mi de reproduções', '3 mi'], ['1,2 млн просмотров', '1,2 млн'], ['3 тыс. прослушиваний', '3 тыс.'],
  ['12万 回再生', '12万'], ['1.2億 回視聴', '1.2億'], ['조회수 1.2만회', '1.2만'], ['12만회 재생', '12만'],
];
for (const [written, count] of plays) {
  test(`"${written}" counts ${count}`, async () => {
    const bridge = loadBridge({ contents: { x: { musicShelfRenderer: { contents: [{ musicResponsiveListItemRenderer: {
      playlistItemData: { videoId: 'aaaaaaaaaaa' },
      flexColumns: ['Song', 'Justice', written].map((text) => (
        { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text }] } } })) } }] } } } }, loggedIn);
    const r = JSON.parse(await bridge.call('browse', JSON.stringify({ browseId: 'MPREb_x' })));
    assert.equal(r.sections[0].items[0].plays, count);
  });
}

test('the script speaks the language it is given', async () => {
  const phrases = { 'Unknown command: {0}': 'Unbekannter Befehl: {0}' };
  const bridge = loadBridge({}, null);
  await bridge.call('bootstrap', JSON.stringify({ html: page, hasAuth: true, lang: 'de', region: 'DE', forceLang: 'de', ui: 'de', phrases }));
  assert.equal(globalThis.ytcfg.get('INNERTUBE_CONTEXT').client.hl, 'de');
  await assert.rejects(async () => bridge.call('nope', '{}'), /Unbekannter Befehl: nope/);
});

// --- The index of a playlist's songs.

const songRow = (v, t) => ({ musicResponsiveListItemRenderer: {
  playlistItemData: { videoId: v },
  flexColumns: [{ musicResponsiveListItemFlexColumnRenderer: { text: { runs: [
    { text: t, navigationEndpoint: { watchEndpoint: { videoId: v } } }] } } }] } });
const nextToken = (token) => ({ continuationItemRenderer: { continuationEndpoint: { continuationCommand: { token } } } });

async function indexOf(answers) {
  const bridge = loadBridge({}, loggedIn);
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const a = answers[JSON.parse(body).continuation || 'first'];
    if (a) ok(200, JSON.stringify(a)); else ok(429, '{}');
  };
  return JSON.parse(await bridge.call('playlistIndex', JSON.stringify({ playlistId: 'LM' })));
}

test('playlist index: songs that only come on the next page are read', async () => {
  const r = await indexOf({
    first: { contents: { x: { musicPlaylistShelfRenderer: { contents: [nextToken('T1')] } } } },
    T1: { onResponseReceivedActions: [{ appendContinuationItemsAction: { continuationItems: [songRow('a', 'A'), songRow('b', 'B')] } }] },
  });
  assert.deepEqual(r.tracks.map((t) => t.v), ['a', 'b']);
  assert.equal(r.complete, true);
  assert.equal(r.shape, null);
});

test('playlist index: a page that cannot be read is told', async () => {
  const r = await indexOf({ first: { contents: { x: { musicPlaylistShelfRenderer: { contents: [songRow('a', 'A'), nextToken('T1')] } } } } });
  assert.deepEqual(r.tracks.map((t) => t.v), ['a']);
  assert.equal(r.complete, false);
});

test('playlist index: an answer without songs names its parts only', async () => {
  const r = await indexOf({ first: { contents: { sectionListRenderer: { contents: [{ messageRenderer: { text: { simpleText: 'secret' } } }] } } } });
  assert.equal(r.tracks.length, 0);
  assert.equal(r.shape, 'sectionListRenderer,messageRenderer');
});

// --- Regular YouTube's players, for videos YouTube Music doesn't play.

async function regular(answers) {
  const bridge = loadBridge({}, loggedIn);
  const asked = [];
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const b = JSON.parse(body);
    asked.push({ url, name: b.context.client.clientName, auth, sts: b.playbackContext.contentPlaybackContext.signatureTimestamp,
      agent: JSON.parse(headers)['User-Agent'] });
    const a = answers[b.context.client.clientName];
    if (a) ok(200, JSON.stringify(a)); else ok(400, '{}');
  };
  const r = JSON.parse(await bridge.call('ytPlayerData', JSON.stringify({ videoId: 'vvvvvvvvvvv', sts: 20800 })));
  return { r, asked };
}
const aac = { itag: 140, mimeType: 'audio/mp4; codecs="mp4a.40.2"', bitrate: 130000 };
const playable = (formats, extra) => ({ playabilityStatus: { status: 'OK' }, videoDetails: { videoId: 'vvvvvvvvvvv', lengthSeconds: '200' },
  streamingData: Object.assign({ adaptiveFormats: formats }, extra) });

test('regular YouTube: the first player with a file is used, signed in', async () => {
  const { r, asked } = await regular({ TVHTML5: playable([{ ...aac, signatureCipher: 's=x&url=https%3A%2F%2Fa' }]) });
  assert.equal(r.status, 'OK');
  assert.equal(r.client, 'TVHTML5');
  assert.equal(r.formats[0].cipher, 's=x&url=https%3A%2F%2Fa');
  assert.equal(asked.length, 1);
  assert.equal(asked[0].auth, 'https://www.youtube.com');
  assert.equal(asked[0].sts, 20800);
  assert.match(asked[0].agent, /SMART-TV/);
  assert.ok(asked[0].url.startsWith('https://www.youtube.com/youtubei/v1/player'));
});

test('regular YouTube: refusals and answers without a file lead to the next player', async () => {
  const { r, asked } = await regular({
    TVHTML5: { playabilityStatus: { status: 'UNPLAYABLE', reason: 'no' } },
    WEB: playable([aac], { serverAbrStreamingUrl: 'https://s' }),
    WEB_CREATOR: playable([{ ...aac, url: 'https://c' }]) });
  assert.deepEqual(asked.map((a) => a.name), ['TVHTML5', 'WEB', 'WEB_CREATOR']);
  assert.equal(r.client, 'WEB_CREATOR');
});

test('regular YouTube: when none plays it, each says why', async () => {
  const { r } = await regular({ TVHTML5: { playabilityStatus: { status: 'UNPLAYABLE', reason: 'no' } }, WEB: playable([aac], { serverAbrStreamingUrl: 'https://s' }) });
  assert.equal(r.status, 'NONE');
  assert.equal(r.reason, 'TVHTML5: no, WEB: SABR, WEB_CREATOR: HTTP 400');
});

// --- Regular YouTube's search, for recordings YouTube Music doesn't have.

test('YouTube search: videos only, with the next page', async () => {
  const bridge = loadBridge({}, loggedIn);
  const asked = [];
  const video = (id) => ({ videoRenderer: { videoId: id, title: { runs: [{ text: id }] }, lengthText: { simpleText: '45:00' },
    ownerText: { runs: [{ text: 'Someone' }] } } });
  const more = (token) => ({ continuationItemRenderer: { continuationEndpoint: { continuationCommand: { token } } } });
  globalThis.__nativeHttp = (url, method, headers, body, auth, ok) => {
    const b = JSON.parse(body);
    asked.push({ url, query: b.query, params: b.params, continuation: b.continuation });
    ok(200, JSON.stringify(b.continuation
      ? { onResponseReceivedCommands: [{ appendContinuationItemsAction: { continuationItems: [{ itemSectionRenderer: { contents: [video('ccccccccccc')] } }] } }] }
      : { contents: { x: { contents: [{ itemSectionRenderer: { contents: [video('aaaaaaaaaaa'), video('bbbbbbbbbbb'), video('aaaaaaaaaaa')] } }, more('T1')] } } }));
  };
  const search = async (args) => JSON.parse(await bridge.call('ytSearch', JSON.stringify(args)));
  const first = await search({ query: 'eski konser', long: false });
  assert.deepEqual(first.items.map((i) => i.item.videoId), ['aaaaaaaaaaa', 'bbbbbbbbbbb']);
  assert.equal(first.continuation, 'T1');
  assert.equal(asked[0].params, 'EgIQAQ%3D%3D');
  await search({ query: 'eski konser', long: true });
  assert.equal(asked[1].params, 'EgIYAg%3D%3D');
  const next = await search({ query: 'eski konser', long: false, token: 'T1' });
  assert.deepEqual(next.items.map((i) => i.item.videoId), ['ccccccccccc']);
  assert.equal(next.continuation, null);
  assert.deepEqual([asked[2].query, asked[2].continuation], [undefined, 'T1']);
});

'use strict';

// GlassMusic 聚合音源 v1.0.0 (Zero-Login Standalone Audio Source Extension)
// Completely decoupled from any catalog account or login session.
// Channels:
//   1. NetEase public full-track resolver (filters 30s/45s VIP trials)
//   2. Bilibili anonymous buvid audio resolver (filters covers / karaoke / DJ)
//   3. Meting public fallback

const NOISE_KEYWORDS = [
  '翻唱', 'cover', '伴奏', '纯音乐', 'instrumental', 'karaoke',
  'dj版', 'remix', '变速', '降调', '升调', 'nightcore', 'live', '现场'
];

function normalizeText(s) {
  return String(s || '')
    .toLowerCase()
    .replace(/[\(\)\[\]【】（）《》\-_,./\\]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function isLikelyNonOriginal(candidateTitle, expectedTitle) {
  const cand = normalizeText(candidateTitle);
  const exp = normalizeText(expectedTitle);
  for (let i = 0; i < NOISE_KEYWORDS.length; i++) {
    const kw = NOISE_KEYWORDS[i];
    if (cand.indexOf(kw) !== -1 && exp.indexOf(kw) === -1) {
      return true;
    }
  }
  return false;
}

function buildQuery(item) {
  const title = String((item && (item.title || item.name)) || '').trim();
  let artist = '';
  if (item && Array.isArray(item.artists) && item.artists.length > 0) {
    artist = String(item.artists[0] || '').trim();
  } else if (item && item.artist) {
    artist = String(item.artist).trim();
  }
  return artist ? (title + ' ' + artist) : title;
}

async function resolveNetEasePublic(host, query, expectedTitle, expectedDurationMs) {
  const searchURL = 'https://music.163.com/api/cloudsearch/pc?s=' + encodeURIComponent(query) + '&type=1&limit=8';
  const resp = await host.net.fetch(searchURL, {
    method: 'GET',
    headers: { 'Referer': 'https://music.163.com/' },
    timeout: 8000
  });
  if (!resp || !resp.ok) return null;
  const data = await resp.json();
  const songs = (data && data.result && data.result.songs) || [];
  for (let i = 0; i < songs.length; i++) {
    const song = songs[i];
    if (!song || !song.id) continue;
    if (isLikelyNonOriginal(song.name, expectedTitle)) continue;

    const urlApi = 'https://music.163.com/api/song/enhance/player/url?ids=[' + song.id + ']&br=320000';
    const uResp = await host.net.fetch(urlApi, {
      method: 'GET',
      headers: {
        'Referer': 'https://music.163.com/',
        'Cookie': 'os=pc; appver=2.9.7'
      },
      timeout: 8000
    });
    if (!uResp || !uResp.ok) continue;
    const uJson = await uResp.json();
    const item = uJson && uJson.data && uJson.data[0];
    if (!item || !item.url) continue;
    if (item.freeTrialInfo) continue;
    if (expectedDurationMs > 60000 && item.time && item.time < 50000) continue;

    return {
      url: String(item.url).replace(/^http:\/\//i, 'https://'),
      format: item.type || 'mp3',
      quality: (item.br && item.br >= 320000) ? 'exhigh' : 'standard',
      channel: 'netease-public',
      headers: { 'Referer': 'https://music.163.com/' }
    };
  }
  return null;
}

async function fetchBilibiliAnonCookie(host) {
  try {
    const r = await host.net.fetch('https://api.bilibili.com/x/frontend/finger/spi', { timeout: 6000 });
    if (r && r.ok) {
      const j = await r.json();
      const b3 = j && j.data && j.data.b_3;
      const b4 = j && j.data && j.data.b_4;
      if (b3) return b4 ? ('buvid3=' + b3 + '; buvid4=' + b4) : ('buvid3=' + b3);
    }
  } catch (_) {}
  return 'buvid3=glassmusic-anon';
}

async function resolveBilibiliPublic(host, query, expectedTitle) {
  const cookie = await fetchBilibiliAnonCookie(host);
  const searchURL = 'https://api.bilibili.com/x/web-interface/search/type?search_type=video&keyword='
    + encodeURIComponent(query) + '&page=1&page_size=6';
  const sResp = await host.net.fetch(searchURL, {
    headers: {
      'Referer': 'https://www.bilibili.com/',
      'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36',
      'Cookie': cookie
    },
    timeout: 8000
  });
  if (!sResp || !sResp.ok) return null;
  const sJson = await sResp.json();
  const list = (sJson && sJson.data && sJson.data.result) || [];
  for (let i = 0; i < list.length; i++) {
    const v = list[i];
    if (!v || !v.bvid) continue;
    const cleanTitle = String(v.title || '').replace(/<[^>]+>/g, '');
    if (isLikelyNonOriginal(cleanTitle, expectedTitle)) continue;

    const viewResp = await host.net.fetch('https://api.bilibili.com/x/web-interface/view?bvid=' + encodeURIComponent(v.bvid), {
      headers: { 'Referer': 'https://www.bilibili.com/', 'Cookie': cookie },
      timeout: 7000
    });
    if (!viewResp || !viewResp.ok) continue;
    const viewJson = await viewResp.json();
    const cid = viewJson && viewJson.data && viewJson.data.cid;
    if (!cid) continue;

    const playURL = 'https://api.bilibili.com/x/player/playurl?bvid=' + encodeURIComponent(v.bvid)
      + '&cid=' + cid + '&fnval=16&fourk=0';
    const pResp = await host.net.fetch(playURL, {
      headers: { 'Referer': 'https://www.bilibili.com/', 'Cookie': cookie },
      timeout: 7000
    });
    if (!pResp || !pResp.ok) continue;
    const pJson = await pResp.json();
    const audios = (pJson && pJson.data && pJson.data.dash && pJson.data.dash.audio) || [];
    if (audios.length > 0) {
      audios.sort(function(a, b) { return (b.bandwidth || 0) - (a.bandwidth || 0); });
      const best = audios[0];
      const streamURL = best.baseUrl || best.base_url;
      if (streamURL) {
        return {
          url: streamURL,
          format: 'm4a',
          quality: 'exhigh',
          channel: 'bilibili-anon',
          headers: {
            'Referer': 'https://www.bilibili.com/',
            'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36'
          }
        };
      }
    }
  }
  return null;
}

module.exports.activate = function(host) {
  host.sources.register({
    id: 'glassmusic-aggregator',
    capabilities: {
      'playback.audio@1': {
        foreignSongs: true,
        qualities: ['standard', 'higher', 'exhigh', 'lossless'],
        timeoutMs: 18000,
        async getAudioSource(item, quality) {
          const query = buildQuery(item);
          if (!query) {
            throw host.sources.error('invalid-item', '缺少曲目标题');
          }
          const expectedTitle = String((item && (item.title || item.name)) || '');
          const expectedDurationMs = Number((item && (item.durationMs || item.duration)) || 0);

          const ne = await resolveNetEasePublic(host, query, expectedTitle, expectedDurationMs);
          if (ne) return ne;

          const bili = await resolveBilibiliPublic(host, query, expectedTitle);
          if (bili) return bili;

          throw host.sources.error('no-stream', '聚合音源未匹配到可播完整流：' + query);
        }
      }
    }
  });
};

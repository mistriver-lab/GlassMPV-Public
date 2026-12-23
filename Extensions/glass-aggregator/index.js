'use strict';

// GlassMusic 聚合音源 v1.2.0 (Zero-Login Multi-Channel Audio Source Extension)
// Completely decoupled from any catalog account or login session.
// Internal channels (user-reorderable inside Aggregator settings):
//   - bilibili: Bilibili anonymous buvid resolver (prefers progressive MP4, falls back to standard AAC DASH 30280/30232/30216, excludes Dolby/FLAC)
//   - youtube:  YouTube InnerTube anonymous resolver (ANDROID_VR / IOS / IOS_MUSIC pure audio AAC or HLS)

const NOISE_KEYWORDS = [
  '翻唱', 'cover', '伴奏', '纯音乐', 'instrumental', 'karaoke',
  'dj版', 'remix', '变速', '降调', '升调', 'nightcore', 'live', '现场'
];

const BILI_DESKTOP_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const YT_INNERTUBE_KEY = 'AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8';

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

// MARK: - Channel 1: Bilibili (Progressive MP4 first -> Standard AAC DASH fallback)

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
      'User-Agent': BILI_DESKTOP_UA,
      'Cookie': cookie
    },
    timeout: 7000
  });
  if (!sResp || !sResp.ok) return null;
  const sJson = await sResp.json();
  const list = (sJson && sJson.data && sJson.data.result) || [];
  const standardAACIDs = { 30280: true, 30232: true, 30216: true };

  for (let i = 0; i < list.length; i++) {
    const v = list[i];
    if (!v || !v.bvid) continue;
    const cleanTitle = String(v.title || '').replace(/<[^>]+>/g, '');
    if (isLikelyNonOriginal(cleanTitle, expectedTitle)) continue;

    const viewResp = await host.net.fetch('https://api.bilibili.com/x/web-interface/view?bvid=' + encodeURIComponent(v.bvid), {
      headers: { 'Referer': 'https://www.bilibili.com/', 'User-Agent': BILI_DESKTOP_UA, 'Cookie': cookie },
      timeout: 6000
    });
    if (!viewResp || !viewResp.ok) continue;
    const viewJson = await viewResp.json();
    const cid = viewJson && viewJson.data && viewJson.data.cid;
    if (!cid) continue;

    // 1) Prefer progressive HTML5 MP4 (AVPlayer native direct playback, zero proxy stall)
    try {
      const progURL = 'https://api.bilibili.com/x/player/playurl?bvid=' + encodeURIComponent(v.bvid)
        + '&cid=' + cid + '&qn=64&fnval=1&platform=html5&high_quality=1';
      const progResp = await host.net.fetch(progURL, {
        headers: { 'Referer': 'https://www.bilibili.com/', 'User-Agent': BILI_DESKTOP_UA, 'Cookie': cookie },
        timeout: 6000
      });
      if (progResp && progResp.ok) {
        const progJson = await progResp.json();
        const progData = progJson && progJson.data;
        if (progData && progData.is_preview !== 1 && Array.isArray(progData.durl) && progData.durl.length > 0) {
          const directURL = progData.durl[0] && progData.durl[0].url;
          if (directURL) {
            return {
              url: directURL,
              format: 'm4a',
              quality: 'higher',
              channel: 'bilibili-mp4',
              headers: {
                'Referer': 'https://www.bilibili.com/',
                'User-Agent': BILI_DESKTOP_UA
              }
            };
          }
        }
      }
    } catch (_) {}

    // 2) Fallback: DASH standard AAC only (30280/30232/30216 or mp4a), strictly excluding Dolby (30250) & FLAC (30251)
    try {
      const dashURL = 'https://api.bilibili.com/x/player/playurl?bvid=' + encodeURIComponent(v.bvid)
        + '&cid=' + cid + '&qn=80&fnval=16&fnver=0&fourk=0';
      const pResp = await host.net.fetch(dashURL, {
        headers: { 'Referer': 'https://www.bilibili.com/', 'User-Agent': BILI_DESKTOP_UA, 'Cookie': cookie },
        timeout: 6000
      });
      if (!pResp || !pResp.ok) continue;
      const pJson = await pResp.json();
      const dashData = pJson && pJson.data;
      if (!dashData || dashData.is_preview === 1) continue;
      const rawAudios = (dashData.dash && dashData.dash.audio) || [];
      const playable = rawAudios.filter(function(a) {
        const id = Number(a && a.id) || 0;
        if (id === 30250 || id === 30251) return false;
        const codecs = String((a && a.codecs) || '').toLowerCase();
        if (codecs) return codecs.indexOf('mp4a') !== -1;
        const mime = String((a && (a.mimeType || a.mime_type)) || '').toLowerCase();
        return Boolean(standardAACIDs[id]) || mime.indexOf('audio/mp4') !== -1;
      });
      if (playable.length > 0) {
        playable.sort(function(a, b) {
          const aStd = standardAACIDs[Number(a.id) || 0] ? 1 : 0;
          const bStd = standardAACIDs[Number(b.id) || 0] ? 1 : 0;
          if (aStd !== bStd) return bStd - aStd;
          return (b.bandwidth || 0) - (a.bandwidth || 0);
        });
        const best = playable[0];
        const streamURL = best.baseUrl || best.base_url
          || (Array.isArray(best.backupUrl) && best.backupUrl[0])
          || (Array.isArray(best.backup_url) && best.backup_url[0]);
        if (streamURL) {
          return {
            url: streamURL,
            format: 'm4a',
            quality: 'exhigh',
            channel: 'bilibili-dash',
            headers: {
              'Referer': 'https://www.bilibili.com/',
              'User-Agent': BILI_DESKTOP_UA
            }
          };
        }
      }
    } catch (_) {}
  }
  return null;
}

// MARK: - Channel 2: YouTube InnerTube (ANDROID_VR / IOS / IOS_MUSIC)

function collectYouTubeVideoIDs(node, expectedTitle, out) {
  if (!node || out.length >= 4) return;
  if (Array.isArray(node)) {
    for (let i = 0; i < node.length; i++) {
      collectYouTubeVideoIDs(node[i], expectedTitle, out);
      if (out.length >= 4) return;
    }
    return;
  }
  if (typeof node !== 'object') return;
  if (node.videoRenderer && node.videoRenderer.videoId) {
    const vr = node.videoRenderer;
    const vid = String(vr.videoId);
    const runs = (vr.title && vr.title.runs) || [];
    const title = runs.map(function(r) { return r && r.text ? r.text : ''; }).join('') || String((vr.title && vr.title.simpleText) || '');
    if (vid && out.indexOf(vid) === -1 && !isLikelyNonOriginal(title, expectedTitle)) {
      out.push(vid);
      if (out.length >= 4) return;
    }
  }
  const keys = Object.keys(node);
  for (let i = 0; i < keys.length; i++) {
    const val = node[keys[i]];
    if (val && typeof val === 'object') {
      collectYouTubeVideoIDs(val, expectedTitle, out);
      if (out.length >= 4) return;
    }
  }
}

async function searchYouTubeVideoIDs(host, query, expectedTitle) {
  const url = 'https://www.youtube.com/youtubei/v1/search?key=' + YT_INNERTUBE_KEY + '&prettyPrint=false';
  const body = JSON.stringify({
    context: {
      client: {
        clientName: 'WEB',
        clientVersion: '2.20250301.00.00',
        hl: 'en',
        gl: 'US'
      }
    },
    query: query
  });
  const resp = await host.net.fetch(url, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'User-Agent': BILI_DESKTOP_UA
    },
    body: body,
    timeout: 7000
  });
  if (!resp || !resp.ok) return [];
  const json = await resp.json();
  const ids = [];
  collectYouTubeVideoIDs(json, expectedTitle, ids);
  return ids;
}

function extractInnerTubeAudioStream(json) {
  const sd = json && json.streamingData;
  if (!sd) return null;
  const adaptive = Array.isArray(sd.adaptiveFormats) ? sd.adaptiveFormats : [];
  let best = null;
  for (let i = 0; i < adaptive.length; i++) {
    const f = adaptive[i];
    if (!f || !f.url) continue;
    const mime = String(f.mimeType || '').toLowerCase();
    if (mime.indexOf('audio/mp4') === -1) continue;
    if (!best || (Number(f.bitrate) || 0) > (Number(best.bitrate) || 0)) {
      best = f;
    }
  }
  if (best && best.url) {
    return { url: best.url, format: 'm4a', quality: 'exhigh' };
  }
  if (sd.hlsManifestUrl) {
    return { url: sd.hlsManifestUrl, format: 'hls', quality: 'higher' };
  }
  return null;
}

async function resolveYouTubeVideo(host, videoId) {
  const clients = [
    {
      clientName: 'ANDROID_VR',
      clientVersion: '1.65.10',
      ua: 'com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
      extra: { androidSdkVersion: 32, osName: 'Android', osVersion: '12L' }
    },
    {
      clientName: 'IOS',
      clientVersion: '20.11.6',
      ua: 'com.google.ios.youtube/20.11.6 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
      extra: { deviceMake: 'Apple', deviceModel: 'iPhone16,2', osName: 'iOS', osVersion: '18.3.2' }
    }
  ];
  const playerURL = 'https://www.youtube.com/youtubei/v1/player?key=' + YT_INNERTUBE_KEY + '&prettyPrint=false';

  for (let i = 0; i < clients.length; i++) {
    const c = clients[i];
    try {
      const clientObj = Object.assign({
        clientName: c.clientName,
        clientVersion: c.clientVersion,
        hl: 'en',
        gl: 'US'
      }, c.extra);
      const resp = await host.net.fetch(playerURL, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': c.ua
        },
        body: JSON.stringify({
          videoId: videoId,
          context: { client: clientObj },
          contentCheckOk: true,
          racyCheckOk: true
        }),
        timeout: 6500
      });
      if (!resp || !resp.ok) continue;
      const json = await resp.json();
      const extracted = extractInnerTubeAudioStream(json);
      if (extracted && extracted.url) {
        return {
          url: extracted.url,
          format: extracted.format,
          quality: extracted.quality,
          channel: 'youtube-anon',
          headers: { 'User-Agent': c.ua }
        };
      }
    } catch (_) {}
  }
  return null;
}

async function resolveYouTubePublic(host, item, query, expectedTitle) {
  const knownID = item && item.youtubeVideoID ? String(item.youtubeVideoID).trim() : '';
  const ids = [];
  if (knownID) ids.push(knownID);
  if (ids.length === 0) {
    const searched = await searchYouTubeVideoIDs(host, query, expectedTitle);
    for (let i = 0; i < searched.length; i++) {
      if (ids.indexOf(searched[i]) === -1) ids.push(searched[i]);
    }
  }
  for (let i = 0; i < Math.min(ids.length, 2); i++) {
    const resolved = await resolveYouTubeVideo(host, ids[i]);
    if (resolved) return resolved;
  }
  return null;
}

// MARK: - Extension Entry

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

          const requestedOrder = Array.isArray(item && item.aggregatorChannels) && item.aggregatorChannels.length > 0
            ? item.aggregatorChannels
            : ['bilibili', 'youtube'];
          const excluded = new Set(
            Array.isArray(item && item.excludedChannels)
              ? item.excludedChannels.map(function(x) { return String(x || '').toLowerCase(); })
              : []
          );

          for (let i = 0; i < requestedOrder.length; i++) {
            const ch = String(requestedOrder[i] || '').toLowerCase();
            if (!ch || excluded.has(ch)) continue;
            if (ch === 'bilibili') {
              const bili = await resolveBilibiliPublic(host, query, expectedTitle);
              if (bili) return bili;
            } else if (ch === 'youtube') {
              const yt = await resolveYouTubePublic(host, item, query, expectedTitle);
              if (yt) return yt;
            }
          }

          throw host.sources.error('no-stream', '聚合音源未匹配到可播完整流：' + query);
        }
      }
    }
  });
};

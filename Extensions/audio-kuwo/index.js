'use strict';

// GlassMusic Native-Backed Audio Extension: Kuwo 320K Official CDN Engine
// Installing and enabling this extension unlocks GlassMusic's native Swift Kuwo
// resolution pipeline (KuwoAudioResolver + 320K HTTPS Range + strict trial-clip filtering).

module.exports.activate = function (host) {
  host.sources.register({
    id: 'glassmusic-audio-kuwo',
    nativeEngine: 'kuwo',
    capabilities: {
      'playback.audio@1': {
        foreignSongs: true,
        nativeEngine: 'kuwo',
        qualities: ['standard', 'higher', 'exhigh'],
        async getAudioSource() {
          throw host.sources.error('native-engine-delegated', '由 GlassMusic 原生酷我 320K 引擎接管解析');
        }
      }
    }
  });
};

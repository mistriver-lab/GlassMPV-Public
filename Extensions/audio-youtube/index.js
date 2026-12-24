'use strict';

// GlassMusic Native-Backed Audio Extension: YouTube Enhanced Engine
// Installing and enabling this extension unlocks GlassMusic's native Swift YouTube
// resolution pipeline (InnerTube multi-client + cookie auth + WebKit extractor + circuit breaker).

module.exports.activate = function (host) {
  host.sources.register({
    id: 'glassmusic-audio-youtube',
    nativeEngine: 'youtube',
    capabilities: {
      'playback.audio@1': {
        foreignSongs: true,
        nativeEngine: 'youtube',
        qualities: ['standard', 'higher', 'exhigh'],
        async getAudioSource() {
          throw host.sources.error('native-engine-delegated', '由 GlassMusic 原生 YouTube 引擎接管解析');
        }
      }
    }
  });
};

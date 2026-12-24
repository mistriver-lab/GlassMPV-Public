'use strict';

// GlassMusic Native-Backed Audio Extension: Bilibili Enhanced Engine
// Installing and enabling this extension unlocks GlassMusic's native Swift Bilibili
// resolution pipeline (BilibiliAudioResolver + WBI + original-track scoring + DASH proxy).

module.exports.activate = function (host) {
  host.sources.register({
    id: 'glassmusic-audio-bilibili',
    nativeEngine: 'bilibili',
    capabilities: {
      'playback.audio@1': {
        foreignSongs: true,
        nativeEngine: 'bilibili',
        qualities: ['standard', 'higher', 'exhigh'],
        async getAudioSource() {
          throw host.sources.error('native-engine-delegated', '由 GlassMusic 原生 Bilibili 引擎接管解析');
        }
      }
    }
  });
};

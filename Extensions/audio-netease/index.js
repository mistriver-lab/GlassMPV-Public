'use strict';

// GlassMusic Native-Backed Audio Extension: NetEase Direct Engine

module.exports.activate = function (host) {
  host.sources.register({
    id: 'glassmusic-audio-netease',
    nativeEngine: 'netease',
    capabilities: {
      'playback.audio@1': {
        foreignSongs: true,
        nativeEngine: 'netease',
        qualities: ['standard', 'higher', 'exhigh'],
        async getAudioSource() {
          throw host.sources.error('native-engine-delegated', '由 GlassMusic 原生网易云引擎接管解析');
        }
      }
    }
  });
};

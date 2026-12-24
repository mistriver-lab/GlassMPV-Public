'use strict';

// GlassMusic Native-Backed Audio Extension: Piped Overseas Mirror Engine

module.exports.activate = function (host) {
  host.sources.register({
    id: 'glassmusic-audio-piped',
    nativeEngine: 'piped',
    capabilities: {
      'playback.audio@1': {
        foreignSongs: true,
        nativeEngine: 'piped',
        qualities: ['standard', 'higher', 'exhigh'],
        async getAudioSource() {
          throw host.sources.error('native-engine-delegated', '由 GlassMusic 原生 Piped 引擎接管解析');
        }
      }
    }
  });
};

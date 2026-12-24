'use strict';

// GlassMusic Native-Backed Audio Extension: Meting Public Aggregator Engine

module.exports.activate = function (host) {
  host.sources.register({
    id: 'glassmusic-audio-meting',
    nativeEngine: 'meting',
    capabilities: {
      'playback.audio@1': {
        foreignSongs: true,
        nativeEngine: 'meting',
        qualities: ['standard', 'higher'],
        async getAudioSource() {
          throw host.sources.error('native-engine-delegated', '由 GlassMusic 原生 Meting 引擎接管解析');
        }
      }
    }
  });
};

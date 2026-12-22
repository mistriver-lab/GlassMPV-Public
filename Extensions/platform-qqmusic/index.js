// GlassMusic Platform Extension: QQ Music (Track A: Account & Home Catalog)
module.exports.activate = function (host) {
  host.sources.register({
    id: "qq_music",
    platform: "qq_music",
    capabilities: {
      "auth@1": {
        getPlatformMeta: function () {
          return {
            platform: "qq_music",
            title: "QQ音乐",
            loginURL: "https://y.qq.com/"
          };
        }
      },
      "coda.home@1": {
        getPlatformId: function () {
          return "qq_music";
        }
      }
    }
  });
};

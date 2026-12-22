// GlassMusic Platform Extension: NetEase Cloud Music (Track A: Account & Home Catalog)
module.exports.activate = function (host) {
  host.sources.register({
    id: "netease",
    platform: "netease",
    capabilities: {
      "auth@1": {
        getPlatformMeta: function () {
          return {
            platform: "netease",
            title: "网易云音乐",
            loginURL: "https://music.163.com/#/login"
          };
        }
      },
      "coda.home@1": {
        getPlatformId: function () {
          return "netease";
        }
      }
    }
  });
};

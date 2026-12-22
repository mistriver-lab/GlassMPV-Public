// GlassMusic Platform Extension: Qishui Music (Track A: Account & Home Catalog)
module.exports.activate = function (host) {
  host.sources.register({
    id: "qishui",
    platform: "qishui",
    capabilities: {
      "auth@1": {
        getPlatformMeta: function () {
          return {
            platform: "qishui",
            title: "汽水音乐",
            loginURL: "https://www.douyin.com/"
          };
        }
      },
      "coda.home@1": {
        getPlatformId: function () {
          return "qishui";
        }
      }
    }
  });
};

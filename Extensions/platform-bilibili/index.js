// GlassMusic Platform Extension: Bilibili (Track A: Account & Favorites Sync)
module.exports.activate = function (host) {
  host.sources.register({
    id: "bilibili",
    platform: "bilibili",
    capabilities: {
      "auth@1": {
        getPlatformMeta: function () {
          return {
            platform: "bilibili",
            title: "Bilibili",
            loginURL: "https://passport.bilibili.com/login"
          };
        }
      }
    }
  });
};

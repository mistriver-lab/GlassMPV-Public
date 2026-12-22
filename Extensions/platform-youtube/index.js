// GlassMusic Platform Extension: YouTube Music (Track A: Account & Home Catalog)
module.exports.activate = function (host) {
  host.sources.register({
    id: "youtube",
    platform: "youtube",
    capabilities: {
      "auth@1": {
        getPlatformMeta: function () {
          return {
            platform: "youtube",
            title: "YouTube Music",
            loginURL: "https://music.youtube.com/"
          };
        }
      },
      "coda.home@1": {
        getPlatformId: function () {
          return "youtube";
        }
      }
    }
  });
};

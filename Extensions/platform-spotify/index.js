// GlassMusic Platform Extension: Spotify (Track A: Account & Home Catalog)
module.exports.activate = function (host) {
  host.sources.register({
    id: "spotify",
    platform: "spotify",
    capabilities: {
      "auth@1": {
        getPlatformMeta: function () {
          return {
            platform: "spotify",
            title: "Spotify",
            loginURL: "https://accounts.spotify.com/login"
          };
        }
      },
      "coda.home@1": {
        getPlatformId: function () {
          return "spotify";
        }
      }
    }
  });
};

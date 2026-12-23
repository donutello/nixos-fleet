{ fetchNextcloudApp }:

let
  # pinned: https://github.com/nextcloud-releases/files_fulltextsearch/releases
  version = "35.0.1";
in
fetchNextcloudApp {
  appName = "files_fulltextsearch";
  appVersion = version;
  description = "Index the content of your files";
  hash = "sha256-ybnQK/hhIHn3B3qC+ifqZMwIrBVuOSgfumvD4uUSDa8=";
  homepage = "https://github.com/nextcloud/files_fulltextsearch";
  license = "agpl3Plus";
  # The uploaded asset contains the compiled frontend and vendor tree;
  # GitHub's generated source archive does not.
  url = "https://github.com/nextcloud-releases/files_fulltextsearch/releases/download/v${version}/files_fulltextsearch-v${version}.tar.gz";
}

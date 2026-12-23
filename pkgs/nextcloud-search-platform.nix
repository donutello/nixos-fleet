{ fetchNextcloudApp }:

let
  # pinned: https://github.com/nextcloud-releases/fulltextsearch/releases
  version = "35.0.1";
in
fetchNextcloudApp {
  appName = "fulltextsearch";
  appVersion = version;
  description = "Core of the full-text search framework for Nextcloud";
  hash = "sha256-a0mPLY6STE8kgcOdKOPA6CbG865SZEGj1rVS/iOku2w=";
  homepage = "https://github.com/nextcloud/fulltextsearch";
  license = "agpl3Plus";
  # The uploaded asset contains the compiled frontend and vendor tree;
  # GitHub's generated source archive does not.
  url = "https://github.com/nextcloud-releases/fulltextsearch/releases/download/v${version}/fulltextsearch-v${version}.tar.gz";
}

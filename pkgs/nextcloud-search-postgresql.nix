{ fetchNextcloudApp }:

let
  # pinned: https://github.com/jplitza/fulltextsearch_sql/releases
  version = "1.5.2";
in
fetchNextcloudApp {
  appName = "fulltextsearch_sql";
  appVersion = version;
  description = "Index content using Nextcloud database";
  hash = "sha256-OvYP1nNNiMIQCPgk/UzMMv8P51K54R/p9FI9Q6+7Vbs=";
  homepage = "https://github.com/jplitza/fulltextsearch_sql";
  license = "agpl3Plus";
  # The uploaded asset contains the compiled frontend and vendor tree;
  # GitHub's generated source archive does not.
  url = "https://github.com/jplitza/fulltextsearch_sql/releases/download/v${version}/fulltextsearch_sql.tar.gz";
}

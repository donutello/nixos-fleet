"""Adds the local qBittorrent to a new qui, once: qui-register QUI CONFIG_DIR QBITTORRENT_URL."""

import http.cookiejar
import json
import os
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.request

qui, config_dir, qbittorrent = sys.argv[1:]
marker = os.path.join(config_dir, ".registered")
if os.path.exists(marker):
    sys.exit(0)

# A throwaway local account and a second port: nobody else learns the password, and the real service has no password login.
port = "7477"
password = secrets.token_urlsafe(32)
environment = dict(
    os.environ,
    QUI__HOST="127.0.0.1",
    QUI__PORT=port,
    QUI__OIDC_ENABLED="false",
    QUI__OIDC_DISABLE_BUILT_IN_LOGIN="false",
)
# An earlier run that stopped halfway left the account behind, so the password is set again.
for command, option in (("create-user", "--password"), ("change-password", "--new-password")):
    subprocess.run(
        [qui, command, "--config-dir", config_dir, "--username", "setup", option, password],
        env=environment,
        check=True,
    )
server = subprocess.Popen([qui, "serve", "--config-dir", config_dir], env=environment)
base = f"http://127.0.0.1:{port}/api"
# qui marks its session cookie Secure, after its public https address, and here the connection is plain loopback.
cookies = http.cookiejar.CookieJar(http.cookiejar.DefaultCookiePolicy(secure_protocols=("http", "https")))
opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cookies))


def call(path, body=None):
    request = urllib.request.Request(
        base + path,
        data=None if body is None else json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "X-Requested-With": "XMLHttpRequest"},
    )
    with opener.open(request, timeout=30) as answer:
        return json.loads(answer.read() or "null")


try:
    # The server takes a moment to listen.
    for attempt in range(60):
        try:
            call("/auth/login", {"username": "setup", "password": password})
            break
        except (urllib.error.URLError, OSError):
            if attempt == 59:
                raise
            time.sleep(1)
    instances = call("/instances")
    if not instances:
        call(
            "/instances",
            {"name": "qBittorrent", "host": qbittorrent, "username": "", "password": "", "hasLocalFilesystemAccess": True},
        )
finally:
    server.terminate()
    server.wait(timeout=60)

with open(marker, "w"):
    pass

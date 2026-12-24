{
  config,
  fleet,
  inputs,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib) mkOption types;

  cfg = config.router;
  site = fleet.sites.${config.homeRouter.site};
  routerName = site.router;
  routerAddress = site.addresses.${routerName}.address;

  openwrt = pkgs.callPackage "${inputs.nuci}/nix" {
    inherit (inputs) openwrt-imagebuilder;
  };

  # Reuse the host's evaluated policy instead of evaluating fleet-dependent modules again inside nuci.
  # A module given as a file's derivation would be read as settings, its build arguments among them. Plain data can't carry a
  # dependency on a store path; the deployment settings below keep the one on the local packages.
  moduleFor = value: {
    uci = builtins.fromJSON (builtins.unsafeDiscardStringContext (builtins.toJSON value));
  };

  # nuci's sops input cannot read agenix files; deployment supplies their values through its runtime directory.
  deployUci = config.uci // {
    secrets.sops.files = [ ];
  };
  rendered = openwrt.writeUci (moduleFor deployUci);

  # A clean flash followed by deployment proves that the complete settings survive without an old router state.
  imageUci = {
    inherit (config.uci) packageManager packages;
  };
  image = openwrt.buildFirmware {
    configuration = moduleFor imageUci;
    inherit (cfg.image) profile release;
  };

  sampleSanitizer = pkgs.writeText "router-sample.py" ''
    import json
    import re
    import sys

    placeholder = re.compile(r"@[A-Za-z0-9._-]+@")


    def replace(value):
        if isinstance(value, dict):
            return {key: replace(item) for key, item in value.items()}
        if isinstance(value, list):
            return [replace(item) for item in value]
        if isinstance(value, str):
            return placeholder.sub("sample", value)
        return value


    with open(sys.argv[1], encoding="utf-8") as source:
        document = json.load(source)
    document.pop("secrets", None)
    with open(sys.argv[2], "w", encoding="utf-8") as destination:
        json.dump(replace(document), destination, sort_keys=True)
  '';

  # Fixed non-secret substitutions exercise nuci's parser and validation without an age identity.
  sample =
    pkgs.runCommand "router-${routerName}-sample"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python3 ${sampleSanitizer} ${rendered.json} sample.json
        ${openwrt.nuci}/bin/nuci compile --no-sops sample.json > "$out"
      '';

  desiredSections = lib.sort (a: b: a < b) (
    lib.concatLists (
      lib.mapAttrsToList (
        configName: sections:
        if builtins.isAttrs sections then
          lib.concatLists (
            lib.mapAttrsToList (
              sectionName: section:
              lib.optional (builtins.isAttrs section && section ? _type) "${configName}.${sectionName}"
            ) sections
          )
        else
          [ ]
      ) config.uci.settings
    )
  );

  deploymentSettings = pkgs.writeText "router-${routerName}-deploy.json" (
    builtins.toJSON {
      address = routerAddress;
      archiveDirectory = cfg.deploy.archiveDirectory;
      configuration = toString rendered.json;
      deployer = cfg.deploy.from;
      inherit desiredSections;
      hostKey = cfg.deploy.hostKey;
      identityFile = cfg.deploy.identityFile;
      localPackages = map toString config.uci.packageSources.localPackages;
      name = routerName;
      packages = config.uci.packages;
      port = cfg.deploy.port;
      inherit (cfg.deploy) restart;
      secrets = lib.mapAttrs (_: secret: {
        inherit (secret) file variable;
      }) cfg.secrets;
      user = cfg.deploy.user;
      watchdogTimeout = config.uci.watchdogTimeout;
    }
  );

  # The pinned deployer disables host-key verification and writes a secret-bearing script in /tmp;
  # only its deterministic compiler is used here.
  deployScript =
    pkgs.writers.writePython3Bin "router-deploy-${routerName}"
      {
        flakeIgnore = [
          "E501"
          "W503"
        ];
      }
      ''
        import argparse
        import base64
        import fcntl
        import hashlib
        import io
        import json
        import os
        import re
        import shlex
        import socket
        import subprocess
        import sys
        import tarfile
        import tempfile
        import time
        from datetime import datetime, timezone
        from pathlib import Path


        STAGE = "/tmp/router-deploy"
        # What the last deployment declared, so that this one removes only what a deployment added.
        SECTIONS = "/etc/router-deploy-sections"


        class DeploymentError(Exception):
            pass


        def local_command(command, **kwargs):
            try:
                return subprocess.run(command, check=False, **kwargs)
            except subprocess.TimeoutExpired as error:
                raise DeploymentError(f"{command[0]} did not finish within {error.timeout} s") from error
            except OSError as error:
                raise DeploymentError(f"cannot execute {command[0]}") from error


        def secret_values(settings, secrets_root, runtime):
            configuration = Path(settings["configuration"]).read_text(encoding="utf-8")
            used = set(re.findall(r"@([A-Za-z0-9._-]+)@", configuration))
            declared = set(settings["secrets"])
            if used != declared:
                missing = ", ".join(sorted(used - declared)) or "none"
                extra = ", ".join(sorted(declared - used)) or "none"
                raise DeploymentError(
                    f"secret mapping mismatch; missing: {missing}; unused: {extra}"
                )

            rules = secrets_root / "secrets.nix"
            if not rules.is_file():
                raise DeploymentError("the secrets directory has no secrets.nix")

            values = {}
            environment = os.environ.copy()
            environment["AGENIX_RULES"] = str(rules)
            for placeholder, mapping in sorted(settings["secrets"].items()):
                relative = Path(mapping["file"])
                if (
                    relative.is_absolute()
                    or ".." in relative.parts
                    or relative.suffix != ".age"
                ):
                    raise DeploymentError(
                        f"{placeholder}: secret file must be a relative .age path"
                    )
                result = local_command(
                    [
                        "agenix",
                        "-d",
                        str(relative),
                        "-i",
                        "/etc/ssh/agenix_ed25519",
                    ],
                    cwd=secrets_root,
                    env=environment,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    timeout=30,
                )
                if result.returncode != 0:
                    raise DeploymentError(
                        f"{placeholder}: this machine cannot decrypt {relative}"
                    )
                try:
                    text = result.stdout.decode("utf-8")
                except UnicodeDecodeError as error:
                    raise DeploymentError(
                        f"{placeholder}: decrypted value is not UTF-8"
                    ) from error

                variable = mapping["variable"]
                if variable is None:
                    # Editors and most tools end a file with a newline.
                    text = text.removesuffix("\n")
                    if "\n" in text or "\r" in text:
                        raise DeploymentError(
                            f"{placeholder}: whole-file secret has more than one line"
                        )
                    values[placeholder] = text
                    continue

                assignments = {}
                for line in text.splitlines():
                    if not line:
                        continue
                    name, separator, value = line.partition("=")
                    if not separator or re.fullmatch(r"[A-Z][A-Z0-9_]*", name) is None:
                        raise DeploymentError(
                            f"{placeholder}: {relative} is not a NAME=value file"
                        )
                    assignments[name] = value
                if variable not in assignments:
                    raise DeploymentError(
                        f"{placeholder}: {relative} has no {variable} assignment"
                    )
                values[placeholder] = assignments[variable]

            destination = runtime / "values.json"
            with destination.open("w", encoding="utf-8") as stream:
                json.dump(values, stream)
            os.chmod(destination, 0o600)
            return destination, values


        def compile_plan(settings, secrets_file):
            result = local_command(
                [
                    "nuci",
                    "compile",
                    settings["configuration"],
                    "--no-sops",
                    "--secrets-dir",
                    str(secrets_file.parent),
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=60,
            )
            if result.returncode != 0 or not result.stdout:
                raise DeploymentError("nuci rejected the resolved configuration")
            return result.stdout


        def ssh_command(settings, runtime):
            identity = Path(settings["identityFile"])
            if not identity.is_absolute() or str(identity).startswith("/nix/store/"):
                raise DeploymentError("the deployer key must be a runtime absolute path")
            if not identity.is_file():
                raise DeploymentError("the deployer private key is missing")

            if settings["hostKey"] is None:
                raise DeploymentError("no host key is pinned yet: see the README")
            host_key = settings["hostKey"].strip()
            if not host_key or len(host_key.splitlines()) != 1:
                raise DeploymentError("the pinned router host key must be one public key")
            host = settings["address"]
            if settings["port"] != 22:
                host = f"[{host}]:{settings['port']}"
            known_hosts = runtime / "known-hosts"
            known_hosts.write_text(f"{host} {host_key}\n", encoding="utf-8")
            os.chmod(known_hosts, 0o600)

            return [
                "ssh",
                "-F",
                "/dev/null",
                "-T",
                "-p",
                str(settings["port"]),
                "-i",
                str(identity),
                "-o",
                "BatchMode=yes",
                "-o",
                "ConnectTimeout=5",
                "-o",
                "GlobalKnownHostsFile=/dev/null",
                "-o",
                "IdentitiesOnly=yes",
                "-o",
                "KbdInteractiveAuthentication=no",
                "-o",
                "LogLevel=ERROR",
                "-o",
                "PasswordAuthentication=no",
                "-o",
                "StrictHostKeyChecking=yes",
                "-o",
                "UpdateHostKeys=no",
                "-o",
                f"UserKnownHostsFile={known_hosts}",
                f"{settings['user']}@{settings['address']}",
            ]


        def remote(ssh, command, input_bytes=None, timeout=60):
            result = local_command(
                [*ssh, command],
                input=input_bytes,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=timeout,
            )
            return result


        def require_remote(result, message):
            if result.returncode != 0:
                raise DeploymentError(message)


        def check_deployer(settings):
            if os.geteuid() != 0:
                raise DeploymentError("run as root so the machine identity stays protected")
            if socket.gethostname() != settings["deployer"]:
                raise DeploymentError(
                    f"this router must be deployed from {settings['deployer']}"
                )
            result = local_command(
                ["ip", "-json", "route", "get", settings["address"]],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=10,
                text=True,
            )
            if result.returncode != 0:
                raise DeploymentError("the router has no local route")
            try:
                routes = json.loads(result.stdout)
            except json.JSONDecodeError as error:
                raise DeploymentError("cannot inspect the route to the router") from error
            if not routes or any("gateway" in route for route in routes):
                raise DeploymentError("router deployment is permitted only on its LAN")


        def declared_files(settings, values):
            """Every managed file as path, mode and contents; nuci itself renders only the uci commands."""
            document = json.loads(Path(settings["configuration"]).read_text(encoding="utf-8"))

            def fill(text):
                return re.sub(r"@([A-Za-z0-9._-]+)@", lambda match: values.get(match[1], match[0]), text)

            files = []
            for declared in document["files"]:
                path, content = declared["path"], declared["content"]
                if not path.startswith("/") or "\n" in path or "\r" in path:
                    raise DeploymentError("every deployed file needs a safe absolute path")
                if isinstance(content, dict):
                    body = base64.b64decode(content["base64"])
                else:
                    body = fill(content).encode("utf-8")
                checksum = declared.get("checksum")
                if checksum is not None and hashlib.sha256(body).hexdigest() != checksum:
                    raise DeploymentError(f"{path}: the contents don't match their checksum")
                files.append((path, 0o755 if declared["executable"] else 0o644, body))

            # Without this machine's own key the deployment would lock itself out.
            own = local_command(
                ["ssh-keygen", "-y", "-f", settings["identityFile"]],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=10,
                text=True,
            )
            if own.returncode != 0:
                raise DeploymentError("cannot read the deployer key's public half")
            keys = [*map(fill, document["sshKeys"]), own.stdout.strip()]
            files.append(("/etc/dropbear/authorized_keys", 0o600, ("\n".join(keys) + "\n").encode("utf-8")))
            sections = "".join(f"{section}\n" for section in settings["desiredSections"])
            files.append((SECTIONS, 0o600, sections.encode("utf-8")))
            return files


        def missing_packages(settings, ssh):
            """The local packages the router doesn't have yet in exactly this version."""
            result = remote(ssh, "apk list --installed 2>/dev/null")
            require_remote(result, "cannot list the router's packages")
            installed = {line.split(" ", 1)[0] for line in result.stdout.decode("utf-8", "replace").splitlines()}
            missing = []
            for filename in settings["localPackages"]:
                source = Path(filename)
                if not source.is_file() or source.suffix != ".apk":
                    raise DeploymentError("every local package must be a pinned, realised .apk file")
                # Behind the store's hash stands the release's own name.
                if source.stem[33:] not in installed:
                    missing.append(source)
            return missing


        def stage(ssh, files, packages):
            bundle_bytes = io.BytesIO()
            with tarfile.open(fileobj=bundle_bytes, mode="w") as bundle:
                members = [(f"file-{index}", body) for index, (_, _, body) in enumerate(files)]
                members += [(f"{index}.apk", source.read_bytes()) for index, source in enumerate(packages)]
                for name, body in members:
                    info = tarfile.TarInfo(name)
                    info.mode = 0o600
                    info.size = len(body)
                    bundle.addfile(info, io.BytesIO(body))

            # /tmp is memory on OpenWrt, and only root may enter the folder.
            result = remote(
                ssh,
                f"rm -rf {STAGE} && mkdir -m 700 {STAGE} && tar -xf - -C {STAGE}",
                bundle_bytes.getvalue(),
                timeout=120,
            )
            require_remote(result, "could not stage the files and packages")


        def package_install_command(settings, staged, option):
            packages = settings["packages"]
            for package in packages:
                if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9+_.-]*", package) is None:
                    raise DeploymentError(f"unsafe package name: {package}")
            if not packages and not staged:
                return None

            arguments = [shlex.quote(package) for package in packages]
            if staged:
                arguments.append("/tmp/router-deploy/*.apk")
            command = f"apk add {option}".rstrip()
            if staged:
                command += " --allow-untrusted"
            return command + " " + " ".join(arguments)


        def preflight_packages(settings, ssh, staged):
            command = package_install_command(settings, staged, "--simulate")
            if command is None:
                return
            # The image builder marks its own packages as incomplete and apk counts them as errors, so its status is never 0.
            # What the image already has needs no package index; anything newer does, and the internet with it.
            script = "\n".join(
                [
                    f"try() {{ out=$({command} 2>&1); }}",
                    "failed() { echo \"$out\" | grep -q ERROR: || ! echo \"$out\" | grep -q ' packages$'; }",
                    "try",
                    "if failed; then apk update; try; fi",
                    'echo "$out"',
                    "! failed",
                ]
            )
            result = remote(ssh, script, timeout=180)
            output = (result.stdout + result.stderr).decode("utf-8", errors="replace")
            if result.returncode != 0:
                raise DeploymentError(f"the packages cannot be installed:\n{output}")
            # Existing-package replacements cannot be restored from an old configuration archive.
            if re.search(r"\b(upgrading|downgrading|replacing)\b", output, re.IGNORECASE):
                raise DeploymentError(
                    "package upgrades require a newly flashed image so rollback stays complete"
                )


        def archive_settings(settings, ssh):
            directory = Path(settings["archiveDirectory"])
            directory.mkdir(parents=True, exist_ok=True, mode=0o700)
            os.chmod(directory, 0o700)
            timestamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
            destination = directory / f"{timestamp}.tar.gz"
            try:
                with destination.open("xb") as stream:
                    result = local_command(
                        [*ssh, "tar -C / -czf - etc/config"],
                        stdout=stream,
                        stderr=subprocess.PIPE,
                        timeout=60,
                    )
                os.chmod(destination, 0o600)
            except Exception:
                destination.unlink(missing_ok=True)
                raise
            if result.returncode != 0:
                destination.unlink(missing_ok=True)
                raise DeploymentError("could not archive the router's current settings")
            return destination


        def rollback_script(files):
            lines = [
                "#!/bin/sh",
                "set +e",
                "backup=/etc/.router-deploy-rollback",
                '[ -f "$backup/confirmed" ] && exit 0',
                'if [ -f "$backup/packages.before" ]; then',
                '  apk info -q > "$backup/packages.after"',
                '  while IFS= read -r package; do',
                '    if ! grep -Fqx "$package" "$backup/packages.before"; then',
                '      apk del "$package"',
                "    fi",
                '  done < "$backup/packages.after"',
                "fi",
                'if [ -f "$backup/world" ]; then',
                '  cp -a "$backup/world" /etc/apk/world',
                "fi",
                "rm -rf /etc/config",
                'cp -a "$backup/config" /etc/config',
            ]
            for index, (destination, _, _) in enumerate(files):
                quoted = shlex.quote(destination)
                lines.extend(
                    [
                        f'if [ -e "$backup/files/{index}" ]; then',
                        f'  mkdir -p "$(dirname {quoted})"',
                        f'  cp -a "$backup/files/{index}" {quoted}',
                        "else",
                        f"  rm -f {quoted}",
                        "fi",
                        f"rm -f {quoted}.tmp",
                    ]
                )
            lines.extend(
                [
                    "rm -f /etc/init.d/router-deploy-rollback",
                    "rm -f /etc/rc.d/S15router-deploy-rollback",
                    f"rm -rf {STAGE}",
                    "sync",
                    'rm -rf "$backup"',
                    "reboot -f",
                    "",
                ]
            )
            return "\n".join(lines)


        def transaction_script(settings, plan, files, staged):
            rollback = rollback_script(files)
            lines = [
                "#!/bin/sh",
                "set -eu",
                "backup=/etc/.router-deploy-rollback",
                # The pending snapshot contains credentials and therefore never belongs in /tmp.
                '[ ! -e "$backup" ] || exit 1',
                '[ ! -e /etc/init.d/router-deploy-rollback ] || exit 1',
                'mkdir -m 700 "$backup"',
                'cp -a /etc/config "$backup/config"',
                'apk info -q > "$backup/packages.before"',
                'if [ -f /etc/apk/world ]; then cp -a /etc/apk/world "$backup/world"; fi',
                'mkdir "$backup/files"',
            ]
            for index, (destination, _, _) in enumerate(files):
                quoted = shlex.quote(destination)
                lines.extend(
                    [
                        f"if [ -e {quoted} ] || [ -L {quoted} ]; then",
                        f'  cp -a {quoted} "$backup/files/{index}"',
                        "fi",
                    ]
                )

            lines.extend(
                [
                    "cat > \"$backup/rollback.sh\" <<'ROUTER_ROLLBACK_EOF'",
                    rollback,
                    "ROUTER_ROLLBACK_EOF",
                    'chmod 700 "$backup/rollback.sh"',
                    "cat > /etc/init.d/router-deploy-rollback <<'ROUTER_INIT_EOF'",
                    "#!/bin/sh /etc/rc.common",
                    "START=15",
                    "start() {",
                    "  [ -d /etc/.router-deploy-rollback ] || return 0",
                    "  sh /etc/.router-deploy-rollback/rollback.sh",
                    "}",
                    "ROUTER_INIT_EOF",
                    "chmod 755 /etc/init.d/router-deploy-rollback",
                    "ln -s ../init.d/router-deploy-rollback /etc/rc.d/S15router-deploy-rollback",
                    "(",
                    "  trap ''' HUP",
                    f"  sleep {settings['watchdogTimeout']}",
                    '  if [ ! -f "$backup/confirmed" ]; then',
                    '    sh "$backup/rollback.sh"',
                    "  fi",
                    ") >/dev/null 2>&1 </dev/null &",
                    'echo "$!" > "$backup/watchdog.pid"',
                ]
            )

            sections = next(index for index, (path, _, _) in enumerate(files) if path == SECTIONS)
            lines.extend(
                [
                    f"if [ -f {SECTIONS} ]; then",
                    "  while IFS= read -r section; do",
                    f'    grep -Fqx "$section" {STAGE}/file-{sections} || uci -q delete "$section" || true',
                    f"  done < {SECTIONS}",
                    "fi",
                ]
            )
            for index, (destination, mode, _) in enumerate(files):
                quoted = shlex.quote(destination)
                lines.extend(
                    [
                        f'mkdir -p "$(dirname {quoted})"',
                        f"cp {STAGE}/file-{index} {quoted}.tmp",
                        f"chmod {mode:o} {quoted}.tmp",
                        f"mv {quoted}.tmp {quoted}",
                    ]
                )

            if package_install_command(settings, staged, "") is not None:
                lines.append("complete() {")
                for package in settings["packages"]:
                    lines.append(
                        f"  apk info --installed {shlex.quote(package)} >/dev/null || {{ echo '{package} is missing' >&2; return 1; }}"
                    )
                for package in settings["localPackages"]:
                    name = shlex.quote(Path(package).stem[33:])
                    lines.append(
                        f"  apk list --installed 2>/dev/null | cut -d' ' -f1 | grep -Fqx {name}"
                        f" || {{ echo {name} is missing >&2; return 1; }}"
                    )
                lines.append("}")
                # A new router gets its internet from this very deployment, and apk would first wait minutes for every
                # package index. So what the image has comes first, and the internet only when that isn't enough.
                # The status of apk says nothing (see the preflight): what counts is what is there afterwards.
                lines.append(f"{package_install_command(settings, staged, '--no-network')} >&2 || true")
                lines.append(f"complete || {package_install_command(settings, staged, "")} >&2 || true")
                lines.append("complete")

            suffix = "\n".join(
                [
                    "uci commit",
                    "reload_config",
                    *(
                        f"/etc/init.d/{service} enable && /etc/init.d/{service} restart || echo '{service} did not start' >&2"
                        for service in settings["restart"]
                    ),
                    'touch "$backup/applied"',
                    "",
                ]
            )
            prefix = "\n".join(lines) + "\n"
            return prefix.encode("utf-8") + plan + b"\n" + suffix.encode("utf-8")


        def confirm_deployment(settings, ssh):
            deadline = time.monotonic() + settings["watchdogTimeout"]
            while time.monotonic() < deadline:
                result = remote(
                    ssh,
                    "test -f /etc/.router-deploy-rollback/applied",
                    timeout=10,
                )
                if result.returncode == 0:
                    break
                time.sleep(2)
            else:
                raise DeploymentError("the router did not return; its rollback is armed")

            result = remote(
                ssh,
                "set -e; "
                "backup=/etc/.router-deploy-rollback; "
                'touch "$backup/confirmed"; '
                'if [ -f "$backup/watchdog.pid" ]; then '
                'kill "$(cat "$backup/watchdog.pid")" 2>/dev/null || true; fi; '
                "rm -f /etc/init.d/router-deploy-rollback "
                "/etc/rc.d/S15router-deploy-rollback; "
                f'rm -rf "$backup" {STAGE}',
                timeout=15,
            )
            require_remote(result, "deployment could not be confirmed; rollback remains armed")


        def main():
            parser = argparse.ArgumentParser(
                description="Render secrets in memory and deploy one OpenWrt router over pinned SSH."
            )
            # The wrapper gives the first.
            parser.add_argument("settings", type=Path, help=argparse.SUPPRESS)
            parser.add_argument("secrets_root", type=Path, help="the checkout's secrets directory")
            parser.add_argument(
                "--check",
                action="store_true",
                help="only render everything with the real secrets, without the router",
            )
            arguments = parser.parse_args()
            settings = json.loads(arguments.settings.read_text(encoding="utf-8"))

            if not arguments.check:
                check_deployer(settings)
            secrets_root = arguments.secrets_root.resolve()
            archive_directory = Path(settings["archiveDirectory"])
            archive_directory.mkdir(parents=True, exist_ok=True, mode=0o700)
            os.chmod(archive_directory, 0o700)
            lock = (archive_directory / "deploy.lock").open("w")
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as error:
                raise DeploymentError("another deployment for this router is running") from error

            # nuci requires JSON files; this root-only tmpfs directory keeps plaintext off disk and out of the store.
            with tempfile.TemporaryDirectory(prefix="router-deploy-", dir="/run") as temporary:
                runtime = Path(temporary)
                os.chmod(runtime, 0o700)
                ssh = ssh_command(settings, runtime)
                secrets_file, values = secret_values(settings, secrets_root, runtime)
                files = declared_files(settings, values)
                plan = compile_plan(settings, secrets_file)
                secrets_file.unlink()
                if arguments.check:
                    print(f"{settings['name']}: the secrets and settings are complete")
                    return

                transaction_started = False
                try:
                    packages = missing_packages(settings, ssh)
                    staged = bool(packages)
                    stage(ssh, files, packages)
                    preflight_packages(settings, ssh, staged)
                    archive = archive_settings(settings, ssh)
                    transaction_started = True
                    result = remote(
                        ssh,
                        "sh -s",
                        transaction_script(settings, plan, files, staged),
                        timeout=settings["watchdogTimeout"] + 60,
                    )
                    if result.returncode != 0:
                        reason = result.stderr.decode("utf-8", errors="replace")[-2000:]
                        raise DeploymentError(
                            f"the transaction did not complete; its rollback is armed:\n{reason}"
                        )
                    sys.stderr.write(result.stderr.decode("utf-8", errors="replace"))
                    confirm_deployment(settings, ssh)
                except Exception:
                    if not transaction_started:
                        remote(ssh, f"rm -rf {STAGE}", timeout=15)
                    raise

            print(f"Deployed {settings['name']}; previous settings: {archive}")


        if __name__ == "__main__":
            try:
                main()
            except DeploymentError as error:
                print(f"router-deploy: {error}", file=sys.stderr)
                sys.exit(1)
      '';

  deployer = pkgs.writeShellApplication {
    name = "router-deploy-${routerName}";
    runtimeInputs = [
      inputs.agenix.packages.${pkgs.stdenv.hostPlatform.system}.agenix
      pkgs.coreutils
      pkgs.iproute2
      pkgs.nix
      openwrt.nuci
      pkgs.openssh
    ];
    text = ''
      exec ${deployScript}/bin/router-deploy-${routerName} ${deploymentSettings} "$@"
    '';
  };
in
{
  options.router = {
    deploy = {
      archiveDirectory = mkOption {
        default = "/var/lib/router-deploy/${routerName}";
        type = types.str;
        description = "Root-only directory on the deploying machine for pre-change settings archives.";
      };
      from = mkOption {
        type = types.str;
        description = "Host name of the only machine permitted to deploy this router.";
      };
      hostKey = mkOption {
        default = null;
        type = types.nullOr types.str;
        description = "The router's pinned public SSH host key, or null until its first start has made one: nothing deploys before.";
      };
      identityFile = mkOption {
        type = types.str;
        description = "Runtime path of the authorised deployer private key; never a Nix store path.";
      };
      port = mkOption {
        default = 22;
        type = types.port;
      };
      restart = mkOption {
        default = [ ];
        type = types.listOf (types.strMatching "[a-z0-9-]+");
        description = "Services started anew after every deployment, in this order: those whose settings aren't in uci.";
      };
      user = mkOption {
        default = "root";
        type = types.str;
      };
    };

    image = {
      profile = mkOption {
        type = types.str;
        description = "OpenWrt image-builder profile for this router's exact board layout.";
      };
      release = mkOption {
        # pinned: https://downloads.openwrt.org/releases/
        default = "25.12.7";
        type = types.str;
      };
    };

    outputs = {
      deploy = mkOption {
        readOnly = true;
        type = types.package;
        description = "Deployer taking the checkout's secrets directory as its only argument.";
      };
      image = mkOption {
        readOnly = true;
        type = types.package;
        description = "Secret-free firmware derivation with the image artifacts directly in its output.";
      };
      render = mkOption {
        readOnly = true;
        type = types.path;
        description = "nuci's rendered JSON, retaining only deploy-secret references.";
      };
      sample = mkOption {
        readOnly = true;
        type = types.path;
        description = "Deterministic nuci-validated deployment plan rendered with non-secret sample values.";
      };
    };

    secrets = mkOption {
      default = { };
      type = types.attrsOf (
        types.submodule {
          options = {
            file = mkOption {
              type = types.str;
              description = "Secret path relative to the checkout's secrets directory.";
            };
            variable = mkOption {
              default = null;
              type = types.nullOr (types.strMatching "[A-Z][A-Z0-9_]*");
              description = "Assignment to select from a multi-value file, or null for the whole file.";
            };
          };
        }
      );
      description = "Mapping from each nuci placeholder name, without its @ delimiters, to its agenix value.";
    };
  };

  config = {
    assertions = [
      {
        assertion =
          lib.hasPrefix "/" cfg.deploy.identityFile && !lib.hasPrefix "/nix/store/" cfg.deploy.identityFile;
        message = "router.deploy.identityFile must be an absolute runtime path outside the Nix store.";
      }
      {
        assertion =
          lib.hasPrefix "/" cfg.deploy.archiveDirectory
          && !lib.hasPrefix "/tmp/" cfg.deploy.archiveDirectory
          && !lib.hasPrefix "/nix/store/" cfg.deploy.archiveDirectory;
        message = "router.deploy.archiveDirectory must be persistent and outside /tmp and the Nix store.";
      }
    ];

    router.outputs = {
      inherit image sample;
      deploy = deployer;
      render = rendered.json;
    };
  };
}

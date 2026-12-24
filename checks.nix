{
  base,
  fleet,
  fleetRoot,
  hosts,
  modules,
  pkgs,
}:

let
  inherit (pkgs) lib;

  baseExample = fleetRoot == base + "/templates/fleet";
  hostNames = lib.attrNames hosts;
  sourceRoots = if baseExample then [ base ] else [ fleetRoot ];

  pass = name: pkgs.runCommand "check-${name}" { } "touch $out";

  gate =
    name: failures:
    if failures == [ ] then
      pass name
    else
      pkgs.runCommand "check-${name}"
        {
          failures = lib.concatStringsSep "\n" failures;
        }
        ''
          printf '%s\n' "$failures" >&2
          exit 1
        '';

  # Fail on a host whose complete system cannot be planned; the derivation path is forced but never made a dependency.
  evaluationChecks = lib.mapAttrs' (
    name: host:
    lib.nameValuePair "evaluate-${name}" (
      builtins.seq host.config.system.build.toplevel.drvPath (pass "evaluate-${name}")
    )
  ) hosts;

  graphFiles =
    graph: lib.concatMap (module: [ (toString module.file) ] ++ graphFiles module.imports) graph;

  importedFiles = lib.unique (lib.concatMap (host: graphFiles host.graph) (lib.attrValues hosts));

  isImported =
    path:
    let
      candidate = toString path;
    in
    lib.any (file: file == candidate || file == "${candidate}/default.nix") importedFiles;

  moduleDirectories =
    if baseExample then
      [
        (base + "/modules")
        (base + "/profiles")
      ]
    else
      [ (fleetRoot + "/modules") ];

  checkedModules = lib.filterAttrs (
    _: path:
    lib.any (directory: lib.hasPrefix "${toString directory}/" (toString path)) moduleDirectories
  ) modules;

  unusedModules = lib.filter (name: !isImported checkedModules.${name}) (
    lib.attrNames checkedModules
  );
  unusedHosts = lib.filter (name: !isImported (fleetRoot + "/hosts/${name}")) hostNames;

  importFailures =
    map (name: "Module or profile '${name}' is not imported by any host.") unusedModules
    ++ map (
      name: "Host directory '${name}' does not appear in its evaluated import graph."
    ) unusedHosts;

  dependencyFields = [
    "after"
    "before"
    "bindsTo"
    "conflicts"
    "onFailure"
    "onSuccess"
    "partOf"
    "requiredBy"
    "requires"
    "requisite"
    "upheldBy"
    "upholds"
    "wantedBy"
    "wants"
  ];

  unitReport = units: {
    known =
      lib.attrNames units ++ lib.concatMap (definition: definition.aliases or [ ]) (lib.attrValues units);
    references = lib.concatLists (
      lib.mapAttrsToList (
        unitName: definition:
        lib.concatMap (
          field:
          map (reference: {
            inherit field reference;
            unit = unitName;
          }) (definition.${field} or [ ])
        ) dependencyFields
      ) units
    );
  };

  unitData = config: {
    homeAssistant = config.services.home-assistant.enable or false;
    # systemd makes these itself, from /etc/fstab.
    mounts =
      let
        utils = import (pkgs.path + "/nixos/lib/utils.nix") { inherit config lib pkgs; };
      in
      map (mount: "${utils.escapeSystemdPath mount}.mount") (lib.attrNames config.fileSystems);
    system = unitReport config.systemd.units;
    user = unitReport config.systemd.user.units;
  };

  packageUnitDirectories =
    config:
    let
      packages = [ config.systemd.package ] ++ config.systemd.packages;
      directories = [
        "example/systemd/system"
        "example/systemd/user"
        "lib/systemd/system"
        "lib/systemd/user"
        "share/systemd/user"
      ];
    in
    lib.concatMap (package: map (directory: "${package}/${directory}") directories) packages;

  unitReferenceScript = pkgs.writeText "check-unit-references.py" ''
    import json
    import os
    from pathlib import Path
    import re
    import sys

    report_path, output_path, *directories = sys.argv[1:]
    with open(report_path, encoding="utf-8") as report_file:
        report = json.load(report_file)

    known = {
        "system": set(report["system"]["known"]) | set(report["mounts"]),
        "user": set(report["user"]["known"]),
    }

    for directory in directories:
        scope = "user" if directory.endswith("/user") else "system"
        if not os.path.isdir(directory):
            continue
        with os.scandir(directory) as entries:
            for entry in entries:
                if entry.is_symlink() or entry.is_file(follow_symlinks=False):
                    known[scope].add(entry.name)

    missing = []
    for scope in ("system", "user"):
        for item in report[scope]["references"]:
            target = item["reference"]
            home_assistant_database = (
                scope == "system"
                and report["homeAssistant"]
                and item["unit"] == "home-assistant"
                and item["field"] == "after"
                and target in {"mysql.service", "postgresql.target"}
            )
            # Devices and swap areas are units systemd names itself, on the machine.
            if home_assistant_database or target.endswith((".device", ".swap")):
                continue
            template = re.sub(r"@[^.]*\.", "@.", target)
            if target not in known[scope] and template not in known[scope]:
                missing.append(
                    f"{scope}: {item['unit']}.{item['field']} "
                    f"names missing unit {target}"
                )

    if missing:
        print("Unresolved systemd unit references:", file=sys.stderr)
        for item in sorted(missing):
            print(f"  {item}", file=sys.stderr)
        sys.exit(1)

    Path(output_path).touch()
  '';

  # Fail on a normalized dependency or ordering reference no configured unit, alias, package unit or template satisfies.
  unitChecks = lib.mapAttrs' (
    name: host:
    let
      inherit (host) config;
      report = pkgs.writeText "unit-references-${name}.json" (builtins.toJSON (unitData config));
    in
    lib.nameValuePair "units-${name}" (
      pkgs.runCommand "check-units-${name}"
        {
          nativeBuildInputs = [ pkgs.python3 ];
        }
        ''
          python3 ${unitReferenceScript} ${report} "$out" ${lib.escapeShellArgs (packageUnitDirectories config)}
        ''
    )
  ) hosts;

  configuredHostNames = map (host: host.config.networking.hostName) (lib.attrValues hosts);
  hostDnsNames = lib.unique (hostNames ++ configuredHostNames);
  sites = fleet.sites or { };
  addressNames = lib.concatMap (site: lib.attrNames (site.addresses or { })) (lib.attrValues sites);
  machineNames = lib.unique (hostDnsNames ++ addressNames);

  virtualHosts = lib.concatMap (
    host: lib.attrNames (host.config.services.nginx.virtualHosts or { })
  ) (lib.attrValues hosts);

  cacheKeyName = lib.head (lib.splitString ":" fleet.cache.publicKey);
  collidingServices = lib.filter (
    virtualHost: lib.elem virtualHost (map (hostName: "${hostName}.${fleet.domain}") hostDnsNames)
  ) virtualHosts;

  fleetFailures =
    lib.optional (
      cacheKeyName != "${fleet.cache.name}-1"
    ) "The cache signing-key name does not move with fleet.cache.name."
    ++ lib.optional (
      fleet.cache.url != "https://${fleet.cache.name}"
    ) "The cache URL and cache name disagree."
    ++ map (
      virtualHost: "Service virtual host '${virtualHost}' is named after a host."
    ) collidingServices;

  # Most servers are registered inside the boxes, which are containers of their host.
  # A container that boots a host of the fleet has no configuration of its own and is read as that host.
  mcpEntries = lib.mergeAttrsList (
    lib.concatMap (
      host:
      map (config: config.homelab.mcp or { }) (
        [ host.config ]
        ++ map (container: container.config) (lib.attrValues (removeAttrs host.config.containers hostNames))
      )
    ) (lib.attrValues hosts)
  );

  kebabCase = name: builtins.match "[a-z0-9]+(-[a-z0-9]+)*" name != null;
  camelCase = name: builtins.match "[a-z][A-Za-z0-9]*" name != null;

  invalidKebabNames = lib.filter (name: !kebabCase name) (
    hostNames ++ lib.attrNames modules ++ lib.attrNames mcpEntries
  );
  invalidCamelNames = lib.filter (name: !camelCase name) (
    lib.attrNames fleet
    ++ lib.attrNames sites
    ++ lib.attrNames (fleet.people or { })
    # A machine keeps its own name here.
    ++ lib.subtractLists hostNames addressNames
  );

  nameFailures =
    map (name: "'${name}' is not a kebab-case host, module or MCP entry name.") invalidKebabNames
    ++ map (name: "'${name}' is not a camelCase fleet value name.") invalidCamelNames;

  secretsDirectory = fleetRoot + "/secrets";
  secretsExist = builtins.pathExists secretsDirectory;
  secretsList = secretsDirectory + "/secrets.nix";
  secretRules = if builtins.pathExists secretsList then import secretsList else { };

  ageFilesUnder =
    directory: prefix:
    lib.concatLists (
      lib.mapAttrsToList (
        name: type:
        let
          relative = if prefix == "" then name else "${prefix}/${name}";
        in
        if type == "directory" then
          ageFilesUnder (directory + "/${name}") relative
        else if lib.hasSuffix ".age" name then
          [ relative ]
        else
          [ ]
      ) (builtins.readDir directory)
    );

  secretFiles = if secretsExist then ageFilesUnder secretsDirectory "" else [ ];
  secretInventory = pkgs.writeText "secret-inventory.json" (
    builtins.toJSON {
      expected = secretRules;
      hosts = hostNames;
      present = secretFiles;
    }
  );

  secretsScript = pkgs.writeText "check-secret-recipients.py" ''
    import base64
    import binascii
    from collections import Counter
    import hashlib
    import json
    from pathlib import Path
    import re
    import sys

    inventory_path, secrets_path, output_path = sys.argv[1:]
    root = Path(secrets_path)
    with open(inventory_path, encoding="utf-8") as inventory_file:
        inventory = json.load(inventory_file)

    expected = inventory["expected"]
    present = set(inventory["present"])
    listed = set(expected)
    hosts = set(inventory["hosts"])
    errors = []
    secret_name = re.compile(
        r"[a-z0-9]+(?:-[a-z0-9]+)*/[a-z0-9]+(?:-[a-z0-9]+)*\.age"
    )
    armor_begin = b"-----BEGIN AGE ENCRYPTED FILE-----"
    armor_end = b"-----END AGE ENCRYPTED FILE-----"

    def read_age_header(path):
        """Stop at the header MAC without decrypting or consuming the payload."""
        with path.open("rb") as stream:
            first = stream.readline()
            if first.strip() == armor_begin:
                decoded = bytearray()
                for line in stream:
                    stripped = line.strip()
                    if stripped == armor_end:
                        break
                    if not stripped:
                        continue
                    decoded.extend(base64.b64decode(stripped, validate=True))
                    marker = re.search(br"(?m)^--- ", decoded)
                    if marker:
                        return True, bytes(decoded[: marker.start()]).decode("ascii")
                raise ValueError("armored file has no complete age header")

            lines = [first]
            for line in stream:
                lines.append(line)
                if line.startswith(b"--- "):
                    break
            raw = b"".join(lines)
            marker = re.search(br"(?m)^--- ", raw)
            if marker:
                raw = raw[: marker.start()]
            return False, raw.decode("ascii")

    def recipient_tag(public_key):
        fields = public_key.split()
        if len(fields) < 2 or fields[0] not in {"ssh-ed25519", "ssh-rsa"}:
            raise ValueError("recipient is not an SSH public key supported by age")
        key_bytes = base64.b64decode(fields[1], validate=True)
        digest = hashlib.sha256(key_bytes).digest()[:4]
        return fields[0], base64.b64encode(digest).decode("ascii").rstrip("=")

    for name in sorted(listed - present):
        errors.append(f"{name}: listed secret file is missing")
    for name in sorted(present - listed):
        errors.append(f"{name}: encrypted file is absent from secrets.nix")

    for name in sorted(listed | present):
        if not secret_name.fullmatch(name):
            errors.append(f"{name}: secret path is not kebab-case <machine>/<name>.age")
            continue
        directory, filename = name.split("/", 1)
        if directory != "shared" and directory not in hosts:
            errors.append(f"{name}: secret directory is neither shared nor a host")
        if "-" not in filename[:-4]:
            errors.append(f"{name}: secret filename lacks its person or role qualifier")

        if name not in listed or name not in present:
            continue
        rule = expected[name]
        if rule.get("armor") is not True:
            errors.append(f"{name}: secrets.nix does not declare an armored text file")
        keys = rule.get("publicKeys", [])
        if not keys:
            errors.append(f"{name}: no recipients are declared")
            continue
        if len(keys) != len(set(keys)):
            errors.append(f"{name}: a recipient key is declared more than once")

        try:
            armored, header = read_age_header(root / name)
        except (OSError, UnicodeError, ValueError, binascii.Error) as error:
            errors.append(f"{name}: cannot read age header: {error}")
            continue

        if not armored:
            errors.append(f"{name}: secret is not age-armored text")
        if not header.startswith("age-encryption.org/v1\n"):
            errors.append(f"{name}: invalid age header")
            continue

        stanzas = re.findall(r"^-> (\S+)(?:\s+(\S+))?.*$", header, re.MULTILINE)
        recipients = []
        for kind, value in stanzas:
            if kind.endswith("-grease"):
                continue
            if kind not in {"ssh-ed25519", "ssh-rsa"} or not value:
                errors.append(f"{name}: header has a non-SSH recipient")
                continue
            recipients.append((kind, value))
        if len(recipients) != len(set(recipients)):
            errors.append(f"{name}: header has a duplicate recipient stanza")

        try:
            expected_recipients = [recipient_tag(key) for key in keys]
        except (ValueError, IndexError, binascii.Error) as error:
            errors.append(f"{name}: invalid declared recipient: {error}")
            continue
        if Counter(recipients) != Counter(expected_recipients):
            errors.append(f"{name}: header recipients differ from secrets.nix")

    if errors:
        print("Secret recipient check failed:", file=sys.stderr)
        for error in errors:
            print(f"  {error}", file=sys.stderr)
        sys.exit(1)

    Path(output_path).touch()
  '';

  # Fail on missing, unlisted, unarmored or incorrectly addressed secret files, comparing only age header stanzas.
  secretsCheck =
    if !secretsExist then
      pass "secrets"
    else
      pkgs.runCommand "check-secrets"
        {
          nativeBuildInputs = [ pkgs.python3 ];
        }
        ''
          python3 ${secretsScript} ${secretInventory} ${secretsDirectory} "$out"
        '';

  decisionsScript = pkgs.writeText "check-decisions.py" ''
    from datetime import datetime
    import json
    from pathlib import Path
    import re
    import sys

    base_root = Path(sys.argv[1])
    fleet_root = Path(sys.argv[2])
    output = Path(sys.argv[3])
    errors = []
    filename_pattern = re.compile(r"ADR-(\d{4})-[a-z0-9]+(?:-[a-z0-9]+)*\.md")
    required_sections = ["Context", "Decision", "Consequences", "Rejected options"]

    def validate_repository(root, required):
        records = {}
        decisions = root / "docs" / "decisions"
        index = root / "docs" / "README.md"

        if not decisions.is_dir():
            if required:
                errors.append(f"{root}: docs/decisions is missing")
        else:
            for path in sorted(decisions.glob("ADR-*.md")):
                match = filename_pattern.fullmatch(path.name)
                if not match:
                    errors.append(
                        f"{path}: decision filename does not follow ADR-NNNN-kebab-case.md"
                    )
                    continue
                number = match.group(1)
                if number in records:
                    errors.append(f"ADR-{number}: more than one decision file uses this number")
                    continue
                text = path.read_text(encoding="utf-8")
                status = ""
                records[number] = {"path": path, "status": status}

                if not re.search(rf"^# ADR-{number}: \S.*$", text, re.MULTILINE):
                    errors.append(
                        f"{path.name}: title is missing or its number differs from the filename"
                    )

                statuses = re.findall(r"^status: (\S.*)$", text, re.MULTILINE)
                if len(statuses) != 1 or not re.fullmatch(
                    r"accepted|superseded by ADR-\d{4}", statuses[0]
                ):
                    errors.append(
                        f"{path.name}: status must be accepted or superseded by ADR-NNNN"
                    )
                else:
                    status = statuses[0]
                    records[number]["status"] = status

                dates = re.findall(r"^date: (\S+)\s*$", text, re.MULTILINE)
                if len(dates) != 1:
                    errors.append(f"{path.name}: exactly one date field is required")
                elif dates[0] != "YYYY-MM-DD":
                    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", dates[0]):
                        errors.append(f"{path.name}: date is not YYYY-MM-DD")
                    else:
                        try:
                            datetime.strptime(dates[0], "%Y-%m-%d")
                        except ValueError:
                            errors.append(f"{path.name}: date is not a calendar date")

                positions = []
                for section in required_sections:
                    headings = list(
                        re.finditer(
                            rf"^## {re.escape(section)}\s*$", text, re.MULTILINE
                        )
                    )
                    if len(headings) != 1:
                        errors.append(
                            f"{path.name}: requires exactly one {section} section"
                        )
                    else:
                        positions.append(headings[0].start())
                if positions != sorted(positions):
                    errors.append(f"{path.name}: standard sections are out of order")

        index_text = ""
        if index.is_file():
            index_text = index.read_text(encoding="utf-8")
        elif required or decisions.is_dir():
            errors.append(f"{root}: docs/README.md is missing")

        indexed = {}
        for number, target in re.findall(
            r"^- \[ADR-(\d{4})\]\((decisions/[^)]+\.md)\)", index_text, re.MULTILINE
        ):
            if number in indexed:
                errors.append(f"ADR-{number}: decision index lists the number more than once")
            indexed[number] = target

        for number, record in sorted(records.items()):
            expected_target = f"decisions/{record['path'].name}"
            if indexed.get(number) != expected_target:
                errors.append(
                    f"ADR-{number}: decision index does not link to {expected_target}"
                )
            superseded = re.fullmatch(r"superseded by ADR-(\d{4})", record["status"])
            if superseded and superseded.group(1) not in records:
                errors.append(f"ADR-{number}: superseding decision does not exist")

        for number in sorted(set(indexed) - set(records)):
            errors.append(f"ADR-{number}: decision index names a missing record")

        return records

    base_records = validate_repository(base_root, True)
    fleet_records = validate_repository(fleet_root, False)
    fleet_visible_records = dict(base_records)
    fleet_visible_records.update(fleet_records)

    source_suffixes = {".md", ".nix", ".py", ".sh", ".toml", ".yaml", ".yml"}

    def check_references(root, records):
        for path in sorted(root.rglob("*")):
            if not path.is_file():
                continue
            relative = path.relative_to(root)
            if ".git" in relative.parts or path.suffix == ".age":
                continue
            # The project template's docs names are pages of the projects it generates, never references here.
            if relative.parts[-3:] == ("modules", "devbox", "templates.nix"):
                continue
            if path.suffix not in source_suffixes and ".githooks" not in relative.parts:
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except (OSError, UnicodeDecodeError):
                continue
            for number in re.findall(r"\bADR-(\d{4})\b", text):
                if number not in records:
                    errors.append(f"{path}: names missing decision ADR-{number}")

            if path.suffix == ".md":
                references = re.findall(
                    r"\]\((?:\.\./)*(docs/[A-Za-z0-9_./-]+\.md)(?:#[^)]*)?\)",
                    text,
                )
            else:
                references = re.findall(r"docs/[A-Za-z0-9_./-]+\.md", text)
            # The skills work on other repositories, whose pages these are.
            if "skills" in path.relative_to(root).parts:
                continue
            for reference in references:
                if not (root / reference).is_file():
                    errors.append(f"{path}: names missing page {reference}")

    check_references(base_root, base_records)
    if fleet_root != base_root:
        check_references(fleet_root, fleet_visible_records)

    if errors:
        print("Decision and document reference check failed:", file=sys.stderr)
        for error in sorted(set(errors)):
            print(f"  {error}", file=sys.stderr)
        sys.exit(1)

    output.touch()
  '';

  users = fleet.people or { };
  agentSites = fleet.agentSites or { };
  cache = fleet.cache or { };

  siteAddressValues = lib.concatMap (
    site:
    lib.optional (site ? network) site.network
    ++ lib.concatMap (
      entry: lib.optional (entry ? address) entry.address ++ lib.optional (entry ? mac) entry.mac
    ) (lib.attrValues (site.addresses or { }))
  ) (lib.attrValues sites);

  printerAddressValues = lib.concatMap (printer: lib.optional (printer ? address) printer.address) (
    lib.attrValues (fleet.printers or { })
  );

  userKeys = lib.concatMap (user: lib.optional (user ? fleetKey) user.fleetKey) (
    lib.attrValues users
  );

  generalData = pkgs.writeText "general-page-names.json" (
    builtins.toJSON {
      addresses = lib.unique (
        siteAddressValues ++ printerAddressValues ++ lib.attrValues (fleet.publicAddresses or { })
      );
      domains = lib.unique ([ fleet.domain ] ++ lib.optional (agentSites ? domain) agentSites.domain);
      keys = lib.filter (value: builtins.isString value && value != "") (
        userKeys
        ++ lib.attrValues (fleet.hostIdentities or { })
        ++ lib.attrValues (fleet.sshHostKeys or { })
        ++ lib.optional (agentSites ? hostKey) agentSites.hostKey
        ++ lib.optional (cache ? publicKey) cache.publicKey
        ++ lib.optional ((fleet.vpn or { }) ? usagePublicKey) fleet.vpn.usagePublicKey
      );
      machines = lib.unique (
        machineNames
        ++ lib.concatMap (site: lib.optional (site ? router) site.router) (lib.attrValues sites)
        ++ lib.optional (agentSites ? host) agentSites.host
      );
      people = lib.unique ((fleet.admins or [ ]) ++ lib.attrNames users);
      values = lib.optional (cache ? name) cache.name ++ lib.optional (cache ? url) cache.url;
    }
  );

  generalScript = pkgs.writeText "check-general-pages.py" ''
    import json
    from pathlib import Path
    import re
    import sys

    base_root = Path(sys.argv[1])
    fleet_root = Path(sys.argv[2])
    data = json.loads(Path(sys.argv[3]).read_text(encoding="utf-8"))
    output = Path(sys.argv[4])
    errors = set()

    names = sorted(set(data["machines"] + data["people"]), key=len, reverse=True)
    name_patterns = [
        (
            name,
            re.compile(
                rf"(?<![A-Za-z0-9]){re.escape(name)}(?![A-Za-z0-9])",
                re.IGNORECASE,
            ),
        )
        for name in names
        if name
    ]
    domains = [value for value in data["domains"] if value]
    addresses = [value for value in data["addresses"] if value]
    keys = [value for value in data["keys"] if value]
    values = [value for value in data["values"] if value]
    address_pattern = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}(?:/\d+)?\b")
    mac_pattern = re.compile(r"\b[0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5}\b")

    def scan(path, label, concrete_addresses):
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            return
        for line_number, line in enumerate(text.splitlines(), start=1):
            location = f"{label}:{line_number}"
            folded = line.casefold()
            for domain in domains:
                if domain.casefold() in folded:
                    errors.add(f"{location}: names fleet domain {domain}")
            for address in addresses:
                if address in line:
                    errors.add(f"{location}: names fleet network address {address}")
            for key in keys:
                if key in line:
                    errors.add(f"{location}: contains a fleet public key")
            for value in values:
                if value in line:
                    errors.add(f"{location}: names fleet cache {value}")
            for name, pattern in name_patterns:
                if pattern.search(line):
                    errors.add(f"{location}: names fleet machine or person {name}")
            if concrete_addresses and (
                address_pattern.search(line) or mac_pattern.search(line)
            ):
                errors.add(f"{location}: general page contains a concrete network address")

    for path in sorted(base_root.rglob("*")):
        if not path.is_file():
            continue
        relative = path.relative_to(base_root)
        if ".git" in relative.parts or path.suffix == ".age":
            continue
        scan(path, f"base/{relative}", False)

    def general_pages(root):
        pages = [
            root / "AGENTS.md",
            root / "ARCHITECTURE.md",
            root / "README.md",
            root / "docs" / "README.md",
        ]
        decisions = root / "docs" / "decisions"
        if decisions.is_dir():
            pages.extend(sorted(decisions.glob("*.md")))
        return [page for page in pages if page.is_file()]

    for page in general_pages(base_root):
        scan(page, f"base/{page.relative_to(base_root)}", True)
    for page in general_pages(fleet_root):
        scan(page, f"fleet/{page.relative_to(fleet_root)}", True)

    if errors:
        print("Fleet-specific value check failed:", file=sys.stderr)
        for error in sorted(errors):
            print(f"  {error}", file=sys.stderr)
        sys.exit(1)

    output.touch()
  '';

  lockPath = fleetRoot + "/flake.lock";
  lockExists = builtins.pathExists lockPath;
  lock = if lockExists then builtins.fromJSON (builtins.readFile lockPath) else { nodes = { }; };
  # Who may bring a nixpkgs of its own, and under which input; flake.nix gives the reason for each. Nix numbers the
  # lock's nodes as it finds them, so their names say nothing.
  ownNixpkgs = {
    hermes-agent = [ "nixpkgs" ];
    nixos-fleet = [
      "nixpkgs-mail"
      "nixpkgs-unstable"
    ];
    root = [ "nixpkgs" ];
  };
  isNixpkgs =
    name:
    let
      locked = lock.nodes.${name}.locked or { };
    in
    lib.toLower (locked.owner or "") == "nixos" && (locked.repo or "") == "nixpkgs";

  # A followed input is a path, not a node, so every nixpkgs node an input names is a package source of its own.
  lockFailures = lib.concatLists (
    lib.mapAttrsToList (
      owner: node:
      lib.mapAttrsToList (input: _: "flake.lock: '${owner}' brings a nixpkgs of its own as '${input}'.") (
        lib.filterAttrs (
          input: target:
          lib.isString target && isNixpkgs target && !lib.elem input (ownNixpkgs.${owner} or [ ])
        ) (node.inputs or { })
      )
    ) lock.nodes
  );

  mcpScript = pkgs.writeText "check-mcp-handshake.py" ''
    import json
    import os
    from pathlib import Path
    import selectors
    import subprocess
    import sys
    import time

    output = Path(sys.argv[1])
    command = sys.argv[2:]
    process = None

    def stop():
        if process is None or process.poll() is not None:
            return
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()

    def fail(message, stderr=b""):
        print(f"MCP start-up handshake failed: {message}", file=sys.stderr)
        if stderr:
            print(stderr.decode("utf-8", errors="replace"), file=sys.stderr)
        stop()
        sys.exit(1)

    try:
        process = subprocess.Popen(
            command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        os.set_blocking(process.stdout.fileno(), False)
        os.set_blocking(process.stderr.fileno(), False)
        selector = selectors.DefaultSelector()
        selector.register(process.stdout, selectors.EVENT_READ, "stdout")
        selector.register(process.stderr, selectors.EVENT_READ, "stderr")

        request = {
            "jsonrpc": "2.0",
            "id": 0,
            "method": "initialize",
            "params": {
                "protocolVersion": "2025-06-18",
                "capabilities": {},
                "clientInfo": {
                    "name": "nixos-fleet-check",
                    "version": "1",
                },
            },
        }
        process.stdin.write(json.dumps(request).encode("utf-8") + b"\n")
        process.stdin.flush()

        buffer = b""
        stderr = b""
        response = None
        deadline = time.monotonic() + 30
        while response is None and time.monotonic() < deadline:
            for key, _ in selector.select(timeout=max(0, deadline - time.monotonic())):
                try:
                    chunk = os.read(key.fileobj.fileno(), 65536)
                except BlockingIOError:
                    continue
                if not chunk:
                    selector.unregister(key.fileobj)
                    continue
                if key.data == "stderr":
                    stderr += chunk
                    continue
                buffer += chunk
                while b"\n" in buffer:
                    line, buffer = buffer.split(b"\n", 1)
                    try:
                        message = json.loads(line)
                    except (UnicodeDecodeError, json.JSONDecodeError):
                        continue
                    if message.get("id") == 0:
                        response = message
                        break
                if response is not None:
                    break
            if response is None and process.poll() is not None:
                fail(f"server exited with status {process.returncode}", stderr)

        if response is None:
            fail("timed out waiting for the initialize result", stderr)
        if "error" in response:
            fail(f"initialize returned {response['error']}", stderr)

        result = response.get("result")
        if not isinstance(result, dict):
            fail("initialize returned no result object", stderr)
        if not isinstance(result.get("protocolVersion"), str):
            fail("result has no protocolVersion", stderr)
        if not isinstance(result.get("capabilities"), dict):
            fail("result has no capabilities object", stderr)
        server_info = result.get("serverInfo")
        if (
            not isinstance(server_info, dict)
            or not isinstance(server_info.get("name"), str)
            or not isinstance(server_info.get("version"), str)
        ):
            fail("result has no complete serverInfo", stderr)

        notification = {
            "jsonrpc": "2.0",
            "method": "notifications/initialized",
        }
        process.stdin.write(json.dumps(notification).encode("utf-8") + b"\n")
        process.stdin.flush()
        process.stdin.close()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            stop()
    except (BrokenPipeError, OSError) as error:
        fail(str(error))

    output.touch()
  '';

  # Fail unless every registered server completes an initialize exchange and accepts the initialized notification.
  # Vikunja's and Trilium's are left out: they read their list of tools from the running service before they answer.
  mcpChecks =
    lib.mapAttrs'
      (
        name: entry:
        lib.nameValuePair "mcp-${name}" (
          pkgs.runCommand "check-mcp-${name}"
            {
              # What a server finds on a machine: a home, the certificates and its person's tokens.
              API_ACCESS_TOKEN = "none";
              GATEWAY_TOKEN_FILE = pkgs.writeText "no-token" "none";
              GITEA_ACCESS_TOKEN = "none";
              GITHUB_PERSONAL_ACCESS_TOKEN = "none";
              SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
              nativeBuildInputs = [ pkgs.python3 ];
            }
            ''
              export HOME="$TMPDIR"
              install -D ${pkgs.writeText "no-token" "none"} "$HOME/.config/nextcloud-mcp/app-password"
              python3 ${mcpScript} "$out" ${lib.escapeShellArgs ([ entry.stdio.command ] ++ entry.stdio.args)}
            ''
        )
      )
      (
        builtins.removeAttrs mcpEntries [
          "use-trilium"
          "use-vikunja"
        ]
      );

  routerOutputs = lib.filterAttrs (_: outputs: outputs ? sample) (
    lib.mapAttrs (_: host: host.config.router.outputs or { }) hosts
  );

  vpnOutputs = lib.filterAttrs (_: outputs: outputs ? sample) (
    lib.mapAttrs (_: host: host.config.homelab.vpn.outputs or { }) hosts
  );

  # Building the sample has sing-box check the VPN's configuration.
  vpnChecks = lib.mapAttrs' (
    name: outputs:
    lib.nameValuePair "vpn-${name}" (
      pkgs.runCommand "check-vpn-${name}" { } ''
        test -e ${outputs.sample}
        touch $out
      ''
    )
  ) vpnOutputs;

  # Building the sample output runs the router generator's own parser and validation with non-secret values.
  routerChecks = lib.mapAttrs' (
    name: outputs:
    lib.nameValuePair "router-${name}" (
      pkgs.runCommand "check-router-${name}" { } ''
        test -s ${outputs.sample}
        touch $out
      ''
    )
  ) routerOutputs;

  # Fail before a lock update can silently select the Moonraker integration when nixpkgs marks it broken.
  moonrakerCheck = gate "moonraker" (
    lib.optional (pkgs.home-assistant-custom-components.moonraker.meta.broken or false
    ) "pkgs.home-assistant-custom-components.moonraker is marked broken."
  );
in
{
  # Fail on bindings deadnix reports; underscore-prefixed intentional unused bindings remain exempt.
  dead-code =
    pkgs.runCommand "check-dead-code"
      {
        nativeBuildInputs = [ pkgs.deadnix ];
      }
      ''
        ${lib.concatMapStringsSep "\n" (root: ''
          cd ${root}
          deadnix --fail --hidden --no-underscore .
        '') sourceRoots}
        touch $out
      '';

  # Fail on malformed or unindexed decisions, dangling decision references and missing linked documentation pages.
  decisions =
    pkgs.runCommand "check-decisions"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python3 ${decisionsScript} ${base} ${fleetRoot} "$out"
      '';

  # Fail when the cache's related identities diverge or a service takes a host's own name.
  fleet = gate "fleet" fleetFailures;

  # Fail on any Nix file the repository formatter would rewrite.
  format =
    pkgs.runCommand "check-format"
      {
        nativeBuildInputs = [
          pkgs.git
          pkgs.nixfmt-tree
        ];
      }
      ''
        ${lib.concatMapStringsSep "\n" (root: ''
          rm -rf source
          cp --recursive ${root} source
          chmod -R u+w source
          cd source
          git init --quiet
          git add .
          treefmt --ci
          cd ..
        '') sourceRoots}
        touch $out
      '';

  # Fail on any enabled statix diagnostic.
  lint =
    pkgs.runCommand "check-lint"
      {
        nativeBuildInputs = [ pkgs.statix ];
      }
      ''
        ${lib.concatMapStringsSep "\n" (root: ''
          cd ${root}
          statix check .
        '') sourceRoots}
        touch $out
      '';

  # Fail on a lock that gives any input its own release package set beyond the declared exceptions.
  lock = gate "lock" lockFailures;

  # Fail on a feature of the repository under test, or a host directory, that no evaluated machine reaches.
  modules = gate "modules" importFailures;

  moonraker = moonrakerCheck;

  # Fail on repository-owned names outside the casing rules, including discovered MCP entry names.
  names = gate "names" nameFailures;

  secrets = secretsCheck;
}
// lib.optionalAttrs (fleet.publishesBase or false) {
  # The example's generic names cannot identify a leak; a real fleet's values can, across all base source and both repos' general pages.
  general =
    pkgs.runCommand "check-general-pages"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python3 ${generalScript} ${base} ${fleetRoot} ${generalData} "$out"
      '';
}
// evaluationChecks
// unitChecks
// mcpChecks
// routerChecks
// vpnChecks

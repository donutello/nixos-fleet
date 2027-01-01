# Binary cache

The cache is reproducible infrastructure, not backed-up service state. Harmonia keeps no service database or served
artefacts of its own: it reads the Nix store and its database, and generates metadata and signatures from them. The
nightly backup therefore excludes both the binary cache and the Nix store. A lost store is refilled by building and
registering its paths again, not by restoring a harmonia data directory.

The cache's durable configuration is the repository: its login file and signing secret are agenix files, its public
key is in `fleet.nix`, and its build and flake-input roots determine what collection retains.

## Logins

The serving host's `<host>/nix-cache-auth.age` holds one bcrypt htpasswd line per accepted login. A client's
`<host>/nix-cache-netrc.age` is only that client's credential file, not the server-side login database.

Machines belonging to one fleet ordinarily use its shared login. A machine outside that fleet gets a login of its
own, so it can be revoked without interrupting the fleet. A machine that must carry an independently revocable
credential can likewise have its own login instead of the shared one.

On a machine with an agenix identity, its `nix-cache-netrc.age` decrypts to `/run/agenix/nix-cache-netrc`, and the
base profile points Nix's `netrc-file` setting at that path. The root-run Nix daemon reads it when substituting.

### Create a login

1. Generate an independent random password for this login. Create its bcrypt line on an admin workstation:

   ```sh
   nix shell nixpkgs#apacheHttpd
   read -rp 'Login name: ' LOGIN
   htpasswd -nB "$LOGIN"
   ```

   Use the shared login's name when replacing the shared credential, or a unique name for an individually revocable
   login. `htpasswd` prompts for the password and prints the line to store; the password itself is never put in the
   repository.

2. From the fleet's `secrets/` directory, with an admin fleet key available to agenix, select and edit the
   server-side file:

   ```sh
   read -rp 'Cache host directory under secrets/: ' CACHE_HOST
   agenix -e "${CACHE_HOST}/nix-cache-auth.age"
   ```

   Add the new line, leaving every other login's line unchanged. If replacing an existing login's credentials,
   replace only the line with the same login name.

3. Give each client that will use this login its own netrc secret. Its single entry consists of three lines:
   `machine ` followed by the value of `fleet.cache.name`, then `login ` followed by the login name, then
   `password ` followed by the password generated above.

   For the shared login, edit every `<host>/nix-cache-netrc.age` entry whose comment in `secrets/secrets.nix` says
   that it uses the shared login. For an individual login, edit only that client's entry. Use `agenix -e` on the
   path named by the entry; do not copy another machine's encrypted file, because its recipients differ.

4. Switch the cache-serving host before asking a new client to use the login, then switch the clients. Existing
   logins remain valid while a new one is added.

### Revoke a login

Edit the serving host's `nix-cache-auth.age`, delete that login's bcrypt line, and switch that host. No other login
needs to change. This is sufficient to revoke an individual login even if its client still presents the old
password.

Revoking the shared login also cuts off every machine still using it. For a planned revocation, first create a
replacement login and switch every shared-login client to it; then remove the shared line. For an emergency
revocation, remove it immediately and repair client access afterwards.

When retiring a client's credential rather than merely disabling it, remove its netrc secret and its declaration in
`secrets/secrets.nix` together. Deleting only the encrypted file leaves the secrets check failing on a declared file
that is missing.

### A client without an agenix identity

A client without an agenix identity cannot decrypt a host secret at boot. Give it an individually revocable login,
encrypt its netrc entry to the admins alone, and have an admin write it onto the machine.

Decrypt that client's `nix-cache-netrc.age` with `agenix -d` on an admin workstation. On the client, place its
single netrc entry at `/etc/nix/netrc`, which is the path Nix reads when the base profile has no declared netrc
secret. Then set its ownership and permissions:

```sh
sudo chown root:root /etc/nix/netrc
sudo chmod 0600 /etc/nix/netrc
```

The file persists on the client and is readable by the root-run Nix daemon. After revoking that client's login on
the serving host, remove this file when the client is next available.

## Rotate the signing key

Rotation uses overlapping trust and overlapping signatures. Either side can switch first during the transition:
old clients can verify the old signature, while updated clients can also verify the new one.

1. Record the current value of `fleet.cache.publicKey` as the outgoing public key. Before changing the existing
   secret, make an encrypted copy of the serving host's `nix-cache-key.age` and declare it as a second, temporary
   secret with exactly the same recipients. Deploy that copy through `age.secrets`; it will let harmonia keep
   signing with the outgoing key.

2. Choose the new key name by incrementing the numeric suffix of the current cache key name. Do not reuse one key
   name for different key material. Generate the pair on an admin workstation:

   ```sh
   read -r -p 'New cache key name: ' KEY_NAME
   WORK_DIR=$(mktemp -d)
   umask 077
   nix key generate-secret --key-name "$KEY_NAME" > "$WORK_DIR/secret-key"
   nix key convert-secret-to-public < "$WORK_DIR/secret-key"
   ```

   The first command writes one secret-key line. The second prints its corresponding public-key line; deriving it
   this way also verifies that the two halves match.

3. Edit the serving host's `nix-cache-key.age` with `agenix -e` and replace its contents with the new secret-key
   line. Keep the temporary copy of the outgoing secret unchanged. Remove the temporary plaintext directory
   afterwards:

   ```sh
   rm -rf "$WORK_DIR"
   ```

4. Make the transition configuration contain all of the following:

   - Set `fleet.cache.publicKey` to the new public-key line.
   - Temporarily add the outgoing public key to every client's `nix.settings.trusted-public-keys`, alongside
     `fleet.cache.publicKey` and the upstream keys. The base profile sets the complete list with `lib.mkForce`, so
     make the temporary addition at the same priority rather than with an ordinary list assignment.
   - On the cache-serving host, set `services.harmonia.cache.signKeyPaths` to both the ordinary `nix-cache-key`
     secret's path and the temporary outgoing-key secret's path.

   Harmonia signs each response with every configured key. Signatures are generated when the response is served, so
   no existing narinfos or store paths need rewriting.

5. After the serving host switches, restart the service so that systemd supplies the changed key contents again:

   ```sh
   sudo systemctl restart harmonia.service
   ```

   Keep this transition configuration until every cache client, including manually updated and travelling machines,
   has run a commit containing both trusted public keys. Until then, the old signature keeps an unupdated client
   working and the new signature is already available to an updated one.

6. Once every client has the transition configuration, remove the outgoing public key from
   `trusted-public-keys`, remove the outgoing path from `signKeyPaths`, and remove the temporary secret's module,
   list and file declarations. The serving host then signs only with the new key, and subsequent client
   configurations trust only the new fleet key. Restart `harmonia.service` after that serving-host switch as well.

If a client cannot be confirmed to have taken the transition configuration, retain both signatures and both trusted
keys rather than creating a trust gap.

## Refill a lost store

A fresh, empty store makes the cache empty; there is no separate cache state to import. If the serving host itself
was lost, first bring it up with the installation procedure and make its agenix identity available. The following
refill can then rebuild and register the cache's contents. Any source or package that is neither retained locally
nor reachable must wait until its source becomes available again.

[config-builds](../config-builds/README.md) does the refill: it builds every machine from `main` and keeps a link to
each machine's last complete system. It skips a commit it has already built, so make it forget that one first:

```sh
sudo rm -f /var/lib/config-builds/built /var/lib/config-builds/failed
sudo systemctl start --no-block config-builds
journalctl -fu config-builds
```

Every finished path is in this machine's store at once, so harmonia serves it without a restart.

The links under `/var/lib/config-builds/systems`, the profile generations and the flake inputs, which belong to this
machine's own system, are what `harmonia-gc` keeps; it runs daily. `keep-derivations` and `keep-outputs` also keep what is needed to
build those systems again offline.

A container's links into the store, such as the development environments in a devbox's home, don't resolve as roots on
the host. Before each cleanup, `keep-container-roots` reads them from every container's folders and roots what they
point at in `/nix/var/nix/gcroots/containers`. If it can't read a folder, the cleanup doesn't run; a folder that isn't
there at all (a storage disk that is out) is skipped. Only symlinks count: a store path named inside a file, such as a
script's first line, is not kept by this.

No model weights, checkpoints or OCI images are restored by this procedure: they are kept outside the Nix store and
are not binary-cache contents.

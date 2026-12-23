# Limine Secure Boot

The machine owns its Secure Boot keys. Activation creates them under `/var/lib/sbctl` only when that key directory is
absent, reuses them on later switches and never rotates them automatically. Private keys and certificates are root-owned
and mode `0400`.

Private key material, including rotation backups, must never enter either repository, a Nix expression or the Nix store.
The configuration backup does not preserve `/var/lib/sbctl`; losing it is recovered by creating and enrolling new keys.

Limine has one signed EFI executable for all generations. Each install or switch regenerates the configuration, enrols
its checksum into that executable and signs it again. Kernels and initrds are protected by their checksums in that
configuration, not by individual sbctl signatures. The installer does not add them to sbctl's file database, so
`sbctl sign-all` is not a substitute for rebuilding after a key change.

## Check a new installation

Reboot after installation. If Secure Boot does not arm itself, enable it in the firmware setup menu and reboot again.
Then run the complete verification below. A machine whose keys are merely installed, or whose firmware remains in Setup
Mode, is not finished.

Automatic enrolment runs only when activation also creates the keys. If it failed, a later switch does not retry it;
follow “Enrolment did not complete” below.

## Verify enrolment and signatures

These checks are read-only and can be repeated at any time. Run all of them after installation, rotation, recovery or a
firmware key change:

```bash
sudo sbctl status
sudo sbctl list-enrolled-keys
sudo sbctl verify
```

The result is acceptable only when:

- `status` reports sbctl installed, Setup Mode disabled and Secure Boot enabled;
- `list-enrolled-keys` contains the machine's PK, KEK and db certificates, plus the Microsoft certificates, and those
  machine certificates match `/var/lib/sbctl/keys/PK/PK.pem`, `/var/lib/sbctl/keys/KEK/KEK.pem` and
  `/var/lib/sbctl/keys/db/db.pem`;
- `verify` reports every EFI image it lists as signed.

The certificate comparison is required. `status` reads firmware flags, while `verify` checks signatures against the keys
on disk; both can look healthy when firmware and disk hold different key hierarchies. Such a machine fails only on its
next boot.

## Rotate the signing keys

Rotate from a verified, normally booted system in User Mode, not Setup Mode. A full rotation authenticates the firmware
update with the existing PK, replaces PK, KEK and db, and enrols the new hierarchy. It preserves certificates owned by
other enrollees, including Microsoft's.

The old db certificate stops being trusted as soon as rotation updates firmware. Do not reboot between rotation and the
rebuild: sbctl re-signs only its file database, which does not contain Limine's boot files.

1. Rotate the keys:

   ```bash
   sudo sbctl rotate-keys
   ```

   By default, the old key directory is copied beneath `/var/tmp/sbctl` into a directory whose name begins
   `sbctl_backup_keys_` and ends with the rotation timestamp. The command prints the actual location. That location is
   temporary, so move the backup to durable root-only storage outside both repositories before rebooting. Alternatively,
   select an existing protected directory with `--backup-dir` when rotating.

2. Re-sign Limine and enrol the current configuration checksum:

   ```bash
   sudo nixos-rebuild switch
   ```

   This covers every retained generation because they all boot through the re-signed executable and regenerated
   configuration.

3. Reboot, then repeat the complete verification. It must show the new local certificates in firmware, Microsoft's
   certificates still enrolled and every boot file signed.

4. Only after that reboot and verification succeed may the old keys and rotation backup be deleted. Until then, the
   backup is the rollback path.

## Recover enrolment or keys

### Enrolment did not complete

Boot the installed system with Secure Boot off and leave the firmware in Setup Mode. The generated keys can be reused;
do not create another set. Enrol them and ensure the boot files are signed:

```bash
sudo sbctl enroll-keys --microsoft
sudo nixos-rebuild switch
```

Enable Secure Boot in firmware if necessary, reboot and run the complete verification.

### A rotation failed and its backup is available

Restore the old key directory with `sudo sbctl import-keys`, passing `--force` and setting `--directory` to the actual
backup directory printed by `rotate-keys`.

If rotation failed before changing firmware, run `sudo nixos-rebuild switch` after restoring the keys, then reboot and
verify. No firmware reset is needed.

If firmware already received the new keys, put it back into Setup Mode and re-enrol the restored hierarchy:

```bash
sudo sbctl reset
sudo sbctl enroll-keys --microsoft
sudo nixos-rebuild switch
```

Reboot, enable Secure Boot if necessary and verify before deleting any remaining new-key material.

### The private keys or sbctl database were lost

If the installed system still boots, create a replacement hierarchy, clear the stale firmware enrolment and enrol the
new keys:

```bash
sudo sbctl create-keys
sudo sbctl reset
sudo sbctl enroll-keys --microsoft
sudo nixos-rebuild switch
```

`reset` clears the Platform Key and enters Setup Mode. Where a machine also needs its firmware's default db and KEK
certificates, and its firmware provides them, add `--firmware-builtin` to `enroll-keys`; do not rely on that flag on
firmware without a default key list.

Reboot, enable Secure Boot if necessary and run the complete verification. Creating keys cannot reproduce the lost ones,
so anything signed only by the old hierarchy must be signed again by the rebuild.

### A reinstalled disk has keys the firmware does not trust

Firmware still holding the old db can refuse the freshly signed Limine executable before any generation starts. Clear
the Platform Key or disable Secure Boot in the firmware setup menu, then boot the installed system. This requires
physical firmware access when no installed system or external system is already running.

Once the reinstalled system is running, keep its newly generated keys and replace the stale enrolment:

```bash
sudo sbctl reset
sudo sbctl enroll-keys --microsoft
sudo nixos-rebuild switch
```

Reboot, re-enable Secure Boot if necessary and verify that the stale certificates are gone and Microsoft's remain.

### One generation fails, or no generation boots

If one generation's kernel, initrd or configuration checksum fails, select an older generation from Limine's menu and
run:

```bash
sudo nixos-rebuild switch
```

The rebuild regenerates the configuration and its enrolled checksum. An older generation helps only with per-generation
content: every generation uses the same EFI executable. If that executable is unsigned or signed by an untrusted key, no
generation is a workaround; use the rotation-rollback or stale-enrolment procedure above.

Changing Secure Boot keys, toggling Secure Boot or resetting firmware can invalidate a TPM disk seal. After opening the
disk with its passphrase, follow [bcachefs TPM unlock](../bcachefs-tpm-unlock/README.md) and the machine's own README to
seal it again.

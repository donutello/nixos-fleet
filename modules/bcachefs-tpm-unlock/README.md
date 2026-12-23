# bcachefs TPM unlock

This module extends the native bcachefs root unlock with an optional TPM-sealed passphrase. With
`homelab.storage.rootSealFile` unset or `null`, boot retains the ordinary interactive passphrase prompt. With a seal
file configured, the initrd first tries the TPM and, if that fails, falls back to the same interactive unlock. The
fallback waits without a timeout, so a broken seal does not make the disk inaccessible.

The module requires a bcachefs root, randomly encrypted swap and no resume device. Swap receives a new random key on
every boot, so hibernation is not available.

## Where the seal and passphrase live

Each machine has its own seal file. A fleet keeps that file in its repository under `hosts/<host>/`, beside the host's
`default.nix`, which assigns it to `homelab.storage.rootSealFile`. It is encrypted to that machine's TPM and may be
committed with the rest of the host's configuration. It cannot be shared with or unsealed by another machine.

The file's basename, including its suffix, is its `systemd-creds` credential name. Creation and decryption must use
exactly that name. Keep the filename stable; renaming the file requires creating the seal again with the new basename.
No particular filename is imposed by the base.

The root passphrase itself belongs in the fleet's password manager, in a copy that remains available while the machine
cannot boot. Never write it into either repository, a host README, a Nix expression or a recovery transcript. The seal
file is a convenience for booting, not a replacement for the passphrase.

The seal must be created on the machine that will use it, after its final Secure Boot keys have been enrolled and it
has booted with Secure Boot enabled. Use `systemd-creds` with only the local TPM2 key and a direct binding to PCR 7.
Do not add a host key, additional PCRs or a signed PCR policy. An initial install therefore starts without a seal and
uses the interactive prompt until these conditions are met.

Each importing host's `hosts/<host>/README.md` holds its actual seal-creation and resealing commands, including its
chosen filename and how the result is checked without exposing the passphrase. This page supplies only the common
rules.

## What invalidates a PCR 7 seal

PCR 7 records the Secure Boot state and the certificates that validate the boot chain. It does not directly record the
kernel, initrd or bootloader binaries.

| Change | Effect on the seal |
|---|---|
| Kernel, initrd or bootloader update validated by the same enrolled Secure Boot keys | Remains decryptable; those measurements belong to other PCRs |
| Boot files whose validation changes to a different enrolled certificate | Can invalidate it because PCR 7 also records the validating certificates |
| Enabling or disabling Secure Boot | Invalidates the current measurement |
| Changing PK, KEK, db or dbx, including key rotation, firmware reset or re-enrolment | Invalidates it |
| Firmware update that changes none of the Secure Boot variables | Leaves it decryptable |
| Firmware update that also changes Secure Boot state or certificates, including a dbx revocation update | Invalidates it |
| TPM or motherboard replacement | Invalidates it; decryption requires the original TPM and its storage root key |

An invalid seal does not damage the encrypted file system or change its passphrase. Restoring the exact previous
Secure Boot state may make an old seal readable again, but ordinary recovery is to use the passphrase and seal again
only after the machine reaches its intended final state.

## Recover with the passphrase and seal again

1. Boot the machine and enter its root passphrase at the interactive prompt. Obtain it from the fleet's password
   manager; do not try to recover it from the seal file.
2. Complete and verify any pending Secure Boot, firmware-key or hardware recovery before making another seal. Fleets
   using the Limine Secure Boot module should follow
   [its enrolment and recovery procedures](../limine-secure-boot/README.md) first.
3. On the booted target machine, follow `hosts/<host>/README.md` in the fleet repository. Its procedure creates the
   per-host file with the local-TPM2-only, PCR 7 policy and the credential name required by the file's basename.
4. Ensure the host assigns that file to `homelab.storage.rootSealFile`, then rebuild and switch so the initrd receives
   it. Commit the encrypted seal file with the host's configuration.
5. Reboot and confirm that the initrd reports that it unlocked the root file system using the TPM. If it falls back to
   the prompt, use the passphrase again and correct the Secure Boot state or the host's sealing procedure before
   relying on unattended unlock.

Resealing replaces only the encrypted wrapper around the existing passphrase. It neither rotates that passphrase nor
reformats the disk.

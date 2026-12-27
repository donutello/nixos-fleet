# COSMIC desktop

A machine imports either this module or `plasma-desktop`. Importing this module enables COSMIC and its greeter; there is no separate enable option.

## SSH passphrases

COSMIC has no graphical SSH passphrase prompt, so the module installs Zenity and points SSH's askpass helper at a small wrapper around its password dialog. The dialog accepts a pasted passphrase.

## Power and scheduling

COSMIC's NixOS module enables UPower and, by default, acpid, system76-scheduler and switcheroo-control. It also enables the System76 power daemon by default, but only when both power-profiles-daemon and TuneD are off.

Enabling COSMIC does not disable either of those conflicting power services. A machine that should use COSMIC's own power daemon must leave power-profiles-daemon and TuneD disabled.

## Clipboard history

COSMIC has none of its own. The module enables COSMIC's data-control protocols, which a clipboard manager needs and
upstream leaves off (`COSMIC_DATA_CONTROL_ENABLED=1`), runs `cliphist` for each graphical session, and installs the
command `clipboard-history`, which lists what was copied and puts the chosen entry back on the clipboard. Each person
binds it to a key themselves: **Settings → Keyboard → Keyboard shortcuts → Custom shortcuts**.

What was copied, passwords included, stays in the person's `~/.cache/cliphist` until `cliphist wipe`.

## State and restore

The module keeps no state of its own and has nothing module-specific to back up or restore. A person's desktop settings live in their home folder, which isn't backed up. Reinstalling a machine therefore restores the declared desktop configuration, but not personal settings; the person applies those again after signing in.

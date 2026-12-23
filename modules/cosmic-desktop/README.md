# COSMIC desktop

A machine imports either this module or `plasma-desktop`. Importing this module enables COSMIC and its greeter; there is no separate enable option.

## SSH passphrases

COSMIC has no graphical SSH passphrase prompt, so the module installs Zenity and points SSH's askpass helper at a small wrapper around its password dialog. The dialog accepts a pasted passphrase.

## Power and scheduling

COSMIC's NixOS module enables UPower and, by default, acpid, system76-scheduler and switcheroo-control. It also enables the System76 power daemon by default, but only when both power-profiles-daemon and TuneD are off.

Enabling COSMIC does not disable either of those conflicting power services. A machine that should use COSMIC's own power daemon must leave power-profiles-daemon and TuneD disabled.

## Clipboard managers

A clipboard manager needs COSMIC's data-control protocols, which upstream leaves disabled by default. They are enabled by setting `COSMIC_DATA_CONTROL_ENABLED=1` in the session environment.

This module does not set that variable, so importing it alone does not make a clipboard manager work.

## State and restore

The module keeps no state of its own and has nothing module-specific to back up or restore. A person's desktop settings live in their home folder, which isn't backed up. Reinstalling a machine therefore restores the declared desktop configuration, but not personal settings; the person applies those again after signing in.

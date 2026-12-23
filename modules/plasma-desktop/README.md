# Plasma desktop

A machine imports either this module or `cosmic-desktop`. Importing this module enables Plasma and SDDM; there is no separate enable option.

## Applications left out

Discover is left out because software comes from Nix, Elisa because mpv plays music, and Okular because PdfCraft handles PDFs. Everything else stays as Plasma ships it, including the screen reader and the help centre.

## State and restore

The module keeps no state of its own and has nothing module-specific to back up or restore. A person's desktop settings live in their home folder, which isn't backed up. Reinstalling a machine therefore restores the declared desktop configuration, but not personal settings; the person applies those again after signing in.

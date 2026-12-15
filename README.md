# GuruOS packages

## Install GuruOS on Arch Linux

Already running Arch? Add GuruOS next to your current desktop with one command
(as your normal user, not root):

```sh
curl -fsSL https://raw.githubusercontent.com/GuruArchitects/guruos-packages/main/install.sh | bash
```

It updates the system, trusts the GuruOS signing key (fingerprint
`856B 4584 7904 C270 8CD6  57EB 040D BD17 9C89 FBFF`, checked by the script),
installs GuruOS from this repository, and adds a **GURUOS** session to your
login screen. Your current desktop and your own Hyprland settings stay as they
are. It asks whether to install the local AI model (about 1 GB);
`--with-ai`, `--no-ai` and `--yes` answer for it. Afterwards: log out and pick
GURUOS. To remove it again: `guruos-setup --uninstall`.

To read the script first, or check its signature:

```sh
curl -fsSLO https://github.com/GuruArchitects/guruos-packages/releases/download/repo/install.sh
curl -fsSLO https://github.com/GuruArchitects/guruos-packages/releases/download/repo/install.sh.sig
curl -fsSLO https://github.com/GuruArchitects/guruos-packages/releases/download/repo/guruos.gpg
gpg --import guruos.gpg && gpg --verify install.sh.sig install.sh
bash install.sh --dry-run
```

## The repository

Signed pacman repository that GuruOS computers update from. The packages are
assets of the [`repo` release](../../releases/tag/repo).

GuruOS publishes here automatically, from its release workflow; do not edit
the release or these files by hand.

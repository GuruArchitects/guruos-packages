#!/usr/bin/env bash
# GuruOS setup for an existing Arch Linux system.
#
#   curl -fsSL https://raw.githubusercontent.com/GuruArchitects/guruos-packages/main/install.sh | bash
#
# Adds GuruOS next to what is already there: a "GURUOS" session to pick at the
# login screen, the GuruOS packages from the signed [guruos] repository, and
# (if wanted) the local AI model. It does not touch disks, the boot loader,
# the initramfs, other desktops or the user's own Hyprland configuration.
# Run it again to repair or update; `guruos-setup --uninstall` takes it away.
#
# Everything is inside functions and the last line calls main, so a download
# that stops half way runs nothing.

set -euo pipefail

REPO_URL="https://github.com/GuruArchitects/guruos-packages/releases/download/repo"
# The GuruOS package signing key. The key downloaded from the repository must
# have exactly this fingerprint, or setup stops.
KEY_FINGERPRINT="856B45847904C2708CD657EB040DBD179C89FBFF"

# GuruOS itself. guruos-keyring and guruos-update come first: they make pacman
# trust the key and add [guruos] to /etc/pacman.conf.
BOOTSTRAP_PACKAGES=(guruos-keyring guruos-update)
GURUOS_PACKAGES=(guruos-session guruos-desktop-shell guruos-ai)
AI_PACKAGES=(guruos-model)
# What a GuruOS install has beyond the packages' own dependencies: screen
# sharing and file dialogs, the battery indicator, volume control.
EXTRA_PACKAGES=(xdg-desktop-portal-hyprland xdg-desktop-portal-gtk upower pavucontrol)
# Sound through PipeWire, unless the system uses PulseAudio (they conflict).
AUDIO_PACKAGES=(pipewire pipewire-pulse wireplumber)

# Tests point this at a fake root; it is empty on a real system.
ROOT="${GURUOS_SETUP_TEST_ROOT:-}"
STATE_DIR="$ROOT/var/lib/guruos-setup"
STATE_FILE="$STATE_DIR/state"

DRY_RUN=0
ASSUME_YES=0
WITH_AI=""        # yes | no | "" (ask)
MODE=install
SUDO_KEEPALIVE=""
WORK_DIR=""

usage() {
    cat <<'EOF'
Usage: guruos-setup [options]

Set up GuruOS on this Arch Linux system, next to the desktop you already have.

  --with-ai     also install the local AI model for Ask GURUOS (about 1 GB)
  --no-ai       skip the AI model (Ask GURUOS still answers simple questions)
  --yes         do not ask; use the answers given as options
  --dry-run     print what would be done and change nothing
  --uninstall   remove GuruOS again
  -h, --help    show this help
EOF
}

die() { echo "ERROR: $*" >&2; exit 1; }
log() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }

# Run a command, or print it under --dry-run.
run() {
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "DRY-RUN: $*"
    else
        "$@"
    fi
}

# Write text to a root-owned file.
root_write() {
    local path="$1" text="$2"
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "DRY-RUN: write $path"
        return
    fi
    sudo install -d "$(dirname "$path")"
    printf '%s' "$text" | sudo tee "$path" >/dev/null
}

# Ask a yes/no question on the terminal (stdin is the script under curl | bash).
ask() {
    local question="$1" default="$2" answer
    if [[ $ASSUME_YES -eq 1 ]]; then
        [[ $default == y ]]
        return
    fi
    [[ -r /dev/tty ]] || die "no terminal to ask on; run again with --yes"
    local hint="[y/N]"
    [[ $default == y ]] && hint="[Y/n]"
    read -r -p "$question $hint " answer </dev/tty || answer=""
    answer="${answer:-$default}"
    [[ $answer =~ ^[Yy] ]]
}

# pacman with the user's terminal for its own questions, or --noconfirm
# when the user asked not to be asked.
pacman_do() {
    if [[ $ASSUME_YES -eq 1 ]]; then
        run sudo pacman --noconfirm "$@"
    elif [[ $DRY_RUN -eq 1 ]]; then
        run sudo pacman "$@"
    else
        sudo pacman "$@" </dev/tty
    fi
}

installed() { pacman -Q "$1" >/dev/null 2>&1; }

cleanup() {
    [[ -n $SUDO_KEEPALIVE ]] && kill "$SUDO_KEEPALIVE" 2>/dev/null || true
    [[ -n $WORK_DIR ]] && rm -rf "$WORK_DIR"
    return 0
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --with-ai) WITH_AI=yes ;;
            --no-ai) WITH_AI=no ;;
            --yes|-y) ASSUME_YES=1 ;;
            --dry-run) DRY_RUN=1 ;;
            --uninstall) MODE=uninstall ;;
            -h|--help) usage; exit 0 ;;
            *) usage >&2; die "unknown option: $1" ;;
        esac
        shift
    done
}

# ------------------------------------------------------------------ checks

preflight() {
    [[ $EUID -ne 0 ]] || die "run this as your normal user, not as root (it uses sudo when needed)"
    [[ -f "$ROOT/etc/arch-release" ]] && command -v pacman >/dev/null \
        || die "this is not Arch Linux; GuruOS setup needs an Arch system"
    [[ ! -d "$ROOT/run/archiso" ]] \
        || die "this is the Arch live USB; install Arch first, or install GuruOS from its own USB"
    [[ "$(uname -m)" == x86_64 ]] || die "GuruOS needs a 64-bit PC (x86_64)"
    [[ -d "$ROOT/run/systemd/system" ]] || die "systemd is not running"
    command -v sudo >/dev/null || die "sudo is not installed (pacman -S sudo, as root)"
    command -v curl >/dev/null || die "curl is not installed"
    curl -fsSI --max-time 20 "$REPO_URL/guruos.db" >/dev/null \
        || die "cannot reach the GuruOS repository ($REPO_URL); check the internet connection"
}

check_space() {
    local need_mb=1500
    if [[ $WITH_AI == yes ]]; then need_mb=3000; fi
    local avail_mb
    avail_mb=$(df --output=avail -BM "$ROOT/" | tail -1 | tr -dc '0-9')
    [[ ${avail_mb:-0} -ge $need_mb ]] \
        || die "not enough free space: ${avail_mb} MB free, about ${need_mb} MB needed"
}

# ------------------------------------------------------------------ steps

choose_ai() {
    [[ -n $WITH_AI ]] && return
    echo
    echo "Ask GURUOS can run a local AI model (about 1 GB download; it uses about"
    echo "1.3 GB of memory while answering). Without it, Ask GURUOS still answers"
    echo "simple questions, and you can add the model later with this command."
    if ask "Install the AI model?" y; then WITH_AI=yes; else WITH_AI=no; fi
}

show_plan() {
    log "GuruOS setup"
    note "Adds the signed GuruOS package repository and its key"
    note "Installs: ${GURUOS_PACKAGES[*]}$([[ $WITH_AI == yes ]] && echo " ${AI_PACKAGES[*]}")"
    note "Adds a GURUOS session to your login screen; your current desktop stays"
    if ! has_login_screen; then
        note "No login screen is set up, so it installs and enables SDDM"
    fi
    note "Updates the whole system first (pacman -Syu), as Arch requires"
    note "Does not touch disks, the boot loader or your own Hyprland settings"
    ask "Continue?" y || die "cancelled"
}

start_sudo() {
    [[ $DRY_RUN -eq 1 ]] && return
    sudo -v || die "sudo did not accept the password"
    # Downloads can outlast sudo's 5-minute memory of the password.
    ( while sudo -n true 2>/dev/null; do sleep 50; done ) &
    SUDO_KEEPALIVE=$!
}

record() {
    # One "key=value" per line; read back by --uninstall.
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "DRY-RUN: record $1 in $STATE_FILE"
        return
    fi
    sudo install -d "$STATE_DIR"
    grep -qxF "$1" "$STATE_FILE" 2>/dev/null || echo "$1" | sudo tee -a "$STATE_FILE" >/dev/null
}

upgrade_system() {
    log "Updating the system"
    pacman_do -Syu
}

trust_key() {
    log "Checking the GuruOS signing key"
    WORK_DIR=$(mktemp -d)
    local key="$WORK_DIR/guruos.gpg"
    curl -fsSL --max-time 60 -o "$key" "$REPO_URL/guruos.gpg" \
        || die "could not download the GuruOS key"
    local found
    found=$(gpg --show-keys --with-colons "$key" 2>/dev/null | awk -F: '/^fpr:/ { print $10; exit }')
    [[ $found == "$KEY_FINGERPRINT" ]] \
        || die "the downloaded key ($found) is not the GuruOS key ($KEY_FINGERPRINT); stopping"
    note "Key $KEY_FINGERPRINT"
    run sudo pacman-key --add "$key"
    run sudo pacman-key --lsign-key "$KEY_FINGERPRINT"
}

add_repository() {
    log "Adding the GuruOS repository"
    if grep -q '^\[guruos\]' "$ROOT/etc/pacman.conf" 2>/dev/null; then
        note "Already there"
        pacman_do -Sy --needed "${BOOTSTRAP_PACKAGES[@]}"
        return
    fi
    # A temporary pacman config with [guruos] added; guruos-update then adds
    # the section to /etc/pacman.conf for good.
    local conf="${WORK_DIR:-/tmp}/pacman.conf"
    if [[ $DRY_RUN -eq 1 ]]; then
        echo "DRY-RUN: write $conf: /etc/pacman.conf plus [guruos] (SigLevel = Required) Server = $REPO_URL"
    else
        { cat "$ROOT/etc/pacman.conf"
          printf '\n[guruos]\nSigLevel = Required\nServer = %s\n' "$REPO_URL"; } > "$conf"
    fi
    pacman_do --config "$conf" -Sy --needed "${BOOTSTRAP_PACKAGES[@]}"
}

install_guruos() {
    log "Installing GuruOS"
    if [[ $WITH_AI == yes ]] && ! pacman -Si "${AI_PACKAGES[@]}" >/dev/null 2>&1; then
        # Published separately (it is large); say so rather than fail.
        note "The AI model is not in the GuruOS repository yet; continuing without it."
        note "Ask GURUOS answers by rules until then; add it later with: sudo pacman -S guruos-model"
        WITH_AI=no
    fi
    # Only what setup added may be taken away by --uninstall; GuruOS that came
    # from its USB stays.
    if ! installed guruos-session; then record "added-by=guruos-setup"; fi
    local packages=("${GURUOS_PACKAGES[@]}")
    if [[ $WITH_AI == yes ]]; then packages+=("${AI_PACKAGES[@]}"); fi
    local extra
    for extra in "${EXTRA_PACKAGES[@]}"; do
        installed "$extra" || { packages+=("$extra"); record "added=$extra"; }
    done
    if installed pulseaudio; then
        note "Keeping PulseAudio for sound"
    else
        for extra in "${AUDIO_PACKAGES[@]}"; do
            installed "$extra" || { packages+=("$extra"); record "added=$extra"; }
        done
    fi
    pacman_do -Sy --needed "${packages[@]}"
    if [[ $WITH_AI == yes ]]; then
        # The AI service asks Ollama for the model.
        if ! systemctl is-enabled --quiet ollama.service 2>/dev/null; then
            run sudo systemctl enable --now ollama.service
            record "enabled=ollama.service"
        fi
    fi
}

# A login manager is enabled (GDM, SDDM, LightDM...). A link to a removed
# one counts too: enabling SDDM over it would fail, and it is the user's.
has_login_screen() {
    local link="$ROOT/etc/systemd/system/display-manager.service"
    [[ -e $link || -L $link ]]
}

setup_login_screen() {
    log "Login screen"
    if has_login_screen; then
        note "Keeping your login screen; pick GURUOS there"
        return
    fi
    if ! installed sddm; then
        pacman_do -S --needed sddm
        record "added=sddm"
    fi
    root_write "$ROOT/etc/sddm.conf.d/10-guruos.conf" $'[General]\nDisplayServer=wayland\n'
    run sudo systemctl enable sddm.service
    record "enabled=sddm.service"
    note "SDDM is enabled and starts at the next boot"
}

# The GuruOS session reads ~/.config/guruos/hyprland.lua (guruos-session-start),
# so a user's own ~/.config/hypr stays exactly as it is.
setup_user() {
    log "Setting up GuruOS for $USER"
    local config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
    local skel="$ROOT/etc/skel"
    local target="$config_home/guruos/hyprland.lua"
    local source="$skel/.config/hypr/hyprland.lua"
    local own="$config_home/hypr/hyprland.lua"
    if [[ ! -f $target ]] && grep -qs 'guruos/hyprland/guruos.lua' "$own"; then
        # Installed from the GuruOS USB: ~/.config/hypr already is the GuruOS
        # configuration, maybe with the user's changes. The session keeps it.
        note "Keeping your GuruOS settings in $own"
    elif [[ $DRY_RUN -eq 1 ]]; then
        if [[ -f $target ]]; then
            echo "DRY-RUN: back up $config_home/guruos to $config_home/guruos.backup-<date>"
        fi
        echo "DRY-RUN: copy $source to $target"
    else
        [[ -f $source ]] || die "$source is missing; is guruos-session installed?"
        if [[ -f $target ]]; then
            local backup
            backup="$config_home/guruos.backup-$(date +%Y%m%d-%H%M%S)"
            cp -a "$config_home/guruos" "$backup"
            note "Your previous GuruOS settings are in $backup"
        fi
        install -Dm644 "$source" "$target"
    fi
    # The rest of /etc/skel (terminal, lock screen, file lists) only where
    # the user has nothing of their own.
    local file rel
    while IFS= read -r -d '' file; do
        rel="${file#"$skel"/}"
        [[ $rel == .config/hypr/hyprland.lua ]] && continue
        [[ -e "$HOME/$rel" ]] && continue
        if [[ $DRY_RUN -eq 1 ]]; then
            echo "DRY-RUN: copy $file to $HOME/$rel"
        else
            install -Dm644 "$file" "$HOME/$rel"
        fi
    done < <(find "$skel" -type f -print0 2>/dev/null)
    if command -v xdg-user-dirs-update >/dev/null; then
        run xdg-user-dirs-update
    fi
}

finish() {
    log "GuruOS is set up"
    note "Log out, then pick GURUOS at the login screen."
    if [[ $WITH_AI == yes ]]; then
        note "The first start copies the AI model into place; give it a minute."
    fi
    note "Updates: guruos-update, or Settings -> Updates."
    note "To remove GuruOS again: guruos-setup --uninstall"
    note "Log: $LOG_FILE"
}

# ------------------------------------------------------------------ uninstall

state_has() { grep -qxF "$1" "$STATE_FILE" 2>/dev/null; }

uninstall() {
    log "Removing GuruOS"
    state_has "added-by=guruos-setup" \
        || die "GuruOS was not added to this system by guruos-setup (it was installed from the GuruOS USB, or set up by hand), so there is nothing for --uninstall to undo"
    local packages=() package
    for package in "${GURUOS_PACKAGES[@]}" "${AI_PACKAGES[@]}" "${BOOTSTRAP_PACKAGES[@]}"; do
        installed "$package" && packages+=("$package")
    done
    while IFS= read -r package; do
        installed "$package" && packages+=("$package")
    done < <(sed -n 's/^added=//p' "$STATE_FILE" 2>/dev/null)
    note "Removes: ${packages[*]:-nothing installed}"
    if state_has "enabled=sddm.service"; then note "Turns off SDDM, which setup turned on"; fi
    ask "Remove GuruOS?" y || die "cancelled"
    start_sudo
    local unit
    for unit in sddm.service ollama.service; do
        if state_has "enabled=$unit"; then run sudo systemctl disable "$unit"; fi
    done
    # guruos-update removes [guruos] from /etc/pacman.conf as it goes.
    if [[ ${#packages[@]} -gt 0 ]]; then pacman_do -Rns "${packages[@]}"; fi
    if state_has "enabled=sddm.service"; then run sudo rm -f "$ROOT/etc/sddm.conf.d/10-guruos.conf"; fi
    # Gone already if it was never added; that is fine.
    run sudo pacman-key --delete "$KEY_FINGERPRINT" 2>/dev/null || true
    run sudo rm -rf "$STATE_DIR"
    log "GuruOS is removed"
    note "Your GuruOS settings stay in ${XDG_CONFIG_HOME:-$HOME/.config}/guruos; delete them if you like."
}

# ------------------------------------------------------------------ main

main() {
    parse_args "$@"
    trap cleanup EXIT
    LOG_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/guruos-setup.log"
    if [[ $DRY_RUN -eq 0 ]]; then
        mkdir -p "$(dirname "$LOG_FILE")"
        exec > >(tee -a "$LOG_FILE") 2>&1
    fi
    if [[ $DRY_RUN -eq 1 ]]; then echo "Dry run: nothing will be changed."; fi
    preflight
    if [[ $MODE == uninstall ]]; then
        uninstall
        return
    fi
    choose_ai
    check_space
    show_plan
    start_sudo
    upgrade_system
    trust_key
    add_repository
    install_guruos
    setup_login_screen
    setup_user
    finish
}

main "$@"

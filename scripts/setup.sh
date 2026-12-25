#!/bin/sh
# Install the pkgforge-dev distrobox AppImage (with bundled Podman) for GitHub Actions.
#
# POSIX sh implementation (works with dash). External tools used: curl, jq,
# sha256sum, realpath, install, od, sed, awk, tr, cut, uname, mktemp.
#
# Layout of the install directory:
#   <install-dir>/distrobox          real AppImage (this is the name uruntime keys on)
#   <install-dir>/podman -> distrobox
#   <install-dir>/distrobox-* -> distrobox
#   <install-dir>/distrobox.home     portable HOME
#   <install-dir>/distrobox.share    portable XDG_DATA_HOME
#   <install-dir>/distrobox.config   portable XDG_CONFIG_HOME
#   <install-dir>/distrobox.cache    portable XDG_CACHE_HOME
#
# The real AppImage must be named "distrobox": uruntime resolves the real file and
# uses its name for the portable directories. Invoking the "podman" symlink still
# reaches the bundled podman binary through ARGV0 and gets the same portable dirs.

set -eu

log() { printf '==> %s\n' "$*"; }
die() { printf '::error::%s\n' "$*" >&2; exit 1; }

write_output() {
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        printf '%s=%s\n' "$1" "${2:-}" >> "$GITHUB_OUTPUT"
    fi
}

is_true() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
        1|true|yes|on) return 0 ;;
        0|false|no|off) return 1 ;;
        *) die "Invalid boolean value: '${1:-}' (expected true or false)" ;;
    esac
}

run_as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        sudo -n "$@"
    else
        return 1
    fi
}

INPUT_VERSION="${INPUT_VERSION:-latest}"
INPUT_INSTALL_DIR="${INPUT_INSTALL_DIR:-/opt/podman-distrobox}"
INPUT_APPARMOR_PROFILE="${INPUT_APPARMOR_PROFILE:-true}"
INPUT_SUDO_SYMLINK="${INPUT_SUDO_SYMLINK:-false}"
INPUT_APPIMAGE_URL="${INPUT_APPIMAGE_URL:-}"
INPUT_SHA256="${INPUT_SHA256:-}"
INPUT_GITHUB_TOKEN="${INPUT_GITHUB_TOKEN:-}"

if is_true "$INPUT_APPARMOR_PROFILE"; then
    APPARMOR_ENABLED=1
else
    APPARMOR_ENABLED=0
fi

if is_true "$INPUT_SUDO_SYMLINK"; then
    SUDO_SYMLINK_ENABLED=1
else
    SUDO_SYMLINK_ENABLED=0
fi

# --- Validate the install directory -------------------------------------------------
case "$INPUT_INSTALL_DIR" in
    /*) ;;
    *) die "install-dir must be an absolute path: '$INPUT_INSTALL_DIR'" ;;
esac
case "$INPUT_INSTALL_DIR" in
    *[!A-Za-z0-9._/-]*) die "install-dir may only contain letters, digits, '.', '_', '-' and '/'" ;;
esac
INSTALL_DIR="$(realpath -m -- "$INPUT_INSTALL_DIR")"
if [ "$INSTALL_DIR" = "/" ]; then
    die "install-dir must not be '/'"
fi
if [ -n "${HOME:-}" ]; then
    HOME_REAL="$(realpath -m -- "$HOME")"
    if [ "$HOME_REAL" != "/" ]; then
        case "$INSTALL_DIR/" in
            "$HOME_REAL"/*)
                die "install-dir must be outside \$HOME ($HOME_REAL): '$INSTALL_DIR'"
                ;;
        esac
    fi
fi

case "$(uname -m)" in
    x86_64|amd64) ARCH="x86_64" ;;
    aarch64|arm64) ARCH="aarch64" ;;
    *) die "Unsupported architecture '$(uname -m)'. pkgforge-dev/distrobox-AppImage publishes x86_64 and aarch64 assets." ;;
esac

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/podman-distrobox.XXXXXX")"
cleanup() { rm -rf -- "$TMP_DIR"; }
trap cleanup 0

api_get() {
    if [ -n "$INPUT_GITHUB_TOKEN" ]; then
        curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 \
            -H "Accept: application/vnd.github+json" \
            -H "Authorization: Bearer $INPUT_GITHUB_TOKEN" \
            -H "X-GitHub-Api-Version: 2022-11-28" \
            "$1"
    else
        curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 \
            -H "Accept: application/vnd.github+json" \
            -H "X-GitHub-Api-Version: 2022-11-28" \
            "$1"
    fi
}

# --- Resolve the download URL --------------------------------------------------------
if [ -n "$INPUT_APPIMAGE_URL" ]; then
    DOWNLOAD_URL="$INPUT_APPIMAGE_URL"
    RELEASE_TAG="direct-url"
    ASSET_NAME="$(printf '%s' "$DOWNLOAD_URL" | sed 's/[?#].*$//')"
    ASSET_NAME="${ASSET_NAME##*/}"
    [ -n "$ASSET_NAME" ] || ASSET_NAME="distrobox-anylinux-${ARCH}.AppImage"
    log "Using direct AppImage URL: $DOWNLOAD_URL"
else
    API_BASE="${GITHUB_API_URL:-https://api.github.com}/repos/pkgforge-dev/distrobox-AppImage"
    if [ "$INPUT_VERSION" = "latest" ]; then
        if ! RELEASE_JSON="$(api_get "$API_BASE/releases/latest")"; then
            die "Failed to query the latest pkgforge-dev/distrobox-AppImage release"
        fi
    else
        if ! RELEASES_JSON="$(api_get "$API_BASE/releases?per_page=100")"; then
            die "Failed to query pkgforge-dev/distrobox-AppImage releases"
        fi
        RELEASE_JSON="$(printf '%s' "$RELEASES_JSON" | jq -c --arg v "$INPUT_VERSION" '
            ([ .[] | select(.tag_name == $v or (.tag_name | startswith($v + "@"))) ][0])
            // ([ .[] | select(.name == $v or .name == ("distrobox: " + $v)) ][0])
            // empty
        ')"
        if [ -z "$RELEASE_JSON" ]; then
            die "Release '$INPUT_VERSION' was not found in pkgforge-dev/distrobox-AppImage"
        fi
    fi

    RELEASE_TAG="$(printf '%s' "$RELEASE_JSON" | jq -r '.tag_name')"
    DOWNLOAD_URL="$(printf '%s' "$RELEASE_JSON" | jq -r --arg arch "$ARCH" '
        [ .assets[]? | select(.name | test("^distrobox-.*-anylinux-" + $arch + "\\.AppImage$")) | .browser_download_url ][0] // empty
    ')"
    if [ -z "$DOWNLOAD_URL" ]; then
        die "Release '$RELEASE_TAG' does not contain an anylinux-$ARCH AppImage asset"
    fi
    ASSET_NAME="$(printf '%s' "$DOWNLOAD_URL" | sed 's/[?#].*$//' | awk -F/ '{print $NF}')"
    log "Resolved release '$RELEASE_TAG' asset '$ASSET_NAME'"
fi

# --- Download and verify -------------------------------------------------------------
DOWNLOADED="$TMP_DIR/distrobox.AppImage"
log "Downloading $DOWNLOAD_URL"
if ! curl -fL --retry 5 --retry-delay 3 --connect-timeout 20 --retry-all-errors \
    -o "$DOWNLOADED" "$DOWNLOAD_URL"; then
    die "Failed to download $DOWNLOAD_URL"
fi
[ -s "$DOWNLOADED" ] || die "Downloaded AppImage is empty"
ELF_MAGIC="$(head -c 4 "$DOWNLOADED" | od -An -tx1 | tr -d ' \n')"
if [ "$ELF_MAGIC" != "7f454c46" ]; then
    die "Downloaded file is not an ELF executable (not an AppImage?)"
fi

ACTUAL_SHA256="$(sha256sum "$DOWNLOADED" | awk '{print $1}')"
if [ -n "$INPUT_SHA256" ]; then
    EXPECTED_SHA256="$(printf '%s' "$INPUT_SHA256" | tr '[:upper:]' '[:lower:]')"
    if [ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]; then
        die "SHA-256 mismatch: expected $EXPECTED_SHA256, got $ACTUAL_SHA256"
    fi
    log "SHA-256 checksum verified"
fi

# --- Create the writable install directory ------------------------------------------
if [ ! -d "$INSTALL_DIR" ]; then
    if ! mkdir -p -- "$INSTALL_DIR" 2>/dev/null; then
        run_as_root mkdir -p -- "$INSTALL_DIR" || die "Cannot create install-dir '$INSTALL_DIR' (need a writable parent or passwordless sudo)"
    fi
fi
[ -d "$INSTALL_DIR" ] || die "install-dir '$INSTALL_DIR' is not a directory"
if [ ! -w "$INSTALL_DIR" ] || [ ! -x "$INSTALL_DIR" ]; then
    run_as_root chown -- "$(id -u):$(id -g)" "$INSTALL_DIR" || die "install-dir '$INSTALL_DIR' is not writable by $(id -un) and cannot be chowned"
fi
if [ ! -w "$INSTALL_DIR" ] || [ ! -x "$INSTALL_DIR" ]; then
    die "install-dir '$INSTALL_DIR' is not writable"
fi

# --- Install AppImage + symlinks -----------------------------------------------------
install -m 0755 "$DOWNLOADED" "$INSTALL_DIR/.distrobox.new"
mv -f -- "$INSTALL_DIR/.distrobox.new" "$INSTALL_DIR/distrobox"
APPIMAGE="$INSTALL_DIR/distrobox"

# podman is a relative symlink to the real distrobox AppImage. uruntime keeps the real
# name for portable dirs and uses ARGV0 to launch the bundled podman binary.
ln -sfn distrobox "$INSTALL_DIR/podman"

# Keep the distrobox helper commands on the same AppImage instead of falling through to
# an older system distrobox-* installation later in PATH.
for helper in assemble create enter ephemeral generate-entry host-exec list ls rm stop upgrade; do
    ln -sfn distrobox "$INSTALL_DIR/distrobox-$helper"
done

# --- Portable directories beside the real AppImage -----------------------------------
# Both "distrobox" and the "podman" symlink resolve to the real file, so uruntime sets:
#   HOME            -> distrobox.home
#   XDG_DATA_HOME   -> distrobox.share
#   XDG_CONFIG_HOME -> distrobox.config
#   XDG_CACHE_HOME  -> distrobox.cache
# This keeps Podman's database and config away from an older runner Podman's database.
# uruntime enables portable mode purely by the existence of these directories; no
# marker files or initialization are needed.
for kind in home share config cache; do
    if ! mkdir -p -- "$INSTALL_DIR/distrobox.$kind"; then
        die "Failed to create portable directory '$INSTALL_DIR/distrobox.$kind'"
    fi
    [ -d "$INSTALL_DIR/distrobox.$kind" ] || die "Failed to create portable directory '$INSTALL_DIR/distrobox.$kind'"
done

# --- Optional /usr/local/bin symlink for sudo secure_path -----------------------------
# sudo resets PATH to secure_path, which usually includes /usr/local/bin before the
# runner PATH entries. Opt in when tools invoke `sudo podman` and expect the AppImage.
SUDO_SYMLINK_PATH=""
if [ "$SUDO_SYMLINK_ENABLED" = "1" ]; then
    SUDO_SYMLINK_DEST="/usr/local/bin/podman"
    if [ -e "$SUDO_SYMLINK_DEST" ] && [ ! -L "$SUDO_SYMLINK_DEST" ]; then
        die "Refusing to replace existing non-symlink '$SUDO_SYMLINK_DEST'"
    fi
    if [ ! -d /usr/local/bin ]; then
        run_as_root mkdir -p /usr/local/bin || die "Cannot create /usr/local/bin (need root or passwordless sudo)"
    fi
    if ! ln -sfn "$INSTALL_DIR/podman" "$SUDO_SYMLINK_DEST" 2>/dev/null; then
        run_as_root ln -sfn "$INSTALL_DIR/podman" "$SUDO_SYMLINK_DEST" || die "Failed to create sudo symlink '$SUDO_SYMLINK_DEST' -> '$INSTALL_DIR/podman'"
    fi
    [ -L "$SUDO_SYMLINK_DEST" ] || die "'$SUDO_SYMLINK_DEST' is not a symlink after linking"
    if [ "$(realpath -- "$SUDO_SYMLINK_DEST")" != "$APPIMAGE" ]; then
        die "'$SUDO_SYMLINK_DEST' does not resolve to '$APPIMAGE'"
    fi
    SUDO_SYMLINK_PATH="$SUDO_SYMLINK_DEST"
    log "Linked $SUDO_SYMLINK_DEST -> $INSTALL_DIR/podman for sudo"
fi

# --- AppArmor userns profile (Ubuntu 24.04+ restriction) -----------------------------
APPARMOR_PROFILE_PATH=""
APPARMOR_PROFILE_NAME=""

setup_apparmor() {
    APPARMOR_RESTRICT_FILE="/proc/sys/kernel/apparmor_restrict_unprivileged_userns"
    APPARMOR_RESTRICT_VALUE="0"

    if [ -r "$APPARMOR_RESTRICT_FILE" ]; then
        APPARMOR_RESTRICT_VALUE="$(cat "$APPARMOR_RESTRICT_FILE")"
    fi
    if [ "$APPARMOR_RESTRICT_VALUE" != "1" ]; then
        log "AppArmor unprivileged-userns restriction is not active; no profile needed"
        return 0
    fi
    if [ "$APPARMOR_ENABLED" != "1" ]; then
        log "WARNING: AppArmor restricts unprivileged user namespaces and apparmor-profile=false; rootless Podman may fail"
        return 0
    fi

    if ! command -v apparmor_parser >/dev/null 2>&1; then
        die "AppArmor restricts unprivileged user namespaces, but apparmor_parser is missing; install apparmor or set apparmor-profile: false"
    fi
    if ! run_as_root true; then
        die "Loading the AppArmor profile needs root (passwordless sudo is not available); set apparmor-profile: false to skip it"
    fi

    APPARMOR_DIR_HASH="$(printf '%s' "$INSTALL_DIR" | sha256sum | cut -c1-10)"
    APPARMOR_NAME="universal-podman-distrobox-${APPARMOR_DIR_HASH}"
    APPARMOR_PROFILE_FILE="/etc/apparmor.d/${APPARMOR_NAME}"
    APPARMOR_STAGING="$TMP_DIR/${APPARMOR_NAME}.apparmor"

    cat > "$APPARMOR_STAGING" <<EOF
abi <abi/4.0>,
include <tunables/global>

profile ${APPARMOR_NAME} "${APPIMAGE}" flags=(unconfined) {
  userns,
}
EOF

    run_as_root install -m 0644 -o root -g root "$APPARMOR_STAGING" "$APPARMOR_PROFILE_FILE" || die "Failed to install AppArmor profile '$APPARMOR_PROFILE_FILE'"
    log "Loading AppArmor profile '$APPARMOR_NAME' for $APPIMAGE"
    if ! run_as_root apparmor_parser -r -W "$APPARMOR_PROFILE_FILE"; then
        die "Failed to load AppArmor profile '$APPARMOR_PROFILE_FILE'"
    fi
    APPARMOR_PROFILE_PATH="$APPARMOR_PROFILE_FILE"
    APPARMOR_PROFILE_NAME="$APPARMOR_NAME"
}

setup_apparmor

# --- Validate and expose results ------------------------------------------------------
export PATH="$INSTALL_DIR:$PATH"

PODMAN_VERSION_RAW="$("$INSTALL_DIR/podman" --version 2>/dev/null | tail -n 1)"
DISTROBOX_VERSION_RAW="$("$INSTALL_DIR/distrobox" --version 2>/dev/null | tail -n 1)"
PODMAN_VERSION="${PODMAN_VERSION_RAW##* }"
DISTROBOX_VERSION="${DISTROBOX_VERSION_RAW##* }"
if ! printf '%s\n' "$PODMAN_VERSION" | grep -Eq '^[0-9]+\.[0-9]+'; then
    die "Could not determine bundled Podman version from '$PODMAN_VERSION_RAW'"
fi
if ! printf '%s\n' "$DISTROBOX_VERSION" | grep -Eq '^[0-9]+\.[0-9]+'; then
    die "Could not determine bundled Distrobox version from '$DISTROBOX_VERSION_RAW'"
fi

if [ -n "${GITHUB_PATH:-}" ]; then
    printf '%s\n' "$INSTALL_DIR" >> "$GITHUB_PATH"
fi

write_output "install-dir" "$INSTALL_DIR"
write_output "appimage" "$APPIMAGE"
write_output "path" "$INSTALL_DIR"
write_output "release-tag" "$RELEASE_TAG"
write_output "asset" "$ASSET_NAME"
write_output "sha256" "$ACTUAL_SHA256"
write_output "podman-version" "$PODMAN_VERSION"
write_output "distrobox-version" "$DISTROBOX_VERSION"
write_output "home" "$INSTALL_DIR/distrobox.home"
write_output "share" "$INSTALL_DIR/distrobox.share"
write_output "config" "$INSTALL_DIR/distrobox.config"
write_output "cache" "$INSTALL_DIR/distrobox.cache"
write_output "apparmor-profile" "$APPARMOR_PROFILE_PATH"
write_output "apparmor-profile-name" "$APPARMOR_PROFILE_NAME"
write_output "sudo-symlink" "$SUDO_SYMLINK_PATH"

log "Installed distrobox $DISTROBOX_VERSION with bundled Podman $PODMAN_VERSION ($RELEASE_TAG)"
log "AppImage: $APPIMAGE (sha256 $ACTUAL_SHA256)"
log "Portable dirs: $INSTALL_DIR/distrobox.{home,share,config,cache}"
if [ -n "$APPARMOR_PROFILE_PATH" ]; then
    log "AppArmor profile: $APPARMOR_PROFILE_PATH"
fi
if [ -n "$SUDO_SYMLINK_PATH" ]; then
    log "sudo symlink: $SUDO_SYMLINK_PATH -> $INSTALL_DIR/podman"
fi
log "Added $INSTALL_DIR to PATH for subsequent steps"

#!/bin/sh

# Quit if not running as root
if [ "$(id -u)" -ne 0 ]; then
    echo "This script must be run as root. Refer to https://www.webosbrew.org/guides/rooting/ for more information."
    exit 1
fi

# Quit if not running on webOS
if [ ! -f /etc/starfish-release ]; then
    echo "This script is intended for webOS devices only."
    exit 1
fi

INSTALL_BINDIR=/media/developer/bin/
PKGS_URL="https://pkgs.tailscale.com/stable"

# Map uname -m output to Tailscale's arch naming
detect_arch() {
    case "$(uname -m)" in
        aarch64|arm64)        echo "arm64" ;;
        armv7l|armv6l|arm)    echo "arm" ;;
        x86_64|amd64)         echo "amd64" ;;
        i386|i686)            echo "386" ;;
        *)                     echo "" ;;
    esac
}

# Get currently installed version, if any
get_installed_version() {
    if [ -x "${INSTALL_BINDIR}tailscale" ]; then
        "${INSTALL_BINDIR}tailscale" version 2>/dev/null | head -n1 | awk '{print $1}'
    else
        echo ""
    fi
}

# Start tailscaled detached from this shell's session: a plain "&" leaves it
# in the SSH session, and it gets killed (SIGHUP) as soon as you log out.
start_tailscaled() {
    if command -v setsid > /dev/null 2>&1; then
        setsid /media/developer/bin/tailscaled > /tmp/tailscaled.log 2>&1 < /dev/null &
    else
        nohup /media/developer/bin/tailscaled > /tmp/tailscaled.log 2>&1 < /dev/null &
    fi
}

# Read the latest tarball name for an arch from the JSON index
# (e.g. "tailscale_1.106.6_arm64.tgz"). No jq on webOS: grep/sed only.
get_latest_tarball() {
    curl -fsSL "${PKGS_URL}/?mode=json" \
        | grep -oE "\"$1\"[[:space:]]*:[[:space:]]*\"tailscale_[0-9]+\.[0-9]+\.[0-9]+_$1\.tgz\"" \
        | head -n1 \
        | sed -E 's/.*"(tailscale_[^"]+\.tgz)"$/\1/'
}

if [ -n "$2" ]; then
    TAILSCALE_ARCH="$2"
    echo "Using architecture from argument: ${TAILSCALE_ARCH}"
else
    TAILSCALE_ARCH=$(detect_arch)
    if [ -z "$TAILSCALE_ARCH" ]; then
        echo "Error: could not map 'uname -m' output ($(uname -m)) to a known Tailscale architecture."
        echo "Specify it manually: $0 [version] <arch>"
        echo "(known values: arm, arm64, amd64, 386)"
        exit 1
    fi
    echo "Detected architecture: ${TAILSCALE_ARCH} (uname -m: $(uname -m))"
fi

case "$TAILSCALE_ARCH" in
    *[!a-z0-9]*)
        echo "Error: invalid architecture '${TAILSCALE_ARCH}'."
        exit 1
        ;;
esac

if [ -z "$1" ]; then
    echo "No version specified, checking latest available for ${TAILSCALE_ARCH}..."
    LATEST_TARBALL=$(get_latest_tarball "$TAILSCALE_ARCH")
    TAILSCALE_VERSION=$(echo "$LATEST_TARBALL" | sed -E "s/^tailscale_([0-9.]+)_.*/\1/")

    if [ -z "$LATEST_TARBALL" ] || [ -z "$TAILSCALE_VERSION" ]; then
        echo "Error: could not detect the latest version automatically for arch '${TAILSCALE_ARCH}'."
        echo "Specify one manually: $0 <version> [arch]"
        exit 1
    fi

    INSTALLED_VERSION=$(get_installed_version)
    if [ -n "$INSTALLED_VERSION" ] && [ "$INSTALLED_VERSION" = "$TAILSCALE_VERSION" ]; then
        echo "Already up to date: installed version is ${INSTALLED_VERSION}."
        printf "Reinstall anyway? [y/N] "
        read -r ANSWER < /dev/tty
        case "$ANSWER" in
            y|Y|yes|Yes) ;;
            *) echo "Nothing to do."; exit 0 ;;
        esac
    else
        if [ -n "$INSTALLED_VERSION" ]; then
            echo "Installed version: ${INSTALLED_VERSION} -> Latest version: ${TAILSCALE_VERSION}"
        else
            echo "Latest version found: ${TAILSCALE_VERSION} (${TAILSCALE_ARCH})"
        fi
        printf "Proceed? [y/N] "
        read -r ANSWER < /dev/tty
        case "$ANSWER" in
            y|Y|yes|Yes) ;;
            *) echo "Aborted."; exit 0 ;;
        esac
    fi
else
    TAILSCALE_VERSION="$1"
fi

case "$TAILSCALE_VERSION" in
    ""|*[!0-9.]*)
        echo "Error: invalid version '${TAILSCALE_VERSION}' (expected e.g. 1.106.6)."
        exit 1
        ;;
esac

TAILSCALE_DIST="tailscale_${TAILSCALE_VERSION}_${TAILSCALE_ARCH}"
TAILSCALE_TARBALL="${PKGS_URL}/${TAILSCALE_DIST}.tgz"

# Temporary files: the tarball goes to /tmp, the extracted binaries to a
# staging dir next to the install dir (same filesystem, so the final swap
# is a plain rename). Both are removed on exit, whatever happens.
TMP_DIR=$(mktemp -d /tmp/tailscale-install.XXXXXX) || {
    echo "Error: could not create a temporary directory in /tmp."
    exit 1
}
STAGING_DIR="${INSTALL_BINDIR}.tailscale-staging.$$"
cleanup() {
    rm -rf "$TMP_DIR" "$STAGING_DIR"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

TARBALL_FILE="${TMP_DIR}/${TAILSCALE_DIST}.tgz"

echo "Downloading Tailscale ${TAILSCALE_VERSION} (${TAILSCALE_ARCH})..."
if ! curl -fsSL -o "$TARBALL_FILE" "$TAILSCALE_TARBALL"; then
    echo "Error: could not download ${TAILSCALE_DIST}.tgz from ${PKGS_URL}/"
    echo "Check the version/arch and try again."
    exit 1
fi

echo "Verifying SHA-256 checksum..."
EXPECTED_SHA=$(curl -fsSL "${TAILSCALE_TARBALL}.sha256" | awk '{print $1; exit}' | tr 'A-F' 'a-f')
case "$EXPECTED_SHA" in
    ""|*[!0-9a-f]*)
        echo "Error: could not fetch a valid checksum from ${TAILSCALE_TARBALL}.sha256"
        exit 1
        ;;
esac
if [ "${#EXPECTED_SHA}" -ne 64 ]; then
    echo "Error: could not fetch a valid checksum from ${TAILSCALE_TARBALL}.sha256"
    exit 1
fi
ACTUAL_SHA=$(sha256sum "$TARBALL_FILE" | awk '{print $1}')
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
    echo "Error: checksum mismatch for ${TAILSCALE_DIST}.tgz"
    echo "  expected: ${EXPECTED_SHA}"
    echo "  got:      ${ACTUAL_SHA}"
    echo "Nothing was changed."
    exit 1
fi
echo "Checksum OK."

mkdir -p "$INSTALL_BINDIR" "$STAGING_DIR" || {
    echo "Error: could not create ${STAGING_DIR}."
    exit 1
}

echo "Extracting..."
if ! tar -xzf "$TARBALL_FILE" -C "$STAGING_DIR" "$TAILSCALE_DIST/tailscaled" "$TAILSCALE_DIST/tailscale" --strip-components=1 \
    || [ ! -f "${STAGING_DIR}/tailscale" ] || [ ! -f "${STAGING_DIR}/tailscaled" ]; then
    echo "Error: could not extract tailscale/tailscaled from the tarball. Nothing was changed."
    exit 1
fi
chmod 755 "${STAGING_DIR}/tailscale" "${STAGING_DIR}/tailscaled"
rm -f "$TARBALL_FILE"

echo "Testing the new binaries..."
NEW_VERSION=$("${STAGING_DIR}/tailscale" version 2>/dev/null | head -n1 | awk '{print $1}')
if [ -z "$NEW_VERSION" ]; then
    echo "Error: the downloaded 'tailscale' binary does not run on this device (wrong architecture?)."
    echo "Nothing was changed."
    exit 1
fi
if [ "$NEW_VERSION" != "$TAILSCALE_VERSION" ]; then
    echo "Warning: the new binary reports version ${NEW_VERSION}, expected ${TAILSCALE_VERSION}."
fi
echo "New binary runs: ${NEW_VERSION}"

if pgrep tailscaled > /dev/null 2>&1; then
    echo "Stopping running tailscaled..."
    killall tailscaled
    sleep 1
fi

echo "Installing binaries into ${INSTALL_BINDIR}..."
if ! mv -f "${STAGING_DIR}/tailscaled" "${INSTALL_BINDIR}tailscaled" \
    || ! mv -f "${STAGING_DIR}/tailscale" "${INSTALL_BINDIR}tailscale"; then
    echo "Error: could not move the new binaries into ${INSTALL_BINDIR}."
    if [ -x "${INSTALL_BINDIR}tailscaled" ]; then
        echo "Restarting the tailscaled currently in ${INSTALL_BINDIR}..."
        start_tailscaled
    fi
    exit 1
fi

# Tailscale Manager (the app) keeps a symlink here to its own boot script:
# writing through it would change the app's file, so leave it alone.
if [ -L /var/lib/webosbrew/init.d/tailscaled ]; then
echo "init.d/tailscaled is managed by the Tailscale Manager app, leaving it as it is."
else
echo "Adding tailscaled to init.d..."

cat <<EOF > /var/lib/webosbrew/init.d/tailscaled
#!/bin/sh
export PATH=/media/developer/bin:/usr/sbin:/usr/bin:/sbin:/bin
cp /etc/resolv.conf /tmp/resolv.conf
mount -o bind /tmp/resolv.conf /etc/resolv.conf
/media/developer/bin/tailscaled &> /tmp/tailscaled.log &
EOF
chmod +x /var/lib/webosbrew/init.d/tailscaled
fi

echo "Setting up PATH..."
if ! grep -q "$INSTALL_BINDIR" /home/root/.profile 2>/dev/null; then
    echo "export PATH=\$PATH:$INSTALL_BINDIR" >> /home/root/.profile
fi

echo "Restarting tailscaled..."
start_tailscaled

echo "Done! Run 'tailscale status' to verify, or 'tailscale up' if re-authentication is needed."

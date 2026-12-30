#!/bin/sh
#
# Installs or updates Tailscale on a rooted LG webOS TV.
# Usage: install-tailscale.sh [version] [arch]
#        install-tailscale.sh uninstall
#
# Written for the old busybox tools of webOS 3/4 too: POSIX sh only, no jq,
# no "sed -E", no "tar --strip-components", no "timeout".
#
# Everything is in functions, and main is called on the last line: with
# "curl | sh", a download cut half way then runs nothing at all.

BIN_DIR=/media/developer/bin
INIT_DIR=/var/lib/webosbrew/init.d
INIT_SCRIPT="${INIT_DIR}/tailscaled"
APP_DIR=/media/developer/apps/usr/palm/services/com.github.garmirfandel.tailscale.service
BOOT_OFF_FLAG=/var/lib/tailscale-manager/boot-disabled
DAEMON_LOG=/tmp/tailscaled.log
FAILED_LOG=/tmp/tailscaled-failed.log
SOCKET=/var/run/tailscale/tailscaled.sock
STATE_DIR=/var/lib/tailscale
PROFILE=/home/root/.profile
LOCK_DIR=/tmp/tailscale-install.lock
PKGS_URL="https://pkgs.tailscale.com/stable"

# Free space needed, in KB (the tarball is ~32 MB, the binaries ~72 MB)
TARBALL_KB=61440
BINARIES_KB=102400
# How long tailscaled may take to answer: old TVs are slow
START_TIMEOUT=60

WORK_DIR=""
LOCKED=""

die() {
    echo "Error: $1" >&2
    shift
    for LINE in "$@"; do echo "$LINE" >&2; done
    exit 1
}

cleanup() {
    [ -n "$WORK_DIR" ] && rm -rf "$WORK_DIR"
    [ -n "$LOCKED" ] && rm -rf "$LOCK_DIR"
    return 0
}

# --- Small helpers ---

# A process that ended but was not collected yet (zombie) has no exe.
is_alive() {
    [ -e "/proc/$1/exe" ]
}

# Seconds since the TV started (unlike the date, it never jumps).
uptime_s() {
    cut -d . -f 1 /proc/uptime
}

# run_limited <seconds> <command...>: kills the command if it takes longer.
run_limited() {
    LIMIT=$1
    shift
    "$@" < /dev/null &
    LIMITED_PID=$!
    while is_alive "$LIMITED_PID"; do
        if [ "$LIMIT" -le 0 ]; then
            kill -9 "$LIMITED_PID" 2>/dev/null
            wait "$LIMITED_PID" 2>/dev/null
            return 124
        fi
        sleep 1
        LIMIT=$((LIMIT - 1))
    done
    wait "$LIMITED_PID"
}

# First word printed by "<binary> <argument>", e.g. 1.106.6
binary_version() {
    run_limited 60 "$1" "$2" 2>/dev/null | head -n 1 | awk '{print $1}'
}

# Free KB on the filesystem of a folder (a long device name can wrap the
# line, so count the columns from the end).
free_kb() {
    df -k "$1" 2>/dev/null | tail -n 1 | awk '{print $(NF-2)}'
}

has_space() {
    FREE=$(free_kb "$1")
    case "$FREE" in
        ""|*[!0-9]*) return 0 ;;   # unknown: let the next steps find out
    esac
    [ "$FREE" -ge "$2" ]
}

sha256_of() {
    if command -v sha256sum > /dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v openssl > /dev/null 2>&1; then
        openssl dgst -sha256 "$1" | awk '{print $NF}'
    fi
}

fetch() {
    curl -fsSL --connect-timeout 20 --max-time 60 --retry 2 "$1"
}

# Explains the curl failures that are common on old TVs.
curl_hint() {
    case "$1" in
        6|7|28) echo "The TV could not reach the server: check its network connection." ;;
        22)     echo "The server does not have this file: check the version and the architecture." ;;
        23)     echo "The file could not be written: is there enough free space?" ;;
        35|51|58|60|77)
                echo "Secure connection failed. Check the TV's date and time first (now: $(date));"
                echo "if they are right, this webOS version may be too old to trust the server." ;;
        *)      echo "curl failed with code $1." ;;
    esac
}

ask() {
    printf "%s [y/N] " "$1"
    ANSWER=""
    if ! { read -r ANSWER < /dev/tty; } 2>/dev/null; then
        echo
        echo "There is no terminal to ask on."
    fi
    case "$ANSWER" in
        y|Y|yes|Yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

detect_arch() {
    case "$(uname -m)" in
        aarch64|arm64)      echo "arm64" ;;
        armv8l|armv7*|armv6*|arm) echo "arm" ;;
        x86_64|amd64)       echo "amd64" ;;
        i386|i686)          echo "386" ;;
    esac
}

# --- tailscaled ---

daemon_pids() {
    for P in $(pidof tailscaled 2>/dev/null); do
        is_alive "$P" && echo "$P"
    done
}

stop_daemon() {
    PIDS=$(daemon_pids)
    [ -z "$PIDS" ] && return 0
    # shellcheck disable=SC2086 # one argument per pid
    kill $PIDS 2>/dev/null
    N=15
    while [ -n "$(daemon_pids)" ] && [ "$N" -gt 0 ]; do
        sleep 1
        N=$((N - 1))
    done
    PIDS=$(daemon_pids)
    if [ -n "$PIDS" ]; then
        # shellcheck disable=SC2086
        kill -9 $PIDS 2>/dev/null
        sleep 1
    fi
    [ -z "$(daemon_pids)" ]
}

daemon_answers() {
    # With --json this works before the first login too
    run_limited 10 "${BIN_DIR}/tailscale" status --json --peers=false > /dev/null 2>&1
}

# Starts tailscaled and succeeds only if it answers and stays up.
start_daemon() {
    rm -f "$SOCKET"

    # Same as the boot script: /etc is read-only on webOS
    if ! grep -q "resolv\.conf" /proc/mounts; then
        cp /etc/resolv.conf /tmp/resolv.conf && mount -o bind /tmp/resolv.conf /etc/resolv.conf
    fi

    TUN=""
    [ -e /dev/net/tun ] || TUN="--tun=userspace-networking"

    # Detached from this session: with a plain "&" tailscaled is killed
    # (SIGHUP) when the SSH connection is closed.
    DETACH=nohup
    command -v setsid > /dev/null 2>&1 && DETACH=setsid
    PATH="${BIN_DIR}:/usr/sbin:/usr/bin:/sbin:/bin" \
        $DETACH "${BIN_DIR}/tailscaled" $TUN > "$DAEMON_LOG" 2>&1 < /dev/null &

    UNTIL=$(($(uptime_s) + START_TIMEOUT))
    while [ "$(uptime_s)" -lt "$UNTIL" ]; do
        sleep 2
        [ -n "$(daemon_pids)" ] || return 1
        if daemon_answers; then
            # Some failures come a moment after the start
            sleep 3
            [ -n "$(daemon_pids)" ] && daemon_answers
            return
        fi
    done
    return 1
}

show_failed_log() {
    cp "$DAEMON_LOG" "$FAILED_LOG" 2>/dev/null
    echo "Last lines of its log (all of it in ${FAILED_LOG}):" >&2
    tail -n 8 "$FAILED_LOG" >&2
}

# --- Steps ---

download() {
    echo "Downloading Tailscale ${VERSION} (${ARCH})..."
    # The checksum first: it is tiny, and a wrong version fails at once
    EXPECTED_SHA=$(fetch "${URL}.sha256")
    CODE=$?
    [ "$CODE" -eq 0 ] || die "could not download ${URL}.sha256" "$(curl_hint $CODE)" "Nothing was changed."
    EXPECTED_SHA=$(echo "$EXPECTED_SHA" | awk '{print $1; exit}' | tr 'A-F' 'a-f')
    case "$EXPECTED_SHA" in
        *[!0-9a-f]*) EXPECTED_SHA="" ;;
    esac
    [ "${#EXPECTED_SHA}" -eq 64 ] || die "the published checksum is not valid." "Nothing was changed."

    PROGRESS="-sS"
    [ -t 2 ] && PROGRESS="-#"
    # Gives up if the transfer stalls for a minute
    curl -fL $PROGRESS --connect-timeout 20 --speed-limit 1000 --speed-time 60 --retry 2 -o "$TARBALL" "$URL"
    CODE=$?
    [ "$CODE" -eq 0 ] || die "could not download ${URL}" "$(curl_hint $CODE)" "Nothing was changed."

    echo "Verifying the SHA-256 checksum..."
    ACTUAL_SHA=$(sha256_of "$TARBALL")
    [ -n "$ACTUAL_SHA" ] || die "this TV has neither sha256sum nor openssl: the download cannot be verified." "Nothing was changed."
    [ "$ACTUAL_SHA" = "$EXPECTED_SHA" ] || die "checksum mismatch, the download is damaged or was altered." \
        "  expected: ${EXPECTED_SHA}" "  got:      ${ACTUAL_SHA}" "Nothing was changed."
}

extract_and_test() {
    echo "Extracting..."
    # Some busybox builds have a tar without gzip support
    tar -xzf "$TARBALL" -C "$WORK_DIR" "${DIST}/tailscaled" "${DIST}/tailscale" 2>/dev/null \
        || gzip -dc "$TARBALL" | tar -xf - -C "$WORK_DIR" "${DIST}/tailscaled" "${DIST}/tailscale" \
        || die "could not extract the binaries." "Nothing was changed."
    rm -f "$TARBALL"
    NEW_DIR="${WORK_DIR}/${DIST}"
    chmod 755 "${NEW_DIR}/tailscale" "${NEW_DIR}/tailscaled" \
        || die "could not extract the binaries." "Nothing was changed."

    echo "Testing the new binaries..."
    for TEST in "tailscale version" "tailscaled --version"; do
        # shellcheck disable=SC2086 # name and argument
        set -- $TEST
        GOT=$(binary_version "${NEW_DIR}/$1" "$2")
        [ "$GOT" = "$VERSION" ] || die "the new '$1' does not run on this TV (it answered '${GOT}')." \
            "Is '${ARCH}' the right architecture?" "Nothing was changed."
    done
}

put_back_old() {
    mv -f "${WORK_DIR}/old/tailscaled" "${BIN_DIR}/tailscaled" \
        && mv -f "${WORK_DIR}/old/tailscale" "${BIN_DIR}/tailscale"
}

swap_binaries() {
    # From here to the end, losing the SSH connection (likely, when it goes
    # through Tailscale itself) or Ctrl-C must not stop the job half way.
    trap : HUP INT TERM PIPE

    HAS_OLD=""
    if [ -f "${BIN_DIR}/tailscale" ] && [ -f "${BIN_DIR}/tailscaled" ]; then
        # Hard links: no copy, and the files in use are never missing
        mkdir "${WORK_DIR}/old" || die "could not back up the current version." "Nothing was changed."
        for B in tailscale tailscaled; do
            ln "${BIN_DIR}/$B" "${WORK_DIR}/old/$B" 2>/dev/null \
                || cp -p "${BIN_DIR}/$B" "${WORK_DIR}/old/$B" \
                || die "could not back up the current version." "Nothing was changed."
        done
        HAS_OLD=1
    fi

    if [ -n "$(daemon_pids)" ]; then
        echo "Stopping tailscaled..."
        stop_daemon || die "could not stop the running tailscaled." "Nothing was changed."
    fi

    echo "Installing the new version..."
    if mv -f "${NEW_DIR}/tailscaled" "${BIN_DIR}/tailscaled" \
        && mv -f "${NEW_DIR}/tailscale" "${BIN_DIR}/tailscale"; then
        sync
        echo "Starting tailscaled (up to ${START_TIMEOUT} seconds)..."
        start_daemon && return 0
        echo "Error: tailscaled ${VERSION} does not start." >&2
        show_failed_log
    else
        echo "Error: could not write to ${BIN_DIR}." >&2
    fi

    stop_daemon
    if [ -z "$HAS_OLD" ]; then
        die "Tailscale is not working, and there is no previous version to go back to." \
            "It was not set to start with the TV."
    fi
    echo "Going back to the previous version..." >&2
    if ! put_back_old; then
        # Keep the only good copy: do not let cleanup delete it
        KEPT="${WORK_DIR}/old"
        WORK_DIR=""
        die "could not put the previous version back. Its files are in ${KEPT}"
    fi
    sync
    if start_daemon; then
        die "the update failed. The previous version was restored and is running."
    fi
    die "the update failed. The previous version was restored, but it does not start either." \
        "Restart the TV; if that does not help, see ${DAEMON_LOG}"
}

setup_boot() {
    # The app (Tailscale Manager) keeps a symlink here to its own boot script:
    # writing through it would change the app's file. A link that points to
    # nothing is what an uninstalled app leaves behind.
    [ -L "$INIT_SCRIPT" ] && [ ! -e "$INIT_SCRIPT" ] && rm -f "$INIT_SCRIPT"
    if [ -L "$INIT_SCRIPT" ]; then
        echo "The start with the TV is managed by the Tailscale Manager app: left as it is."
        return
    fi
    # "Start with the TV" turned off in the app
    if { [ -d "$APP_DIR" ] && [ -e "$BOOT_OFF_FLAG" ]; } || { [ -f "$INIT_SCRIPT" ] && [ ! -x "$INIT_SCRIPT" ]; }; then
        echo "The start with the TV is turned off: left as it is."
        return
    fi
    echo "Setting tailscaled to start with the TV..."
    mkdir -p "$INIT_DIR" && cat > "$INIT_SCRIPT" <<'EOF' && chmod 755 "$INIT_SCRIPT" && return
#!/bin/sh
export PATH=/media/developer/bin:/usr/sbin:/usr/bin:/sbin:/bin
cp /etc/resolv.conf /tmp/resolv.conf
mount -o bind /tmp/resolv.conf /etc/resolv.conf
# No TUN device: userspace networking still joins the tailnet.
TUN=
[ -e /dev/net/tun ] || TUN=--tun=userspace-networking
/media/developer/bin/tailscaled $TUN > /tmp/tailscaled.log 2>&1 &
EOF
    echo "Warning: could not write ${INIT_SCRIPT}: Tailscale will not start with the TV." >&2
}

setup_path() {
    grep -q "$BIN_DIR" "$PROFILE" 2>/dev/null && return
    echo "export PATH=\$PATH:${BIN_DIR}" >> "$PROFILE" \
        || echo "Warning: could not add ${BIN_DIR} to the PATH." >&2
}

# One run at a time (a lock left by a run that was killed is ignored).
take_lock() {
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        OTHER=$(cat "${LOCK_DIR}/pid" 2>/dev/null)
        [ -n "$OTHER" ] && is_alive "$OTHER" && die "this script is already running (process ${OTHER})."
    fi
    LOCKED=1
    echo $$ > "${LOCK_DIR}/pid"
}

# --- Uninstall ---

account_ids() {
    run_limited 10 "${BIN_DIR}/tailscale" switch --list 2>/dev/null | awk 'NR > 1 {print $1}'
}

# After a switch, the account needs a moment before it can log out.
wait_account() {
    N=10
    while [ "$N" -gt 0 ]; do
        run_limited 10 "${BIN_DIR}/tailscale" status --json --peers=false 2>/dev/null \
            | grep "\"BackendState\"" | grep -v -q -e NoState -e Starting && return 0
        sleep 1
        N=$((N - 1))
    done
    return 1
}

# Logs out every account. The TV can no longer connect with them, but it stays
# listed in the admin console until someone removes it there.
# Fails if at least one could not be logged out.
logout_all() {
    [ -x "${BIN_DIR}/tailscale" ] || return 1
    if [ -z "$(daemon_pids)" ]; then
        [ -x "${BIN_DIR}/tailscaled" ] && start_daemon || return 1
    fi
    IDS=$(account_ids)
    if [ -z "$IDS" ]; then
        # No account, or a version without "switch --list"
        run_limited 30 "${BIN_DIR}/tailscale" logout > /dev/null 2>&1
        return
    fi
    FAILED=0
    for ID in $IDS; do
        # "switch" fails for the account already in use when it is the only one
        run_limited 20 "${BIN_DIR}/tailscale" switch "$ID" > /dev/null 2>&1
        wait_account
        run_limited 30 "${BIN_DIR}/tailscale" logout > /dev/null 2>&1
        # What counts is that the account is gone from the list
        account_ids | grep -q -x "$ID" && FAILED=1
    done
    return "$FAILED"
}

uninstall() {
    if [ ! -e "${BIN_DIR}/tailscale" ] && [ ! -e "${BIN_DIR}/tailscaled" ] \
        && [ ! -e "$INIT_SCRIPT" ] && [ ! -L "$INIT_SCRIPT" ] && [ ! -d "$STATE_DIR" ]; then
        echo "Tailscale is not installed: nothing to do."
        exit 0
    fi

    echo "This removes Tailscale from the TV: its programs and its start with the TV."
    case "${SSH_CONNECTION%% *}" in
        100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*|fd7a:115c:a1e0:*)
            echo "You are connected through Tailscale: you will lose this connection, but the"
            echo "script goes on to the end. Then only the local address of the TV will work." ;;
    esac
    ask "Proceed?" || { echo "Aborted: nothing was changed."; exit 0; }
    WIPE=""
    if [ -d "$STATE_DIR" ]; then
        echo "Its accounts and settings can be deleted too. Answer no to keep them, so that a"
        echo "new installation works without logging in again."
        ask "Log out and delete them? This cannot be undone." && WIPE=1
    fi

    take_lock
    # Do not stop half way if the connection drops
    trap : HUP INT TERM PIPE

    LOGOUT_FAILED=""
    if [ -n "$WIPE" ]; then
        echo "Logging out..."
        logout_all || LOGOUT_FAILED=1
    fi

    if [ -n "$(daemon_pids)" ]; then
        echo "Stopping tailscaled..."
        stop_daemon || die "could not stop tailscaled: nothing was removed." "Restart the TV and try again."
    fi

    echo "Removing..."
    # Network interface and firewall rules that tailscaled may leave behind
    [ -x "${BIN_DIR}/tailscaled" ] && run_limited 20 "${BIN_DIR}/tailscaled" --cleanup > /dev/null 2>&1
    LEFT=""
    for F in "$INIT_SCRIPT" "$BOOT_OFF_FLAG" "${BIN_DIR}/tailscale" "${BIN_DIR}/tailscaled" \
        "$SOCKET" "$DAEMON_LOG" "$FAILED_LOG"; do
        rm -f "$F" || LEFT="${LEFT} ${F}"
    done
    rm -rf "${BIN_DIR}"/.tailscale-staging.*
    if [ -n "$WIPE" ]; then
        rm -rf "$STATE_DIR" || LEFT="${LEFT} ${STATE_DIR}"
    fi
    # The folder and its PATH entry only go if nothing else uses them
    if rmdir "$BIN_DIR" 2>/dev/null && [ -f "$PROFILE" ]; then
        sed -i "\\#^export PATH=\\\$PATH:${BIN_DIR}/*\$#d" "$PROFILE"
    fi
    sync

    [ -z "$LEFT" ] || die "some files could not be removed:${LEFT}"
    echo "Done! Tailscale was removed."
    if [ -n "$LOGOUT_FAILED" ]; then
        echo "The TV could not log out of every account: remove it in the admin console:"
        echo "https://login.tailscale.com/admin/machines"
    elif [ -n "$WIPE" ]; then
        echo "The TV may still be listed in the admin console, logged out. You can remove it there:"
        echo "https://login.tailscale.com/admin/machines"
    fi
    [ -n "$WIPE" ] || [ ! -d "$STATE_DIR" ] || echo "Accounts and settings were kept in ${STATE_DIR}"
    echo "Restart the TV when you can, to undo the change to /etc/resolv.conf."
    exit 0
}

main() {
    [ "$(id -u)" -eq 0 ] \
        || die "this script must be run as root." "See https://www.webosbrew.org/guides/rooting/"
    [ -f /etc/starfish-release ] || die "this script is for webOS TVs only."

    case "$1" in
        uninstall|--uninstall) uninstall ;;
    esac

    ARCH="$2"
    [ -n "$ARCH" ] || ARCH=$(detect_arch)
    case "$ARCH" in
        "") die "unknown architecture '$(uname -m)'." "Give it as the second argument: arm, arm64, amd64 or 386." ;;
        *[!a-z0-9]*) die "invalid architecture '${ARCH}'." ;;
    esac
    echo "Architecture: ${ARCH} (uname -m: $(uname -m))"

    VERSION="$1"
    if [ -z "$VERSION" ]; then
        echo "Checking the latest version..."
        INDEX=$(fetch "${PKGS_URL}/?mode=json")
        CODE=$?
        [ "$CODE" -eq 0 ] || die "could not read the latest version from ${PKGS_URL}" "$(curl_hint $CODE)"
        VERSION=$(echo "$INDEX" \
            | sed -n "s/.*\"${ARCH}\"[[:space:]]*:[[:space:]]*\"tailscale_\([0-9.]*\)_${ARCH}\.tgz\".*/\1/p" \
            | head -n 1)
        [ -n "$VERSION" ] || die "no Tailscale build found for '${ARCH}'."

        INSTALLED=""
        [ -x "${BIN_DIR}/tailscale" ] && INSTALLED=$(binary_version "${BIN_DIR}/tailscale" version)
        if [ "$INSTALLED" = "$VERSION" ]; then
            echo "Already up to date: ${INSTALLED}"
            [ -n "$(daemon_pids)" ] || echo "But tailscaled is not running: reinstalling also starts it."
            ask "Reinstall anyway?" || { echo "Nothing to do."; exit 0; }
        else
            echo "Installed: ${INSTALLED:-none}, latest: ${VERSION}"
            ask "Proceed?" || { echo "Aborted. (To skip the question, give the version as an argument.)"; exit 0; }
        fi
    fi
    case "$VERSION" in
        *[!0-9.]*) die "invalid version '${VERSION}' (expected e.g. 1.106.6)." ;;
    esac

    take_lock

    # Next to the install folder: same filesystem, so the swap is a rename.
    # Leftovers of a run cut by a power loss are removed.
    rm -rf "${BIN_DIR}"/.tailscale-staging.*
    WORK_DIR="${BIN_DIR}/.tailscale-staging.$$"
    mkdir -p "$WORK_DIR" || die "could not write to ${BIN_DIR}."
    has_space "$WORK_DIR" "$BINARIES_KB" \
        || die "not enough free space for the binaries: $((BINARIES_KB / 1024)) MB needed, $((FREE / 1024)) MB free." \
            "Remove some apps from the TV and try again."

    DIST="tailscale_${VERSION}_${ARCH}"
    URL="${PKGS_URL}/${DIST}.tgz"
    # On storage if it fits: /tmp is in RAM, which is scarce on old TVs
    if has_space "$WORK_DIR" $((BINARIES_KB + TARBALL_KB)); then
        TARBALL="${WORK_DIR}/tailscale.tgz"
    elif has_space /tmp "$TARBALL_KB"; then
        TARBALL="${LOCK_DIR}/tailscale.tgz"
    else
        die "not enough free space for the download."
    fi

    download
    extract_and_test
    swap_binaries
    setup_boot
    setup_path

    echo "Done! Tailscale ${VERSION} is running."
    echo "Check it with 'tailscale status', or log in with 'tailscale up' if this is the first time."
    [ -e /dev/net/tun ] || echo "Note: this TV has no TUN device, so Tailscale uses userspace networking (see the README)."
    exit 0
}

main "$@"

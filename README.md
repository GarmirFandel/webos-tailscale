# webOS Tailscale Installer

A shell script to install and update [Tailscale](https://tailscale.com/) on rooted LG webOS TVs (via [Homebrew Channel](https://www.webosbrew.org/)).
It is based on  [@mariotaku](https://github.com/mariotaku)'s original script, but with a few modifications/upgrades, like TV architecture auto-detection, latest Tailscale version fetching and checksum verification.

> **Prefer the app.** The companion Homebrew Channel app
> [GarmirFandel/webos-tailscale-manager](https://github.com/GarmirFandel/webos-tailscale-manager)
> (Tailscale Manager) installs and updates Tailscale by itself (same JSON index,
> SHA-256 check, test run and rollback), with no SSH session needed. It also
> shows the connection and your devices, logs in with a QR code, picks an exit
> node, handles several accounts and notifies new versions on the TV. It can
> fully replace this script; the script stays available for people who prefer
> the command line.
>
> The two use the same layout (`/media/developer/bin` and the
> `init.d/tailscaled` boot script) but do not depend on each other: the app
> picks up a Tailscale installed by this script as it is, and you can keep
> using either one, or both.

## Requirements

- A rooted LG webOS TV with Homebrew Channel installed ([rooting guide](https://www.webosbrew.org/guides/rooting/))
- SSH access to the TV (enabled via Homebrew Channel settings)

## Usage

Over SSH on the TV, this always runs the latest version of the script:

```sh
curl -fsSL https://raw.githubusercontent.com/GarmirFandel/webos-tailscale/main/install-tailscale.sh | sh
```

This auto-detects both the device architecture and the latest stable Tailscale version.

You can also specify a version and/or architecture explicitly:

```sh
curl -fsSL https://raw.githubusercontent.com/GarmirFandel/webos-tailscale/main/install-tailscale.sh | sh -s -- 1.104.1 arm64
curl -fsSL https://raw.githubusercontent.com/GarmirFandel/webos-tailscale/main/install-tailscale.sh | sh -s -- "" arm64      # latest version, forced architecture
```

If you'd rather pin a specific release of the script, replace `main` in the URL
with a tag from the [tags page](https://github.com/GarmirFandel/webos-tailscale/tags) (e.g. `v2.0.0`).

| Argument | Description | Default |
|---|---|---|
| `$1` (version) | Tailscale version to install. Leave empty (`""`) to auto-detect the latest. | auto-detect |
| `$2` (arch) | Target architecture (`arm`, `arm64`, `amd64`, `386`). | auto-detected via `uname -m` |

## What it does

1. Verifies it's running as root on a webOS device
2. Detects the device architecture (or uses the one explicitly provided)
3. Reads the latest stable Tailscale version for that architecture from the official JSON index (`https://pkgs.tailscale.com/stable/?mode=json`), if none is specified
4. Downloads the tarball to a temporary file in `/tmp` and verifies it against the SHA-256 checksum Tailscale publishes next to it (`<tarball>.sha256`); on a mismatch it stops without touching anything
5. Extracts `tailscale` and `tailscaled` to a staging folder and checks that the new `tailscale version` actually runs on the TV
6. Only then stops the running `tailscaled` and swaps the new binaries into `/media/developer/bin/`
7. Registers `tailscaled` as a Homebrew Channel init.d service, so it starts automatically on boot
8. Sets up a bind-mount for `/etc/resolv.conf`, needed because `/etc/` is read-only on webOS
9. Adds the install directory to `PATH` in `/home/root/.profile`
10. Removes its temporary files, whether it succeeded or not

## First-time setup

After installing, authenticate the device on your tailnet:

```sh
export PATH=$PATH:/media/developer/bin
tailscale up --hostname=your-tv-name --netfilter-mode=off --accept-dns=false
```

- `--netfilter-mode=off` — avoids errors from missing iptables kernel modules on webOS
- `--accept-dns=false` — avoids errors from the read-only `/etc/` filesystem (MagicDNS isn't usable here anyway)

Open the printed login link on any other device's browser to complete authentication.

## Updating

Just re-run the same `curl | sh` command you used for the installation (a shell alias for it in `~/.profile` works well).
It stops the running `tailscaled` only after the new binaries have been downloaded, verified and tested, then replaces them. No need to re-authenticate: Tailscale's node state persists independently of the binaries.

Or let the [webos-tailscale-manager](https://github.com/GarmirFandel/webos-tailscale-manager) handle updates for you.

## Notes

- Tested on webOS 6 (LG C1, arm64) and an older arm (32-bit) webOS model.
- If `tailscale`/`tailscaled` aren't found right after install in an already-open SSH session, either run `export PATH=$PATH:/media/developer/bin` or reconnect — `.profile` is only read on new sessions.
- `/tmp` is in RAM on webOS: the download (~30 MB) is deleted as soon as the binaries are extracted.

## Credits

- [@mariotaku](https://github.com/mariotaku)
- Claude Opus 5.5

## License

MIT

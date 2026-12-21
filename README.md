# webOS Tailscale Installer

A shell script to install and update [Tailscale](https://tailscale.com/) on rooted LG webOS TVs (via [Homebrew Channel](https://www.webosbrew.org/)).
It is based on  [@mariotaku](https://github.com/mariotaku)'s original script, but with a few modifications/upgrades, like TV architecture auto-detection, latest Tailscale version fetching and checksum verification.

> **Prefer the app.** The companion Homebrew Channel app
> [GarmirFandel/webos-tailscale-app](https://github.com/GarmirFandel/webos-tailscale-app)
> now installs and updates Tailscale by itself (same JSON index, SHA-256 check,
> test run and rollback), with no SSH session needed. It can fully replace this
> script; the script stays available for people who prefer the command line.

## Requirements

- A rooted LG webOS TV with Homebrew Channel installed ([rooting guide](https://www.webosbrew.org/guides/rooting/))
- SSH access to the TV (enabled via Homebrew Channel settings)

## Usage

Don't pipe the script from the `main` branch straight into `sh`
(`curl ... /main/install-tailscale.sh | sh`): it runs as root, and you would be
running whatever `main` contains at that moment, unread. Download a **tagged
release** instead, read it, then run it.

Over SSH on the TV:

```sh
cd /tmp
curl -fsSLO https://raw.githubusercontent.com/GarmirFandel/webos-tailscale/v2.0.0/install-tailscale.sh
more install-tailscale.sh      # read it before running it
sh install-tailscale.sh
```

Replace `v2.0.0` with the release you want (see the
[releases/tags](https://github.com/GarmirFandel/webos-tailscale/tags)). For an
even stronger guarantee, use a full commit hash instead of the tag: a commit
hash can never point to different content later, while a tag in principle can.

```sh
curl -fsSLO https://raw.githubusercontent.com/GarmirFandel/webos-tailscale/<commit-sha>/install-tailscale.sh
```

This auto-detects both the device architecture and the latest stable Tailscale version.

You can also specify a version and/or architecture explicitly:

```sh
sh install-tailscale.sh 1.104.1 arm64
sh install-tailscale.sh "" arm64      # latest version, forced architecture
```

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

Re-run the script you downloaded (or download a newer tagged release first, and read it again):

```sh
sh /tmp/install-tailscale.sh
```

It stops the running `tailscaled` only after the new binaries have been downloaded, verified and tested, then replaces them. No need to re-authenticate: Tailscale's node state persists independently of the binaries.

Or let the [webos-tailscale-app](https://github.com/GarmirFandel/webos-tailscale-app) handle updates for you.

If you set up a shell alias that runs `curl ... /main/install-tailscale.sh | sh`
(for example in `~/.profile`), replace it with the download-read-run steps above
or switch to the app.

## Notes

- Tested on webOS 6 (LG C1, arm64) and an older arm (32-bit) webOS model.
- If `tailscale`/`tailscaled` aren't found right after install in an already-open SSH session, either run `export PATH=$PATH:/media/developer/bin` or reconnect — `.profile` is only read on new sessions.
- `/tmp` is in RAM on webOS: the download (~30 MB) is deleted as soon as the binaries are extracted.

## Credits

- [@mariotaku](https://github.com/mariotaku)
- Claude Opus 5.5

## License

MIT

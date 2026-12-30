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
4. Checks the free space, downloads the tarball and verifies it against the SHA-256 checksum Tailscale publishes next to it (`<tarball>.sha256`)
5. Extracts `tailscale` and `tailscaled` to a staging folder and checks that both actually run on the TV. Up to here, any error stops the script without touching the installed version
6. Stops the running `tailscaled`, swaps the new binaries into `/media/developer/bin/` and starts the new one
7. Waits for `tailscaled` to answer. **If it doesn't, the previous version is put back and restarted**, and the log of the failed start is kept in `/tmp/tailscaled-failed.log`
8. Registers `tailscaled` as a Homebrew Channel init.d service, so it starts automatically on boot (left alone if Tailscale Manager handles it, or if you turned it off)
9. Bind-mounts a copy of `/etc/resolv.conf`, needed because `/etc/` is read-only on webOS
10. Adds the install directory to `PATH` in `/home/root/.profile`
11. Removes its temporary files, whether it succeeded or not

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
The running `tailscaled` is stopped only after the new binaries have been downloaded, verified and tested, and if the new version doesn't start the previous one comes back by itself. No need to re-authenticate: Tailscale's node state persists independently of the binaries.

You can also update while connected **through** Tailscale: the connection freezes for a few seconds or drops, but the script carries on to the end.

Or let the [webos-tailscale-manager](https://github.com/GarmirFandel/webos-tailscale-manager) handle updates for you.

## Uninstalling

```sh
curl -fsSL https://raw.githubusercontent.com/GarmirFandel/webos-tailscale/main/install-tailscale.sh | sh -s -- uninstall
```

It asks for confirmation, then stops Tailscale and removes its programs and its start with the TV. A second question lets you choose what happens to the accounts and settings (`/var/lib/tailscale`): log out and delete them, or keep them so that a new installation works without logging in again.

After logging out, the TV can stay listed in the [admin console](https://login.tailscale.com/admin/machines) as a disconnected device: remove it there if you no longer need it.

Connect to the TV with its local address: over Tailscale you would lose the connection (the script still goes on to the end). If you use Tailscale Manager, you can do the same with "Uninstall Tailscale" in its settings; the script does not remove the app.

## Notes

- Tested on webOS 6 (LG C1, arm64) and an older arm (32-bit) webOS model.
- If `tailscale`/`tailscaled` aren't found right after install in an already-open SSH session, either run `export PATH=$PATH:/media/developer/bin` or reconnect — `.profile` is only read on new sessions.
- About 160 MB of free space are needed during the installation (100 MB if there is enough free RAM for the download); the installed binaries take about 72 MB.

### Older TVs (webOS 3 and 4)

- The script only relies on basic tools and has fallbacks for the ones an old webOS may lack. This was checked by hiding those tools on a webOS 6 TV, not on every old model: if something fails on yours, please [open an issue](https://github.com/GarmirFandel/webos-tailscale/issues) with the output.
- Without a TUN device (`/dev/net/tun`), Tailscale runs with [userspace networking](https://tailscale.com/kb/1112/userspace-networking): the TV can be reached from your tailnet, but the apps on the TV cannot open connections to your other devices or use an exit node.
- "Secure connection failed" usually means that the TV's date and time are wrong.

## Credits

- [@mariotaku](https://github.com/mariotaku)
- Claude Opus 5.5

## License

MIT

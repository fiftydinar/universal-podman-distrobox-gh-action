# Universal Podman + Distrobox GitHub Action

Install the [`pkgforge-dev/distrobox-AppImage`](https://github.com/pkgforge-dev/distrobox-AppImage)
(podman + distrobox) **ahead of the runner's preinstalled Podman**, with:

- an AppImage installed as `distrobox` in a writable directory outside `$HOME` (default `/opt/podman-distrobox`);
- `podman` as a symlink to the same AppImage, plus `distrobox-*` helper symlinks;
- isolated portable directories next to the AppImage (`distrobox.home`, `distrobox.share`, `distrobox.config`, `distrobox.cache`) so the AppImage never touches the runner's older Podman database in `$HOME/.local/share/containers`;
- an AppArmor `userns` profile when the host restricts unprivileged user namespaces (Ubuntu 24.04+ with `kernel.apparmor_restrict_unprivileged_userns=1`), so rootless Podman and Distrobox work;
- the install directory prepended to `PATH` via `GITHUB_PATH` for subsequent steps;
- optional `/usr/local/bin/podman` symlink (`sudo-symlink: true`) so commands run through `sudo`, which uses `secure_path`, also use the AppImage Podman.

## Why use this action?

GitHub-hosted Ubuntu runners ship an old Podman and no Distrobox. At the time of
writing, this action installs **Distrobox 2.0.0 with bundled Podman 6.2.1**, while the
runner images provide Podman 3.4.4 (Ubuntu 22.04), 4.9.3 (Ubuntu 24.04), or 5.7.0
(Ubuntu 26.04), and no `distrobox` command at all.

Reasons to use it in CI:

- **Latest upstream Distrobox and Podman** — the action resolves the newest
  `pkgforge-dev/distrobox-AppImage` release automatically (or installs a version/tag
  you pin), so you are not limited by the outdated Podman packages in the runner image
  and get a current Distrobox that is not preinstalled.
- **One self-contained artifact, no apt installs** — no `apt-get`, no third-party
  repositories, no build step. The AppImage bundles both Podman and Distrobox, which
  makes setup faster and less brittle than installing and upgrading them separately.
- **Consistent versions across runner images** — every job gets the same Podman and
  Distrobox regardless of whether it runs on Ubuntu 22.04, 24.04, 26.04, or arm64.
- **Rootless Podman works on Ubuntu 24.04+ out of the box** — the action installs the
  required AppArmor `userns` profile, avoiding the usual
  `userns_create` / `Operation not permitted` failure when creating rootless containers.
- **Isolated from the runner's Podman** — portable `distrobox.*` directories keep
  Podman's database, config, and cache away from `$HOME/.local/share/containers`, so
  the action does not corrupt or depend on the older preinstalled Podman's state.
- **Rootless by default** — no Docker or Podman daemon to start, and containers run as
  the runner user. `sudo` is used only to prepare the install directory and load the
  AppArmor profile when needed.
- **Works immediately in later steps** — `podman`, `distrobox`, and the `distrobox-*`
  helpers are on `PATH`; no wrapper scripts or manual environment variables are needed.
- **Works with `sudo` too when needed** — set `sudo-symlink: true` and the action
  exposes `podman` in `/usr/local/bin`, so tools that run `sudo --preserve-env podman`
  still get the AppImage instead of the runner's old Podman when `sudo` resets `PATH`
  to `secure_path`.
- **Leaves system Podman untouched** — `/usr/bin/podman` and system packages are not
  modified; only `PATH` is prepended so the AppImage takes precedence for the rest of
  the job (and, with `sudo-symlink: true`, a `/usr/local/bin/podman` symlink is added).
- **x86_64 and aarch64** — the correct asset is selected automatically for both
  architectures.
- **Pinnable and verifiable** — pin a version, exact release tag, direct URL, and
  optional SHA-256 checksum when reproducible installs matter.
- **Idempotent and state-preserving** — re-running the action replaces the AppImage
  atomically and keeps existing `distrobox.*` state directories, which is useful on
  self-hosted runners or cached workspaces.
- **Practical for CI workloads** — test packages or builds across multiple
  distributions with `distrobox`, run rootless containers with a newer Podman, or
  reuse existing workflows that expect `podman`/`distrobox` CLI commands.

Tested in CI on GitHub-hosted runners:

| Runner | Architecture | Preinstalled Podman | AppImage Podman | Distrobox | AppArmor userns profile |
| --- | --- | --- | --- | --- | --- |
| `ubuntu-22.04` | x86_64 | 3.4.4 | 6.2.1 | 2.0.0 | not needed (`restrict=0`) |
| `ubuntu-24.04` | x86_64 | 4.9.3 | 6.2.1 | 2.0.0 | installed and loaded |
| `ubuntu-24.04-arm` | aarch64 | 4.9.3 | 6.2.1 | 2.0.0 | installed and loaded |
| `ubuntu-26.04` | x86_64 | 5.7.0 | 6.2.1 | 2.0.0 | installed and loaded |

CI checks `command -v podman`/`distrobox` resolution, symlinks, portable directories, portable `GraphRoot`, loaded AppArmor profile, `podman run` (rootless), and a full `distrobox create` → `list` → `enter` → `rm` cycle. It also covers pinned versions, a custom install directory, and idempotent re-runs.

## Usage

```yaml
jobs:
  containers:
    runs-on: ubuntu-24.04
    permissions:
      contents: read
    steps:
      - uses: fiftydinar/universal-podman-distrobox-gh-action@v1

      - name: Verify
        run: |
          command -v podman
          command -v distrobox
          podman --version
          distrobox --version
          podman run --rm docker.io/library/alpine:3.22 echo hello
          distrobox create --name dev --image docker.io/library/ubuntu:24.04 --yes --no-entry
          distrobox enter --name dev --no-tty -- echo inside-distrobox
          distrobox rm --force --yes dev
```

Pin a version or choose a different writable directory outside `$HOME`:

```yaml
- uses: fiftydinar/universal-podman-distrobox-gh-action@v1
  id: podman-distrobox
  with:
    version: "2.0.0"                    # or an exact tag such as 2.0.0@2026-12-25_1798194395
    install-dir: /opt/podman-distrobox  # absolute, writable, outside $HOME
```

To make plain `sudo podman ...` resolve to the AppImage (for tools that invoke Podman
through `sudo`), opt in to the `/usr/local/bin/podman` symlink:

```yaml
- uses: fiftydinar/universal-podman-distrobox-gh-action@v1
  with:
    sudo-symlink: true
```

To install from a mirror or custom build, pass `appimage-url` (and optionally `sha256`):

```yaml
- uses: fiftydinar/universal-podman-distrobox-gh-action@v1
  with:
    appimage-url: https://example.com/distrobox-2.0.0-anylinux-x86_64.AppImage
    sha256: "fcff76e57b4b28f46f6c9eaedb23b4e26aca87c59788a95b83f1739a9ba3e3e4"
```

## Inputs

| Input | Default | Description |
| --- | --- | --- |
| `version` | `latest` | Release to install: `latest`, a version prefix such as `2.0.0`, or an exact release tag. Ignored when `appimage-url` is set. |
| `install-dir` | `/opt/podman-distrobox` | Absolute install directory outside `$HOME`. Created and chowned to the runner user if needed (uses passwordless `sudo` on GitHub-hosted runners). |
| `apparmor-profile` | `true` | Install and load the AppArmor `userns` profile when `/proc/sys/kernel/apparmor_restrict_unprivileged_userns` is `1`. |
| `sudo-symlink` | `false` | Also create `/usr/local/bin/podman -> <install-dir>/podman` so commands run through `sudo` (which uses `secure_path`) use the AppImage Podman. Uses passwordless `sudo` if `/usr/local/bin` is not writable by the runner user. |
| `appimage-url` | `""` | Direct AppImage URL. Skips GitHub release lookup and ignores `version`. |
| `sha256` | `""` | Optional expected SHA-256 of the AppImage. Checked before installation. |
| `github-token` | `${{ github.token }}` | Token used for GitHub API release lookups to avoid rate limits. |

`x86_64`/`amd64` and `aarch64`/`arm64` runners are supported, matching the assets published by `pkgforge-dev/distrobox-AppImage`.

## Outputs

| Output | Description |
| --- | --- |
| `install-dir` | Installation directory prepended to `PATH`. |
| `appimage` | Path to the real AppImage (`<install-dir>/distrobox`). |
| `path` | Same value as `install-dir`. |
| `release-tag` | Resolved release tag, or `direct-url` when `appimage-url` was used. |
| `asset` | Downloaded asset filename. |
| `sha256` | SHA-256 of the installed AppImage. |
| `podman-version` | Version reported by the bundled Podman. |
| `distrobox-version` | Version reported by the bundled Distrobox. |
| `home` | Portable HOME (`<install-dir>/distrobox.home`). |
| `share` | Portable `XDG_DATA_HOME` (`<install-dir>/distrobox.share`). |
| `config` | Portable `XDG_CONFIG_HOME` (`<install-dir>/distrobox.config`). |
| `cache` | Portable `XDG_CACHE_HOME` (`<install-dir>/distrobox.cache`). |
| `apparmor-profile` | Path of the loaded profile, or empty when no profile was needed. |
| `apparmor-profile-name` | Name of the loaded profile, or empty when no profile was needed. |
| `sudo-symlink` | Path of the created `/usr/local/bin/podman` symlink, or empty when `sudo-symlink` was not enabled. |

## How it works

### AppImage layout and symlinks

The real AppImage is installed as:

```text
<install-dir>/distrobox          # real uruntime AppImage
<install-dir>/podman -> distrobox
<install-dir>/distrobox-* -> distrobox
```

The AppImage uses [uruntime](https://github.com/VHSgunzo/uruntime). uruntime resolves the real file behind a symlink and keys its portable directories on that real file's name (`distrobox`). It also passes the invocation name (`ARGV0`) through to `AppRun.sh`, which dispatches the bundled binary:

- `distrobox` → bundled `distrobox`
- `podman` → bundled `podman`

That is why both `distrobox` and the `podman` symlink share the same `distrobox.*` portable directories.

### Portable state and isolation

The action creates these directories beside the real AppImage with `mkdir -p`:

```text
<install-dir>/distrobox.home     # HOME
<install-dir>/distrobox.share    # XDG_DATA_HOME, including containers/storage
<install-dir>/distrobox.config   # XDG_CONFIG_HOME
<install-dir>/distrobox.cache    # XDG_CACHE_HOME
```

No marker files or `--appimage-portable-*` calls are needed: uruntime enables a portable
directory whenever it exists next to the real AppImage. On every invocation, uruntime
sets those environment variables automatically, so Podman's `GraphRoot` is:

```text
<install-dir>/distrobox.share/containers/storage
```

This avoids conflicts with the runner's older Podman database and config under `$HOME/.local/share/containers` and `$HOME/.config/containers`.

### AppArmor on Ubuntu 24.04+

Ubuntu 24.04+ sets `kernel.apparmor_restrict_unprivileged_userns=1` by default, which blocks unprivileged user namespace creation unless the executable is allowed by an AppArmor profile. Rootless Podman and Distrobox fail with a `userns_create` denial / `Operation not permitted` without it.

When the restriction is active, the action writes `/etc/apparmor.d/universal-podman-distrobox-<hash>`:

```text
abi <abi/4.0>,
include <tunables/global>

profile universal-podman-distrobox-<hash> "/opt/podman-distrobox/distrobox" flags=(unconfined) {
  userns,
}
```

and loads it with `apparmor_parser -r -W`. The profile name is derived from a hash of `install-dir`, so multiple install directories do not collide. The profile is attached to the real installed AppImage path, which remains the executable path seen across uruntime extraction and the bundled binary invocations. On hosts where the sysctl is `0` or absent (such as Ubuntu 22.04), no profile is created.

Disable profile management with `apparmor-profile: false` only if you load an equivalent profile yourself or use a host/kernel that does not restrict unprivileged user namespaces.

### Using the AppImage through `sudo`

`sudo` ignores the inherited `PATH` and runs with `secure_path`, so commands such as
`sudo --preserve-env podman ...` do not find `<install-dir>/podman` even after the
action prepends `<install-dir>` to `PATH`. With `sudo-symlink: true`, the action creates:

```text
/usr/local/bin/podman -> <install-dir>/podman -> <install-dir>/distrobox
```

Because `/usr/local/bin` is in the default `secure_path`, `sudo podman` then invokes
the same AppImage and uses the same portable directories. The action refuses to replace
an existing non-symlink `/usr/local/bin/podman`. Without the option, no system path
outside `<install-dir>` is touched and `sudo-symlink` is empty.

## Notes and caveats

- `install-dir` must be absolute, writable by the runner user (after optional `sudo chown`), outside `$HOME`, and use only letters, digits, `.`, `_`, `-`, and `/`.
- The install script is POSIX `sh` (works with `dash`) and runs on Ubuntu GitHub-hosted runners, where `/dev/fuse` is available and `sudo` is passwordless. On self-hosted runners without FUSE, uruntime falls back to extraction; without passwordless `sudo`, choose an `install-dir` the runner user can already write and either pre-load the AppArmor profile or set `apparmor-profile: false` on hosts where it is not needed.
- Each job gets fresh runner state. On self-hosted runners, re-running the action replaces the AppImage atomically and keeps existing `distrobox.*` state directories.
- With `sudo-symlink: true`, `/usr/local/bin/podman` points at the current `install-dir`. On self-hosted runners, re-running with a different `install-dir` repoints it; remove the symlink yourself if you later stop using the action.
- The AppImage is downloaded from the selected GitHub release and checked for the ELF magic header; pass `sha256` if you need content pinning in addition to release tag/version pinning.
- Use `permissions: contents: read` in the calling job if it only needs to consume the action. The default `github.token` is used only for public release lookups.

## Development

The composite action is defined in [`action.yml`](action.yml) and implemented in [`scripts/setup.sh`](scripts/setup.sh), which is POSIX `sh` (tested with `dash`; it does not require Bash). CI is in [`.github/workflows/ci.yml`](.github/workflows/ci.yml).

```bash
sh -n scripts/setup.sh
dash -n scripts/setup.sh
```

## License

MIT — see [`LICENSE`](LICENSE).

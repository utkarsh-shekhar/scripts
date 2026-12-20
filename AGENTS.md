# AGENTS.md — scripts repo

User-level, reproducible setup scripts for **iris** (Arch Linux desktop,
`192.168.10.141`) and small personal utilities. **Homelab infrastructure**
(Proxmox, VMs/LXCs, the Docker stack on `192.168.10.160`, JTV server) lives in
the separate repo `~/Documents/code/homelab` — do not put it here.

## Layout

| Path | What it is |
|---|---|
| `arch-setup.sh` | Modular Arch system package installer (sudo/pacman; interactive, `--all`, `--only`) |
| `iris/` | Per-machine iris setup docs + scripts |
| `iris/setup-iris-remote-access.sh` | Wake-on-LAN + RDP + SSH setup for iris (and LAN proxy helper) |
| `iris/streaming/` | CNCVerse Bridge + Stremio add-on stack (user-level, no sudo) |
| `config/hyprwhspr/` | Tracked config for the hyprwhspr utility |
| `hyprwhspr-cleantext.py`, `wacom.sh` | Small standalone utilities |

## Conventions

- Bash scripts: `#!/usr/bin/env bash`, `set -euo pipefail`, quote paths (there
  are spaces in app paths like `CNCVerse Bridge`), and keep helper/diagnostic
  output readable (`==> ...` step lines).
- Prefer **user-level** installs under `$HOME` (e.g. app in `~/.local/opt/`,
  `.desktop` in `~/.local/share/applications/`, configs in `~/.config/` or
  `~/.<app>/`) when root is not required. `arch-setup.sh` is the exception —
  it installs pacman packages with sudo.
- Scripts must be **idempotent**: safe to re-run; preserve or deterministically
  rebuild generated state.
- Do not commit secrets, tokens, caches, databases, or binaries. Runtime data
  stays on iris; track only config templates / pinned lists under `config/` or
  `iris/*/config/`.
- Support test runs with a throwaway `HOME` (`HOME=/tmp/... ./script.sh`) and
  env overrides for local artifacts (e.g. `CNCVERSE_DEB=...`) instead of
  touching the live profile.
- Keep a `README.md` beside any non-trivial setup area explaining what it
  installs, how to re-run it, file map, and the traps that cost debugging time.

## iris/streaming (CNCVerse Bridge + Stremio)

- `install-cncverse.sh` extracts the upstream Linux `.deb` into
  `~/.local/opt/cncverse-bridge/` (Arch has no dpkg; never use pacman for
  this), writes the desktop entry, merges repos into `~/.cncverse/repos.txt`,
  downloads the 67 extensions in `config/plugins-{cnc,phisher}.txt` into
  `~/.cncverse_bridge/plugins/`, rebuilds `installed_plugins.json`, and copies
  `config/stream_prefs.json` + `config/disabled_plugins.json`.
- CNCVerse Bridge is an unofficial app and **does not auto-start**; the user
  launches it and clicks **Start Server** on `:8080`.
- Startup hangs on "Loading plugins... / Starting..." for minutes because
  `preWarmPluginHosts()` does sequential DNS pre-warm of all providers (dead
  domains × 5 system retries). `patch-cncverse-prewarm.py` bytecode-patches
  `PluginLoader.preWarmPluginHosts()` in `shared-desktop-*.jar` to `return
  Unit`; `install-cncverse.sh` runs it. If the app updates itself, re-apply it
  rather than waiting out the hang.
- `install-stremio-addons.sh` only runs `xdg-open stremio://...` for entries in
  `stremio-addons.txt`; Stremio (flatpak) shows its own install dialog. Do not
  claim an add-on was installed from a script without that UI click.
- Stremio caches per-title stream lists; after config changes tell the user to
  reopen the title or restart Stremio.
- Do not re-enable the 9 disabled extensions or remove
  `filterNonSeekable: true` without testing real playback; see
  `iris/streaming/README.md` for the per-extension reasons.
- Sports Streams (`sports.highfly.to`) rejects the bare `/manifest.json` and
  requires an `ident` from its `/configure` flow (Cloudflare Turnstile). The
  working URL lives in `stremio-addons.txt`.
- JTV server is in the **homelab** repo (`minipc_3e/jtv`, `https://jtv.minipc`).
  JTV premium channels (Star Sports HD etc.) are Widevine DRM DASH and cannot
  play in Stremio; don't promise Stremio playback for them. JTV login/tokens
  are runtime data on VM 600's `minipc_3e/jtv/data` (gitignored).
- The JTV Android app was downloaded to `~/Downloads` but Android emulation was
  explicitly cancelled; do not leave an Android SDK/emulator installed.

## Verify before committing

- `bash -n <script>`; run installer tests against `HOME=$(mktemp -d)` where
  possible.
- Check `git status` — do not commit unrelated user changes or runtime files.
- Git: repo-local identity is `Utkarsh Shekhar <iamutkarshshekhar@gmail.com>`
  and SSH key `~/.ssh/id_ed25519`; push to `master` when asked. Never commit
  secrets/passwords.

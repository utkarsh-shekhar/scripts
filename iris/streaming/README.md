# iris/streaming — CNCVerse Bridge + Stremio add-ons

Reproducible, user-level setup for the streaming stack on **iris** (Arch Linux,
KDE Wayland, flatpak Stremio `com.stremio.Stremio`).

Everything here is installed as `utkarsh` under `$HOME` — **no sudo/pacman**.
The JTV server lives separately in the homelab repo (`minipc_3e/jtv` on VM 600).

---

## What gets installed

| Piece | Where / how |
|---|---|
| **CNCVerse Bridge** (`v1.2.2` at time of writing) | Extract latest `_amd64.deb` → `~/.local/opt/cncverse-bridge/` |
| Desktop launcher | `~/.local/share/applications/cncverse-bridge.desktop` |
| Extension repos | `~/.cncverse/repos.txt` — CNC repo + Phisher repo |
| 67 Cloudstream extensions | `~/.cncverse_bridge/plugins/` — all 47 CNC + 20 curated Phisher (see `config/plugins-*.txt`) |
| Stream prefs | `~/.cncverse_bridge/stream_prefs.json` (from `config/`) |
| Disabled extensions | `~/.cncverse_bridge/disabled_plugins.json` (from `config/`) |
| Stremio add-ons | CNCVerse Bridge (`http://127.0.0.1:8080/manifest.json`) and Sports Streams (configured Highfly link) |

## Run it

```bash
./install-cncverse.sh          # downloads latest release, configures repos + 67 extensions
./install-stremio-addons.sh    # opens each stremio:// link; click Install in Stremio
```

Then launch **CNCVerse Bridge** from the app menu and click **Start Server**
(the app does **not** auto-start at boot). Stremio add-on requests go to
`http://127.0.0.1:8080`.

Test the installer in a throwaway home (does not touch the live profile):

```bash
tmp=$(mktemp -d)
HOME="$tmp" CNCVERSE_DEB=~/Downloads/CNCVerse-Bridge-v1.2.2_amd64.deb \
  ./install-cncverse.sh
rm -rf "$tmp"
```

`CNCVERSE_DEB` is optional; without it the script asks the GitHub API for the
latest release's `*_amd64.deb` asset.

## Files

| File | Purpose |
|---|---|
| `install-cncverse.sh` | Installs/extracts CNCVerse Bridge, patches startup pre-warm, desktop entry, repos, extensions, configs |
| `patch-cncverse-prewarm.py` | Bytecode-patches `PluginLoader.preWarmPluginHosts()` to a no-op (fixes Start Server hanging on "Loading plugins...") |
| `install-stremio-addons.sh` | Opens `stremio://` install URLs via `xdg-open` (Stremio protocol handler) |
| `stremio-addons.txt` | The two add-on manifest URLs installed in Stremio |
| `config/repos.txt` | The two Cloudstream extension repos |
| `config/plugins-cnc.txt` | 47 CNC plugin display names to install |
| `config/plugins-phisher.txt` | 20 Phisher plugin display names to install |
| `config/stream_prefs.json` | Stream filtering / ordering / grouping preferences |
| `config/disabled_plugins.json` | Extensions to leave disabled |

## Why the configs look like this

- **`filterNonSeekable: true`** — CNCVerse exposes HubCloud "Instant Download"
  links that mostly fail (Google Drive quota 403 / pages that aren't video).
  This hides non-seekable / non-playable direct files and archives so the top
  streams in Stremio are more likely to actually play.
- **`excludeCam: true`**, **`showSupport: false`**, **`groupBy: provider`**,
  and `providerOrder` — hides CAM rips and the donate entry, groups streams by
  provider and puts reliable providers first (VegaMovies, MovieBox, CNC Verse,
  HDhub4u, MoviesDrive, …).
- **Disabled extensions** — each one failed on this desktop or points at a dead
  upstream:
  - `JioTVPlusProvider`, `ClownIPTVProvider`: streams go through
    `sxcce.dpdns.org`, which returns 502 for every channel.
  - `EasyPlayProvider` (Android `ContentResolver` error), `PlayZTVProvider`
    (decrypt fails), `QuickIPTV` (invalid M3U header), `PublicSportsIPTV`
    (JSON parse crash), `AnimePahe` (coroutines ABI error), `StreamPlay`
    (missing ksoup class), `Desicinemas` (domain does not resolve).
  - They stay installed; toggle them back under Extensions if upstream recovers.
- **JTV vs Stremio** — JTV server (homelab `https://jtv.minipc`) has the Jio TV
  channels, but Star Sports HD and other premium Jio channels are **Widevine
  DRM DASH**. Stremio cannot play Widevine, and JTV returns 415 for plain
  `.m3u8` requests on those channels. Use the JTV web player (HTTPS, Firefox
  has Widevine CDM installed) or the JTV Android app instead. Star Sports Khel
  in CNCVerse's Vistaar provider is plain HLS and does work in Stremio.

## Gotchas

- **Start Server hanging on "Loading plugins… / Starting…" is a DNS pre-warm
  bug in the app.** Before setting `isPluginsLoaded`, `PluginLoader.preWarmPluginHosts()`
  resolves every provider's `mainUrl` sequentially, and `AdaptiveHostDns.resolveFresh()`
  retries the system resolver five times for each dead domain (its DoH fallback
  loop calls `Dns.SYSTEM.lookup` again). With a handful of unreachable hosts that
  took **2 min 42 s** on iris before the server answered on :8080.
  `patch-cncverse-prewarm.py` replaces that method's bytecode with `return Unit`
  (`getstatic kotlin/Unit.INSTANCE; areturn`), leaving DNS to resolve lazily on
  first use. `install-cncverse.sh` runs it automatically; re-run the patcher
  (or the installer) if an app update restores the original jar.
- **Stremio caches the stream list for a title.** After changing CNCVerse
  settings, go back and reopen the title (or restart Stremio) to see the new
  list.
- **`~/.cncverse_bridge/plugins/` is big and generated.** Do not commit it;
  `stream_cache.json` / `app.log` / `stream_health.json` are runtime state too.
  The installer rebuilds metadata in `installed_plugins.json` from the pinned
  plugin lists.
- **Re-running while CNCVerse Bridge is open** replaces files under
  `~/.local/opt/cncverse-bridge`; restart the app afterwards and click Start
  Server again.
- **Sports Streams is configured, not the bare manifest.**
  `https://sports.highfly.to/manifest.json` now returns "Please reinstall the
  addon…". The working link is the freed `ident` saved from a Cloudflare
  Turnstile verification on `/configure`:
  `https://sports.highfly.to/<ident>/manifest.json`. Config can be edited at
  `https://sports.highfly.to/configure#<ident>` (the ID also lives in Stremio's
  add-on link). Keep that ID private-ish; anyone with the link uses that free
  config.
- **Stremio add-on installs are not file-editable from a script.** The
  `stremio://` URL opens Stremio's own confirmation dialog; `install-stremio-addons.sh`
  opens each one and you click **Install**. `xdg-mime query default
  x-scheme-handler/stremio` should say `com.stremio.Stremio.desktop`.
- **Stremio is a flatpak** (`com.stremio.Stremio`); it shares the host network
  namespace, so `127.0.0.1:8080` inside Stremio reaches CNCVerse on iris.
- **JTV APK** (`~/Downloads/JTV-v2.0-beta.37.apk`) is a manual download; the
  emulator effort was cancelled and nothing Android-related is installed.

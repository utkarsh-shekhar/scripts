#!/usr/bin/env bash
# =============================================================================
#  install-cncverse.sh — install & configure CNCVerse Bridge on iris (user-level)
# =============================================================================
#  CNCVerse Bridge is an unofficial Stremio addon server that runs Cloudstream
#  extensions (CNCVerse + Phisher repos) inside a Compose Desktop app.
#
#  Upstream only publishes a Debian .deb for Linux; iris is Arch, so this
#  extracts the .deb into ~/.local/opt/cncverse-bridge (no pacman/sudo needed)
#  and writes a .desktop entry.
#
#  Then it reproduces the working config from ./config/:
#    - two extension repos (CNC + Phisher)
#    - 47 CNC plugins + 20 curated Phisher plugins (67 total)
#    - stream_prefs.json (hide non-seekable/Instant Download links, group by
#      provider, provider order, no CAM, no support entry)
#    - disabled_plugins.json (9 broken / dead-mirror extensions)
#
#  It does NOT auto-start the app: launch "CNCVerse Bridge" from the menu and
#  click "Start Server" so Stremio can reach http://127.0.0.1:8080.
#
#  Usage:
#    ./install-cncverse.sh
#    CNCVERSE_DEB=/path/to/CNCVerse-Bridge-*.deb ./install-cncverse.sh   # offline/test
# =============================================================================
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_src="$here/config"

APP_ROOT="$HOME/.local/opt/cncverse-bridge"
DESKTOP_DIR="$HOME/.local/share/applications"
CONFIG_DIR="$HOME/.cncverse_bridge"
SETTINGS_DIR="$HOME/.cncverse"

say()  { printf '==> %s\n' "$*"; }
warn() { printf '  !  %s\n' "$*" >&2; }

for cmd in curl python3 ar tar; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "missing required command: $cmd" >&2; exit 1; }
done
python3 -c 'import urllib.request, json' >/dev/null

# ---------------------------------------------------------------------------
# 1. Resolve + download the latest Linux .deb (or use CNCVERSE_DEB)
# ---------------------------------------------------------------------------
deb="${CNCVERSE_DEB:-}"
release_tag="local"
if [ -z "$deb" ]; then
  say "Resolving latest CNCVerse Bridge release..."
  api="https://api.github.com/repos/NivinCNC/CNCVerse-Bridge/releases/latest"
  meta="$(curl -fsSL "$api" | python3 -c '
import json, sys
d = json.load(sys.stdin)
asset = next((a for a in d.get("assets", []) if a["name"].endswith("_amd64.deb")), None)
if not asset:
    raise SystemExit("no _amd64.deb asset in latest release")
print(d.get("tag_name", "latest"), asset["browser_download_url"])
')"
  release_tag="${meta%% *}"
  deb_url="${meta#* }"
  tmp_deb="$(mktemp -d)"
  trap 'rm -rf "$tmp_deb"' EXIT
  deb="$tmp_deb/CNCVerse-Bridge.deb"
  say "Downloading ${release_tag} -> ${deb_url}"
  curl -fsSL -o "$deb" "$deb_url"
fi

# ---------------------------------------------------------------------------
# 2. Extract the .deb into ~/.local/opt/cncverse-bridge
# ---------------------------------------------------------------------------
tmp_extract="$(mktemp -d)"
trap 'rm -rf "$tmp_extract" ${tmp_deb:+"$tmp_deb"}' EXIT

member="$(ar t "$deb" | grep -E '^data\.tar' | head -1 || true)"
[ -n "$member" ] || { echo "cannot find data.tar.* inside $deb" >&2; exit 1; }
( cd "$tmp_extract" && ar x "$deb" "$member" && tar -xf "$member" )
[ -x "$tmp_extract/opt/cncverse-bridge/bin/CNCVerse Bridge" ] || {
  echo "unexpected .deb layout: bin/CNCVerse Bridge missing" >&2; exit 1
}

say "Installing CNCVerse Bridge -> $APP_ROOT"
mkdir -p "$(dirname "$APP_ROOT")"
if pgrep -f "$APP_ROOT/bin/CNCVerse Bridge" >/dev/null 2>&1; then
  warn "CNCVerse Bridge is running — restart it after this script finishes"
fi
rm -rf "$APP_ROOT"
cp -a "$tmp_extract/opt/cncverse-bridge" "$APP_ROOT"

# Neutralise PluginLoader.preWarmPluginHosts(): its sequential DNS pre-warm
# with dead provider domains stalls "Start Server" for minutes (see README).
if [ -f "$here/patch-cncverse-prewarm.py" ]; then
  say "Patching startup DNS pre-warm..."
  python3 "$here/patch-cncverse-prewarm.py" "$APP_ROOT"
fi

# ---------------------------------------------------------------------------
# 3. Desktop entry
# ---------------------------------------------------------------------------
say "Writing desktop entry..."
mkdir -p "$DESKTOP_DIR"
cat > "$DESKTOP_DIR/cncverse-bridge.desktop" <<EOF
[Desktop Entry]
Name=CNCVerse Bridge
Comment=Stremio addon server powered by CNCVerse CS3 plugins
Exec="$APP_ROOT/bin/CNCVerse Bridge"
Icon=$APP_ROOT/lib/CNCVerse_Bridge.png
Terminal=false
Type=Application
Categories=AudioVideo;
EOF
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$DESKTOP_DIR" >/dev/null 2>&1 || true
fi

# ---------------------------------------------------------------------------
# 4. Repos, extensions, stream preferences, disabled list
# ---------------------------------------------------------------------------
say "Configuring repos, plugins and stream settings..."
mkdir -p "$CONFIG_DIR/plugins" "$SETTINGS_DIR"

python3 - "$CONFIG_DIR" "$SETTINGS_DIR" "$config_src" <<'PY'
import hashlib
import json
import os
import re
import shutil
import sys
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed

config_dir, settings_dir, config_src = sys.argv[1:4]
plugins_dir = os.path.join(config_dir, "plugins")
installed_path = os.path.join(config_dir, "installed_plugins.json")
HEADERS = {
    "User-Agent": "Mozilla/5.0",
    "Referer": "https://github.com/",
    "Origin": "https://github.com",
}

def read_list(name):
    with open(os.path.join(config_src, name), encoding="utf-8") as f:
        return [l.strip() for l in f if l.strip() and not l.lstrip().startswith("#")]

def get_bytes(url, timeout=30, retries=3):
    # The repo JSON stores raw file names; some contain spaces (e.g. CNC Verse.cs3).
    url = url.replace(" ", "%20")
    last = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read()
        except Exception as e:  # retry transient reset/timeout
            last = e
            time.sleep(1 + attempt)
    raise last

def get_json(url):
    return json.loads(get_bytes(url).decode("utf-8"))

def sanitize(s):
    return re.sub(r"[^A-Za-z0-9._-]", "_", s).lower()

def norm_repo(url):
    return url.strip().lower().removesuffix("/").replace("/refs/heads/", "/")

def repo_tag(url):
    return hashlib.sha256(norm_repo(url).encode()).hexdigest()[:8]

repos = read_list("repos.txt")
want_cnc = set(read_list("plugins-cnc.txt"))
want_phisher = set(read_list("plugins-phisher.txt"))

selected = []
for repo in repos:
    manifest = get_json(repo)
    plugins = []
    for plist in manifest.get("pluginLists", []):
        plugins.extend(get_json(plist))
    if "CNCVerse-Cloud-Stream-Extension" in repo:
        wanted = want_cnc
    elif "phisher98" in repo:
        wanted = want_phisher
    else:
        wanted = set()
    chosen = [p for p in plugins if p.get("name") in wanted]
    found = {p.get("name") for p in chosen}
    missing = sorted(wanted - found)
    if missing:
        print(f"WARN {repo}: no longer in repo: {', '.join(missing)}", file=sys.stderr)
    selected.append((repo, chosen))

# Persist the repo list exactly as the app expects (one URL per line).
with open(os.path.join(settings_dir, "repos.txt"), "w", encoding="utf-8") as f:
    f.write("\n".join(repos) + "\n")

# Copy the pinned configs.
shutil.copyfile(os.path.join(config_src, "stream_prefs.json"),
                os.path.join(config_dir, "stream_prefs.json"))
shutil.copyfile(os.path.join(config_src, "disabled_plugins.json"),
                os.path.join(config_dir, "disabled_plugins.json"))

installed = []
if os.path.exists(installed_path):
    try:
        with open(installed_path, encoding="utf-8") as f:
            installed = json.load(f)
    except Exception as e:
        print(f"WARN: could not read installed_plugins.json ({e}); starting fresh", file=sys.stderr)
        installed = []

def find_entry(iname, repo):
    for i, e in enumerate(installed):
        if e.get("internalName") == iname and norm_repo(e.get("repoUrl", "")) == norm_repo(repo):
            return i
    return None

jobs = []
for repo, plugins in selected:
    for p in plugins:
        iname = p["internalName"]
        idx = find_entry(iname, repo)
        own = installed[idx] if idx is not None else None
        own_base = None
        if own and own.get("localPath"):
            own_base = os.path.splitext(os.path.basename(own["localPath"]))[0]
        taken = {
            os.path.splitext(os.path.basename(e["localPath"]))[0]
            for e in installed
            if e.get("localPath") and not (e.get("internalName") == iname and norm_repo(e.get("repoUrl", "")) == norm_repo(repo))
        }
        base = own_base or sanitize(iname)
        if base in taken:
            base = f"{sanitize(iname)}-{repo_tag(repo)}"
        dest = os.path.join(plugins_dir, base + ".cs3")

        wanted_hash = p.get("fileHash")
        need = True
        if os.path.exists(dest) and wanted_hash:
            with open(dest, "rb") as f:
                need = "sha256-" + hashlib.sha256(f.read()).hexdigest() != wanted_hash
        if need:
            jobs.append((p, dest, base))

        entry = {
            "internalName": iname,
            "displayName": p.get("name"),
            "version": p.get("version"),
            "fileHash": wanted_hash,
            "repoUrl": repo,
            "localPath": dest,
            "iconUrl": p.get("iconUrl"),
            "tvTypes": p.get("tvTypes") or [],
            "language": p.get("language"),
            "authors": p.get("authors"),
            "description": p.get("description"),
        }
        if idx is None:
            installed.append(entry)
        else:
            installed[idx] = entry

def download(job):
    p, dest, base = job
    data = get_bytes(p["url"])
    wanted_hash = p.get("fileHash")
    got = "sha256-" + hashlib.sha256(data).hexdigest()
    if wanted_hash and got != wanted_hash:
        print(f"WARN {p.get('name')}: hash mismatch (expected {wanted_hash}, got {got})", file=sys.stderr)
    tmp = dest + ".part"
    with open(tmp, "wb") as f:
        f.write(data)
    os.replace(tmp, dest)
    return f"  + {p.get('name')} -> {base}.cs3 ({len(data) // 1024} KB)"

if jobs:
    with ThreadPoolExecutor(max_workers=8) as pool:
        futures = [pool.submit(download, job) for job in jobs]
        for fut in as_completed(futures):
            print(fut.result())

with open(installed_path, "w", encoding="utf-8") as f:
    json.dump(installed, f, ensure_ascii=False, separators=(",", ":"))

print(f"  plugins installed: {len(installed)} total ({len(jobs)} downloaded now)")
print(f"  disabled: {json.load(open(os.path.join(config_dir, 'disabled_plugins.json')))}")
PY

# ---------------------------------------------------------------------------
# 5. Next steps
# ---------------------------------------------------------------------------
say "Done (release: $release_tag)."
cat <<EOF

Next steps:
  1. Launch "CNCVerse Bridge" from the app menu (or: "$APP_ROOT/bin/CNCVerse Bridge").
  2. Click "Start Server" (the server listens on :8080). It does not auto-start at boot.
  3. Install the Stremio add-ons:
       "$here/install-stremio-addons.sh"
     and click Install in Stremio for each dialog.
EOF

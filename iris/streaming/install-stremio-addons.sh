#!/usr/bin/env bash
# =============================================================================
#  install-stremio-addons.sh — open the stremio:// install links on iris
# =============================================================================
#  Stremio (flatpak com.stremio.Stremio) registers x-scheme-handler/stremio, so
#  `xdg-open stremio://...` activates Stremio and shows its "Install addon"
#  dialog. There is no CLI to install add-ons directly into Stremio's profile;
#  this opens each URL from stremio-addons.txt and leaves the final click to
#  you.
#
#  Usage:
#    ./install-stremio-addons.sh                 # uses ./stremio-addons.txt
#    ./install-stremio-addons.sh other-list.txt
# =============================================================================
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
list_file="${1:-$here/stremio-addons.txt}"

[ -f "$list_file" ] || { echo "addon list not found: $list_file" >&2; exit 1; }
command -v xdg-open >/dev/null 2>&1 || { echo "xdg-open is required" >&2; exit 1; }

handler="$(xdg-mime query default x-scheme-handler/stremio 2>/dev/null || true)"
if [ -z "$handler" ]; then
  echo "WARN: no x-scheme-handler/stremio handler registered (is Stremio installed?)" >&2
elif [[ "$handler" != *tremio* ]]; then
  echo "WARN: stremio:// opens '$handler', not Stremio" >&2
fi

if ! curl -fsS -m 2 "http://127.0.0.1:8080/manifest.json" >/dev/null 2>&1; then
  echo "NOTE: CNCVerse Bridge is not answering on 127.0.0.1:8080." >&2
  echo "      Start it and click 'Start Server' before installing the CNCVerse addon." >&2
fi

while IFS= read -r line || [ -n "$line" ]; do
  line="${line%%#*}"
  line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [ -n "$line" ] || continue
  echo "Opening $line"
  xdg-open "$line" >/dev/null 2>&1 || echo "  (xdg-open failed for $line)" >&2
  sleep 3
done < "$list_file"

cat <<'EOF'

Each opened URL should show Stremio's add-on dialog — click "Install".
For Sports Streams, use the gear button on its add-on card (or the Configure
URL in stremio-addons.txt) if you ever need to change its settings.
EOF

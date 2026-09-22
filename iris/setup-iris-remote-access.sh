#!/usr/bin/env bash
# =============================================================================
#  setup-iris-remote-access.sh — Wake-on-LAN + RDP + SSH for iris
# =============================================================================
#  iris: Arch Linux desktop, 192.168.10.141, RTX 2060, KDE Plasma 6.7.5
#        (Wayland-only). Goal: power it on from outside the house and RDP in.
#
#  WHY THIS IS NOT JUST "ENABLE RDP":
#    1. Nothing running ON iris can start iris. Only WoL can boot a
#       powered-off host.
#    2. iris is Wayland-only and krdp ATTACHES TO A LIVE SESSION. Before
#       login nothing listens on 3389. So "RDP at the SDDM login screen"
#       does not work with this setup.
#
#  This script has TWO parts because they run on different machines:
#
#    PART 1 - ON IRIS (this host)           -> ./setup-iris-remote-access.sh iris
#    PART 2 - ON THE TAILSCALE VM (.100)    -> ./setup-iris-remote-access.sh proxy
#
#  Magic packets are Layer 2 broadcasts and do NOT route over Tailscale,
#  which is why Part 2 must live on a LAN host.
#
#  Usage:
#    ./setup-iris-remote-access.sh iris [--enable-autologin] [--install-krdp]
#    ./setup-iris-remote-access.sh proxy
#    ./setup-iris-remote-access.sh check          # verify current state
# =============================================================================
set -uo pipefail

IFACE="${IFACE:-enp3s0}"
MAC="${MAC:-00:e0:4c:c5:af:11}"
IP="${IP:-192.168.10.141}"
NM_CON="${NM_CON:-Wired connection 1}"
PROXY_HOST="${PROXY_HOST:-192.168.10.100}"
PIHOLE_1="${PIHOLE_1:-192.168.10.151}"
PIHOLE_2="${PIHOLE_2:-192.168.10.20}"

RED=$'\e[31m'; GRN=$'\e[32m'; YEL=$'\e[33m'; BLU=$'\e[34m'; NC=$'\e[0m'
step() { echo; echo "${BLU}══════ $* ══════${NC}"; }
ok()   { echo "${GRN}  ✓ $*${NC}"; }
warn() { echo "${YEL}  ⚠ $*${NC}"; }
err()  { echo "${RED}  ✗ $*${NC}"; }

# =============================================================================
#  PART 1 — ON IRIS
# =============================================================================
part_iris() {
  local autologin=0 install_krdp=0
  for a in "$@"; do
    case "$a" in
      --enable-autologin) autologin=1 ;;
      --install-krdp)     install_krdp=1 ;;
    esac
  done

  echo "Setting up iris ($IP) for remote access."

  # ---- 1. WoL ---------------------------------------------------------------
  step "1. Wake-on-LAN (four layers must agree)"

  local supports wol
  supports=$(sudo -n ethtool "$IFACE" 2>/dev/null | sed -n 's/.*Supports Wake-on:[[:space:]]*//p' | head -1)
  wol=$(sudo -n ethtool "$IFACE" 2>/dev/null | sed -n 's/^[[:space:]]*Wake-on:[[:space:]]*//p' | head -1)

  if [[ -z "$supports" ]]; then
    err "no network interface '$IFACE' - set IFACE=..."
    return 1
  fi
  echo "     Supports Wake-on: $supports     Wake-on: $wol"

  if [[ "$supports" != *g* ]]; then
    err "hardware does not advertise 'g' (magic packet) - cannot continue"
    return 1
  fi
  ok "hardware supports magic packet"

  # THE BLOCKER: r8169 defaults to off; BIOS 'Enabled' does NOT set this.
  if [[ "$wol" != *g* ]]; then
    sudo ethtool -s "$IFACE" wol g
    ok "enabled WoL (was '$wol')"
  else
    ok "WoL already enabled"
  fi

  # persist across reboot + reconnect
  if command -v nmcli >/dev/null && nmcli -t con show "$NM_CON" >/dev/null 2>&1; then
    sudo nmcli con mod "$NM_CON" 802-3-ethernet.wake-on-lan magic
    ok "persisted via NetworkManager ('$NM_CON')"
  else
    warn "NetworkManager connection '$NM_CON' not found - add a systemd unit instead"
  fi

  # ground truth
  if [[ "$(cat /sys/class/net/"$IFACE"/device/power/wakeup 2>/dev/null)" == "enabled" ]]; then
    ok "kernel wakeup source: enabled"
  else
    err "kernel wakeup source is NOT enabled - WoL will not work"
    return 1
  fi

  # ---- 2. DNS sanity --------------------------------------------------------
  step "2. DNS sanity (the .103 smart-plug trap)"
  local cur_dns
  cur_dns=$(nmcli -t -f ipv4.dns con show "$NM_CON" 2>/dev/null)
  echo "     current: $cur_dns"
  if [[ "$cur_dns" == *192.168.10.103* ]]; then
    warn "192.168.10.103 is the Wipro/Tuya SMART PLUG, not a Pi-hole."
    warn "It answers NO DNS queries and will cause resolution stalls."
    sudo nmcli con mod "$NM_CON" ipv4.dns "$PIHOLE_1,$PIHOLE_2"
    sudo nmcli con up "$NM_CON"
    ok "repointed to $PIHOLE_1,$PIHOLE_2"
  else
    ok "no smart-plug DNS entry"
  fi

  # ---- 3. sshd --------------------------------------------------------------
  step "3. sshd (needed to reach iris after it wakes)"
  if ! pacman -Q openssh >/dev/null 2>&1; then
    sudo pacman -S --needed --noconfirm openssh || { err "install failed"; return 1; }
  fi
  sudo systemctl enable --now sshd >/dev/null 2>&1
  if systemctl is-active --quiet sshd; then
    ok "sshd active, listening on :22"
  else
    err "sshd not active"
  fi

  # ---- 4. krdp --------------------------------------------------------------
  step "4. krdp (RDP server)"
  if [[ "$install_krdp" == 1 ]] && ! pacman -Q krdp >/dev/null 2>&1; then
    sudo pacman -S --needed --noconfirm krdp || warn "krdp install failed"
  fi
  if pacman -Q krdp >/dev/null 2>&1; then
    ok "krdp installed: $(pacman -Q krdp | awk '{print $2}')"
    # session-scoped: starts WITH the Plasma session
    systemctl --user enable --now app-org.kde.krdpserver.service >/dev/null 2>&1
    if systemctl --user is-active --quiet app-org.kde.krdpserver.service; then
      ok "krdpserver active"
      ss -tlnp 2>/dev/null | grep -q ':3389' \
        && ok "listening on :3389" \
        || warn "unit active but nothing on :3389 yet"
    else
      warn "krdpserver not active (it only runs inside a live Plasma session)"
    fi
    echo
    warn "krdp needs its OWN username/password - it does NOT use your account password."
    warn "Set them in:  System Settings -> Remote Desktop"
    echo "     then:  systemctl --user restart app-org.kde.krdpserver.service"
  else
    warn "krdp not installed - re-run with --install-krdp"
  fi

  # ---- 5. autologin ---------------------------------------------------------
  step "5. Autologin (required for UNATTENDED access)"
  if [[ "$autologin" == 1 ]]; then
    sudo mkdir -p /etc/sddm.conf.d
    sudo tee /etc/sddm.conf.d/10-autologin-utkarsh.conf >/dev/null <<'CONF'
[Autologin]
User=utkarsh
Session=plasma.desktop
Relogin=true
CONF
    ok "autologin enabled (iris will boot to an unlocked desktop)"
    warn "TRADE-OFF: anyone with tailnet access can reach an unlocked desktop."
    warn "Apply with:  sudo systemctl restart sddm"
  else
    warn "skipped. Without it, iris stops at SDDM and NOTHING listens on 3389."
    warn "Enable later with:  $0 iris --enable-autologin"
  fi

  step "Done (iris)"
  cat <<EOF
  What still needs a HUMAN and happens while physically present:

    T1  Clean shutdown + wake
          sudo systemctl poweroff
          # then from the tailscale VM:  ./wake-iris-test.sh

    T2  Session start over SSH      <-- MOST LIKELY TO BREAK
          ssh utkarsh@$IP
          sudo systemctl restart sddm
          # Does the desktop appear on the physical monitor?

    T3  Cold wake after a power cut  (may simply not be supported)

  Config reads are NOT proof. Run T1-T3 before relying on any of this.
EOF
}

# =============================================================================
#  PART 2 — ON THE TAILSCALE VM (.100)
# =============================================================================
part_proxy() {
  echo "Setting up the wake sender on $PROXY_HOST (must be a LAN host)."

  step "1. Verify this is the right place"
  if ! ping -c1 -W2 "$PROXY_HOST" >/dev/null 2>&1 && [[ "$(hostname -I)" != *"$PROXY_HOST"* ]]; then
    warn "$PROXY_HOST does not answer - are you on the LAN?"
  fi
  ok "host: $(hostname)"

  step "2. Install wake-iris"
  local src
  src="$(dirname "$(readlink -f "$0")")/wake-iris.py"
  if [[ -f "$src" ]]; then
    sudo install -m 0755 "$src" /usr/local/bin/wake-iris
  else
    err "cannot find wake-iris.py next to this script"
    return 1
  fi
  ok "/usr/local/bin/wake-iris"

  step "3. Install wake-iris-test.sh"
  src="$(dirname "$(readlink -f "$0")")/wake-iris-test.sh"
  [[ -f "$src" ]] && sudo install -m 0755 "$src" /usr/local/bin/wake-iris-test.sh \
                  && ok "/usr/local/bin/wake-iris-test.sh"

  step "4. Dependencies"
  command -v nc >/dev/null || { sudo apt-get install -y netcat-openbsd; }
  command -v nc >/dev/null && ok "nc present" || warn "nc missing (test script uses it)"

  step "5. Tailscale subnet router"
  if command -v tailscale >/dev/null; then
    ok "tailscale: $(tailscale ip -4 2>/dev/null | head -1)"
    if tailscale debug prefs 2>/dev/null | grep -q '192.168.10.0/24'; then
      ok "advertising 192.168.10.0/24"
      warn "REMINDER: the route must be APPROVED in the Tailscale admin console."
    else
      warn "not advertising 192.168.10.0/24 - run: tailscale up --advertise-routes=192.168.10.0/24"
    fi
  else
    warn "tailscale not found on this host"
  fi

  step "Done (proxy)"
  cat <<EOF
  Wake iris from anywhere on the tailnet:

    ssh $PROXY_HOST '/usr/local/bin/wake-iris'
    ssh $PROXY_HOST '/usr/local/bin/wake-iris-test.sh'    # with diagnostics

  Then:  ssh utkarsh@$IP
         sudo systemctl restart sddm
         RDP -> $IP:3389
EOF
}

# =============================================================================
#  CHECK — read-only state dump
# =============================================================================
part_check() {
  step "iris remote-access state"
  echo "host: $(hostname)"
  echo
  echo "--- WoL ---"
  if [[ -e /sys/class/net/$IFACE ]]; then
    # NOTE: ethtool needs root. If sudo has no cached credential (non-TTY), this
    # returns nothing - so warn instead of silently printing blanks.
    local et_out
    et_out=$(sudo -n ethtool "$IFACE" 2>/dev/null)
    if [[ -z "$et_out" ]]; then
      warn "could not run ethtool (needs root / no TTY). Run with sudo:"
      warn "  sudo $0 check"
      echo "  sysfs wakeup:     $(cat /sys/class/net/"$IFACE"/device/power/wakeup 2>/dev/null)  <- ground truth"
    else
      echo "  Supports Wake-on: $(sed -n 's/.*Supports Wake-on:[[:space:]]*//p' <<<"$et_out" | head -1)"
      echo "  Wake-on:          $(sed -n 's/^[[:space:]]*Wake-on:[[:space:]]*//p' <<<"$et_out" | head -1)"
      echo "  sysfs wakeup:     $(cat /sys/class/net/"$IFACE"/device/power/wakeup 2>/dev/null)"
      echo "  (want: Supports contains 'g', Wake-on 'g', sysfs 'enabled')"
    fi
  else
    echo "  (interface $IFACE not present on this host)"
  fi
  echo
  echo "--- IP / DNS ---"
  ip -br addr show "$IFACE" 2>/dev/null
  cat /etc/resolv.conf 2>/dev/null | grep nameserver
  echo
  echo "--- sshd ---"
  echo "  $(systemctl is-enabled sshd 2>/dev/null) / $(systemctl is-active sshd 2>/dev/null)"
  ss -tlnp 2>/dev/null | grep ':22 ' | head -2
  echo
  echo "--- krdp ---"
  echo "  $(systemctl --user is-enabled app-org.kde.krdpserver.service 2>/dev/null) / $(systemctl --user is-active app-org.kde.krdpserver.service 2>/dev/null)"
  ss -tlnp 2>/dev/null | grep ':3389' || echo "  nothing on :3389"
  echo
  echo "--- session (SSH sessions have NO seat -> cannot start Wayland) ---"
  loginctl list-sessions --no-legend 2>/dev/null
}

# =============================================================================
case "${1:-}" in
  iris)  shift; part_iris "$@" ;;
  proxy) shift; part_proxy ;;
  check) part_check ;;
  *)
    cat <<EOF
Usage:
  $0 iris [--enable-autologin] [--install-krdp]   # run ON iris
  $0 proxy                                        # run ON the tailscale VM (.100)
  $0 check                                        # read-only state dump

Environment overrides:
  IFACE=$IFACE  MAC=$MAC  IP=$IP  NM_CON="$NM_CON"  PROXY_HOST=$PROXY_HOST
EOF
    ;;
esac

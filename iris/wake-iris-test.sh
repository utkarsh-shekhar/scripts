#!/usr/bin/env bash
# =============================================================================
#  wake-iris-test.sh — end-to-end Wake-on-LAN test for iris
# =============================================================================
#  Run this ON THE TAILSCALE VM (.100), which is on the LAN and can
#  therefore emit a Layer 2 broadcast. Magic packets do NOT route over
#  Tailscale, so this cannot be run from a tailnet client directly.
#
#  iris (192.168.10.141) must be POWERED OFF, not merely suspended.
#
#  Usage:
#    ./wake-iris-test.sh
#
#  Exits 0 on success (iris woke and SSH is reachable), non-zero otherwise.
# =============================================================================
set -uo pipefail

MAC="00:e0:4c:c5:af:11"
IP="192.168.10.141"
SENDER="${SENDER:-/usr/local/bin/wake-iris}"
BOOT_TIMEOUT=90          # iterations (x2s = 180s)
SSH_TIMEOUT=30           # iterations (x3s = 90s)

echo "=== iris Wake-on-LAN test ==="
date

# ---------------------------------------------------------------- pre-flight --
echo
echo "--- [1/4] pre-flight ---"
if ping -c1 -W1 "$IP" >/dev/null 2>&1; then
  echo "WARNING: $IP answers ping - iris looks ALREADY ON."
  echo "         Power it fully off before testing."
  read -rp "Continue anyway? [y/N] " r
  [[ "${r,,}" == "y" ]] || exit 1
else
  echo "OK: $IP is not responding (expected while off)."
fi

if [[ ! -x "$SENDER" ]]; then
  echo "ERROR: sender not found/executable: $SENDER" >&2
  exit 3
fi

# ------------------------------------------------------------------- send ----
echo
echo "--- [2/4] sending magic packets ---"
for i in 1 2 3; do
  "$SENDER" --count 1 >/dev/null && echo "  packet $i sent"
  sleep 1
done

# ------------------------------------------------------------------- wait ----
echo
echo "--- [3/4] waiting for iris to boot (up to $((BOOT_TIMEOUT * 2))s) ---"
UP=0
for t in $(seq 1 "$BOOT_TIMEOUT"); do
  if ping -c1 -W1 "$IP" >/dev/null 2>&1; then
    echo "  $IP RESPONDED after ~$((t * 2))s"
    UP=1
    break
  fi
  sleep 2
  (( t % 10 == 0 )) && echo "  ... ~$((t * 2))s elapsed"
done

# ------------------------------------------------------------------- ssh -----
echo
echo "--- [4/4] verify SSH ---"
if [[ "$UP" == 1 ]]; then
  for t in $(seq 1 "$SSH_TIMEOUT"); do
    if nc -z -w2 "$IP" 22 2>/dev/null; then
      echo "  SSH port 22 OPEN after ~$((t * 3))s more."
      echo
      echo "=== SUCCESS: iris woke and SSH is reachable ==="
      echo
      echo "Next steps:"
      echo "  ssh utkarsh@$IP                 # password auth"
      echo "  sudo systemctl restart sddm     # start the desktop (then log in)"
      echo "  # RDP: 192.168.10.141:3389  (needs a live Plasma session)"
      echo "  # See ~/iris-wake/RECOVER-IRIS.md for the full runbook"
      exit 0
    fi
    sleep 3
  done
  echo "  ICMP up but port 22 still closed - sshd may be starting. Retry shortly."
  exit 2
else
  echo
  echo "=== FAILURE: iris did not respond within $((BOOT_TIMEOUT * 2))s ==="
  echo
  echo "Checklist - in the order these actually fail:"
  echo "  1. Was it a CLEAN poweroff? WoL needs standby power. A wall-switch/"
  echo "     PSU cut removes it and WoL cannot work."
  echo "  2. OS WoL bit. Confirm while ON:  ethtool enp3s0 | grep Wake-on  -> 'g'"
  echo "     'd' means disabled. Also: cat /sys/class/net/enp3s0/device/power/wakeup"
  echo "     must be 'enabled'. BIOS alone is NOT enough (r8169 defaults to off)."
  echo "  3. Link speed is downshifted to 100Mb/s ('check cabling!' in dmesg)."
  echo "     A marginal cable is a plausible cause - try replacing it."
  echo "  4. Link LED on iris's NIC should stay LIT while powered off."
  echo "     Dark LED = no standby power = WoL impossible."
  echo "  5. BIOS: 'Wake on LAN' / 'Power On By PCI-E' enabled."
  echo
  echo "See docs/IRIS-REMOTE-ACCESS.md (homelab repo) for the full design."
  exit 1
fi

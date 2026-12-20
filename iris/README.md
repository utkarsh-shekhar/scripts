# iris — Wake-on-LAN + RDP over Tailscale

Turn **iris** (`192.168.10.141`, Arch Linux, KDE Plasma 6.7.5/Wayland, RTX 2060) on from
outside the house and RDP into its desktop.

> Other iris setup: **streaming stack** (CNCVerse Bridge + Stremio add-ons) —
> [`streaming/README.md`](streaming/README.md).

Full design notes, evidence, and gotchas live in the homelab repo:
**`docs/IRIS-REMOTE-ACCESS.md`**.

---

## The shape of the problem

Two independent things must work, and neither is about RDP itself:

1. **Power.** Nothing running *on* iris can start iris. Only **Wake-on-LAN** boots a
   powered-off host.
2. **A graphical session.** iris is **Wayland-only**. KDE's `krdp` **attaches to a live
   session** — it is not a daemon that can serve a login screen. Before login, **nothing
   listens on 3389**.

### Magic packets do not route over Tailscale

WoL packets are **Layer 2 broadcasts** (`ff:ff:ff:ff:ff:ff`). Tailscale carries IP
unicast, not broadcast frames. A subnet router gets you to *IP addresses*, not to a
broadcast domain.

```
phone ─tailnet─> 192.168.10.255   ✗  broadcast dies at the tailnet edge

phone ─tailnet─> ssh 192.168.10.100 ─> wake-iris ─broadcast─> iris   ✓
```

So the **wake must be sent from a host on the LAN** — the Tailscale VM (`.100`).

```
tailnet client
 └─ 192.168.10.100  (tailscale VM, always on, subnet router)
      └─ broadcast ─> iris 192.168.10.141  ← WAKES
           └─ ssh utkarsh@192.168.10.141
                └─ sudo systemctl restart sddm      (greeter on the monitor)
                     └─ Plasma session on seat0
                          └─ krdpserver :3389 ──> RDP
```

---

## Two parts — two different machines

```bash
# PART 1 — ON IRIS
./setup-iris-remote-access.sh iris [--enable-autologin] [--install-krdp]

# PART 2 — ON THE TAILSCALE VM (192.168.10.100)
./setup-iris-remote-access.sh proxy

# read-only state dump (run with sudo for full WoL detail)
sudo ./setup-iris-remote-access.sh check
```

Part 2 must run on a LAN host. That is not a preference; it is the broadcast constraint.

---

## Files

| File | Runs on | Purpose |
|---|---|---|
| `setup-iris-remote-access.sh` | both | `iris` / `proxy` / `check` modes |
| `wake-iris.py` | LAN host | send the magic packet |
| `wake-iris-test.sh` | LAN host | end-to-end wake test + diagnostics |

Environment overrides: `IFACE` `MAC` `IP` `NM_CON` `PROXY_HOST`.

---

## The trap that costs the most time: BIOS "Enabled" is not enough

WoL needs **four independent layers**. This box had all of them correct *except one*, and
looked broken:

```
BIOS "Wake on LAN: Enabled"       ← necessary, NOT sufficient
NIC hardware        Supports Wake-on: pumbg      ← was already fine
OS WoL bit          Wake-on: d                   ← THE BLOCKER
Kernel wakeup src   power/wakeup = disabled      ← follows the line above
```

The `r8169` driver defaults to **off**, and nothing enables it automatically. Fix:

```bash
sudo ethtool -s enp3s0 wol g
cat /sys/class/net/enp3s0/device/power/wakeup   # must say: enabled
sudo nmcli con mod "Wired connection 1" 802-3-ethernet.wake-on-lan magic   # persist
```

**`power/wakeup` is the ground truth.** BIOS settings and `ethtool` output can both look
right while this file says `disabled`.

---

## Why you cannot just "start Wayland over SSH"

An SSH login gets **no seat and no DRM device**. Verified on iris:

```
$ loginctl list-sessions
1 1000 utkarsh -      690  manager -    no -     ← SSH: class manager, NO seat
3 1000 utkarsh seat0 1226 user    tty1 no -     ← the real desktop session

$ loginctl show-session 1 -p Type -p Seat
Type=unspecified      ← not "wayland"
Seat=                 ← empty
```

`kwin_wayland` opens `/dev/dri/card*` directly and needs `seat0`. Launched from a seatless
SSH session it fails or makes a headless session that never reaches the display — and so
nothing krdp can export.

**Instead, let the display manager create the session:**

```bash
sudo systemctl restart sddm
```

SDDM owns `seat0`/`tty1` and is designed to allocate the seat and DRM device.

> `restart sddm` restarts the **greeter** — it does **not** log you in. Unattended access
> needs **autologin**. That is why `--enable-autologin` exists, and why it is off by default:
> iris would sit at an **unlocked desktop** reachable by anyone on the tailnet.

---

## Runbook (when you are away)

```bash
# 1. wake it (from the tailnet; sent by the LAN host)
ssh ubuntu@192.168.10.100 '/usr/local/bin/wake-iris-test.sh'

# 2. get a shell
ssh utkarsh@192.168.10.141              # password auth

# 3. start the desktop
sudo systemctl restart sddm

# 4. RDP
#    192.168.10.141:3389
#    creds from: System Settings -> Remote Desktop
```

On `.100` there is also `~/iris-wake/RECOVER-IRIS.md` — the same runbook, readable with
`ssh ubuntu@192.168.10.100 'cat ~/iris-wake/RECOVER-IRIS.md'`.

---

## Tests that actually prove it

**Config reads are not evidence.** Run these while physically present.

| Test | What it proves |
|---|---|
| **T1** clean `systemctl poweroff` → wake | NIC keeps WoL state through clean shutdown |
| **T2** `ssh` in → `sudo systemctl restart sddm` | **Session start works — most likely to break** |
| **T3** poweroff + PSU off ~15s → wake | Cold wake. **May simply not be supported.** |
| **T4** from mobile data, Tailscale on | The actual use case |

T2 and T3 are **not yet verified on iris**. T3 in particular may fail permanently: the
RTL8168h may not support wake-from-power-loss.

```bash
sudo systemctl poweroff
ssh ubuntu@192.168.10.100 '/usr/local/bin/wake-iris-test.sh'
```

---

## Gotchas

- **`Wake-on: d` means off.** BIOS alone does nothing. `power/wakeup` is the ground truth.
- **Never route magic packets over Tailscale.** Send from a LAN host.
- **Target the MAC, not the IP.** `.141` is static today (`ipv4.method=manual`), but
  broadcast-by-MAC is the robust form: `00:e0:4c:c5:af:11`.
- **Do not confuse the two machines.** `wake-proxmox.py` targets the Proxmox host
  (`80:e8:2c:16:50:c1`, `.6`). iris is `00:e0:4c:c5:af:11` (`.141`).
- **iris's DNS once pointed at a smart plug.** The NM profile had `192.168.10.103` as a
  secondary — that address is the **Wipro/Tuya smart plug**, verified to answer no DNS.
  Correct pair is `.151` + `.20` (both real Pi-holes). The setup script fixes this.
- **Link is downshifted to 100 Mb/s** (`check cabling!` in dmesg). A marginal cable is a
  plausible cause of S5 WoL misbehaviour — replace it before blaming config.
- **`SystemUserEnabled=true` in `~/.config/krdpserverrc` is inert** — no system-side krdp
  unit exists on this install. Do not expect RDP at the SDDM login screen.
- **krdp credentials are separate from your login password.** Set them in
  System Settings → Remote Desktop.
- **Tailscale route approval is server-side.** The VM advertises `192.168.10.0/24`, but it
  must be **approved in the admin console** and accepted by the client, or RDP will hang.
- **The Tailscale auth key expires ~2026-11-27**, and the expiry reminder script runs *on
  iris* — so it will not fire if iris is off. Keep it on a calendar.

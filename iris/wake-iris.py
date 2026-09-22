#!/usr/bin/env python3
"""Send a Wake-on-LAN magic packet to iris.

Target: enp3s0 / 00:e0:4c:c5:af:11  (192.168.10.141)

======================================================================
WHY THIS MUST RUN ON A LAN HOST
======================================================================
Magic packets are Layer 2 broadcasts (ff:ff:ff:ff:ff:ff). Tailscale
forwards IP unicast - it does NOT carry broadcast frames. A subnet
router gets you to IP addresses, not to a broadcast domain.

So sending this from a tailnet client to 192.168.10.255 does nothing.
Run it on the tailscale VM (192.168.10.100), which is on the LAN:

    phone --tailnet--> ssh ubuntu@192.168.10.100 --> this script
                                                        |
                                                        v
                                        broadcast 192.168.10.255 --> iris

In practice, reach .100 over the tailnet and run /usr/local/bin/wake-iris there.

======================================================================
PREREQUISITES ON THE TARGET (all of these, not just the BIOS)
======================================================================
WoL needs FOUR layers to agree. BIOS "Enabled" alone is not enough -
that omission is the classic reason a correctly-configured machine
refuses to wake:

    1. BIOS: "Wake on LAN" / "Power On By PCI-E" = Enabled
    2. NIC hardware:  ethtool <if> | grep 'Supports Wake-on'   -> contains g
    3. OS WoL bit:    ethtool <if> | grep 'Wake-on'            -> g   (NOT d)
    4. Kernel source: cat /sys/class/net/<if>/device/power/wakeup -> enabled

The r8169 driver defaults to OFF (Wake-on: d) and nothing enables it
automatically. Fix + persist:

    sudo ethtool -s enp3s0 wol g
    sudo nmcli con mod "Wired connection 1" 802-3-ethernet.wake-on-lan magic

It must be a CLEAN shutdown. A power cut removes standby power and WoL
cannot work - wake-from-power-loss is a separate, unproven case here.

======================================================================
SEE ALSO
======================================================================
* docs/IRIS-REMOTE-ACCESS.md  (homelab repo) - full remote-access design
* wake-iris-test.sh          - end-to-end wake verification
* scripts repo -> iris/      - setup scripts for all of the above
"""
import argparse
import socket
import sys

DEFAULT_MAC = "00:e0:4c:c5:af:11"
DEFAULT_BROADCAST = "192.168.10.255"
PORTS = (9, 7)


def magic_packet(mac: str) -> bytes:
    """6x 0xFF followed by the target MAC repeated 16 times (102 bytes)."""
    cleaned = mac.replace(":", "").replace("-", "").replace(".", "")
    if len(cleaned) != 12:
        raise ValueError(f"invalid MAC address: {mac!r}")
    try:
        hw = bytes.fromhex(cleaned)
    except ValueError as exc:
        raise ValueError(f"invalid MAC address: {mac!r}") from exc
    return b"\xff" * 6 + hw * 16


def send(mac: str, broadcast: str, port: int) -> None:
    pkt = magic_packet(mac)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.sendto(pkt, (broadcast, port))


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Wake iris (192.168.10.141) via Wake-on-LAN.",
        epilog="Must run on a LAN host - magic packets do not route over Tailscale.",
    )
    ap.add_argument("--mac", default=DEFAULT_MAC,
                    help=f"target MAC (default {DEFAULT_MAC})")
    ap.add_argument("--broadcast", default=DEFAULT_BROADCAST,
                    help=f"broadcast address (default {DEFAULT_BROADCAST})")
    ap.add_argument("--count", type=int, default=3,
                    help="packets to send (default 3)")
    args = ap.parse_args()

    try:
        for i in range(args.count):
            for port in PORTS:
                send(args.mac, args.broadcast, port)
            print(f"  sent magic packet {i + 1}/{args.count} "
                  f"-> {args.mac} via {args.broadcast}")
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    except OSError as exc:
        print(f"error sending: {exc}", file=sys.stderr)
        return 1

    print("\nMagic packets sent. iris takes ~30-90s to boot.")
    print("Verify with:  ping -c1 192.168.10.141 && echo UP")
    print("Full check:   /usr/local/bin/wake-iris-test.sh")
    return 0


if __name__ == "__main__":
    sys.exit(main())

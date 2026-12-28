# Mullvad VPN on Qubes OS (WireGuard setup script)

One script that sets up a [Mullvad](https://mullvad.net) WireGuard VPN qube on Qubes OS.
You download the config files, run it in dom0, and click the qubes that should use the VPN.

![Window for choosing qubes](screenshot.png)

**Status:** new, tested on one laptop. It may work on Qubes OS 4.2, but nobody has tried yet.
Reports are welcome in the issues.

| Tested with | |
|---|---|
| Qubes OS | 4.3.2 |
| Template | fedora-45-minimal |

## What it does

- Installs `fedora-45-minimal`, clones it and adds the few packages it needs.
- Creates `sys-mullvad` (400 MB of RAM, up to 800 MB) and starts it on boot.
- Uses up to 5 servers. If one stops answering, it moves on to the next.
- Lets `sys-mullvad` reach only those servers, enforced by `sys-firewall`.
- Kill switch: traffic from your qubes leaves through the tunnel or not at all. IPv6 is blocked.
- Sends DNS to Mullvad.
- Never lists offline qubes, and leaves qubes behind Whonix on Tor.
- Can put `sys-whonix` behind the VPN, which hides Tor from your internet provider.

It only touches qubes it created and the net qube of the ones you pick.

## Setup

You need a Mullvad account with time on it.

**1. Get the configs.** In a disposable, open Mullvad's
[WireGuard configuration generator](https://mullvad.net/en/account/wireguard-config), choose Linux,
generate one key and download a few servers. If you get a zip, unpack it. The `.conf` files must be
directly in `~/Downloads`, not in a subfolder. Keep the disposable open.

If you downloaded more than 5, only the 5 newest are used. To pick them yourself, run `touch` on the
ones you want:

```
cd ~/Downloads && touch ch-zrh-wg-001.conf se-sto-wg-001.conf
```

**2. Copy the script to dom0.** Download `mullvad.sh` in any qube, then in dom0:

```
qvm-run -p QUBE 'cat ~/Downloads/mullvad.sh' > mullvad.sh
```

Check that it arrived intact:

```
sha256sum mullvad.sh
```

The result should be:

```
d8236429209ea3a9a255acc5c355d1aa9ce0454d8c44a62b8b997e431ce0c4bc
```

**3. Read it.** Anything you run in dom0 has full control of your computer, so don't take my word for it:

```
less mullvad.sh
```

**4. Run it** with the name of the disposable:

```
bash mullvad.sh disp1234
```

The first run downloads a template, which takes a while. When it says `Connected to Mullvad.`,
click the qubes you want and press **Next**.

**5. Check it.** Open <https://mullvad.net/check> in one of those qubes. Then close the disposable,
which deletes the configs and your private key.

## Everyday use

| In dom0 | |
|---|---|
| `bash mullvad.sh --switch` | choose more qubes |
| `bash mullvad.sh disp1234` | replace the servers with new config files |
| `qvm-prefs QUBE netvm sys-firewall` | take a qube off the VPN |

To use the VPN for new disposables too, pick your disposable template (usually `default-dvm`).

Settings go in front of the command, for example `BASE=fedora-44-minimal bash mullvad.sh disp1234`:

| | Default | |
|---|---|---|
| `VPN` | `sys-mullvad` | name of the VPN qube |
| `UPLINK` | `sys-firewall` | its net qube |
| `BASE` | `fedora-45-minimal` | template to install and clone |
| `TEMPLATE` | | your own template, used as is |

## Good to know

- Qube Manager says the firewall of `sys-mullvad` "has been modified manually". That is expected.
  Don't edit it there.
- Don't use the same key in two VPN qubes at once, they will keep disconnecting each other.
- With `sys-whonix` behind the VPN, your provider no longer sees Tor, but Mullvad does. It does not make
  you more anonymous to websites, and Tor stops when the VPN is down.
- A failed connection prints diagnostics. They contain no keys, but do contain server addresses.

## Uninstall

Move your qubes back first, then in dom0:

```
qvm-shutdown --wait sys-mullvad
qvm-remove sys-mullvad
qvm-remove fedora-45-mullvad
qvm-template remove fedora-45-minimal
```

Skip the last line if you use that template for something else.

## Credits

- [Mullvad's WireGuard on Qubes OS guide](https://mullvad.net/en/help/wireguard-on-qubes-os), the starting point.
- [Wireguard VPN setup (4.2 and 4.3)](https://forum.qubes-os.org/t/wireguard-vpn-setup-4-2-and-4-3/19141)
  on the Qubes forum: importing configs with NetworkManager, the endpoint firewall and the MSS fix.
- [renehoj/qubes-vpn](https://github.com/renehoj/qubes-vpn): keeping the kill switch in its own nftables
  table. It is a full VPN manager, so look there if you need OpenVPN or several VPN qubes.

Not affiliated with Mullvad or the Qubes OS Project.

## License

[GPL-2.0-or-later](LICENSE)

## Donate

If this saved you some time:

**Monero (XMR)**

```
85zgs6w8CTQiGDUdXXZM5QHx9ixty6R15K9rXBMKUrLq2cY3YRAc614YVYALTi8872ajGkhYNwwqJWaSUUZGZ9d3BRV6CqL
```

<img src="donate-xmr.png" width="220" alt="Monero QR code">

**Bitcoin (BTC)**

```
bc1qfrw92jgwdxllnq86cxzdcu37nznvxne7nqsclm
```

<img src="donate-btc.png" width="220" alt="Bitcoin QR code">

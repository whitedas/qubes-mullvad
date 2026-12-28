#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# mullvad.sh - Mullvad WireGuard qube for Qubes OS 4.3. Run in dom0.
#
#   bash mullvad.sh [QUBE]      set up sys-mullvad, or replace its servers, using
#                               the newest .conf files (max 5) from QUBE:~/Downloads
#   bash mullvad.sh --switch    only choose which qubes use the VPN
#
# If a server stops answering, sys-mullvad moves on to the next one.
#
# Environment: VPN, UPLINK, BASE (minimal template to clone), TEMPLATE (use as is)

set -u

VPN=${VPN:-sys-mullvad}
UPLINK=${UPLINK:-sys-firewall}
BASE=${BASE:-fedora-45-minimal}
CLONE=${BASE%-minimal}-mullvad
TEMPLATE=${TEMPLATE:-$CLONE}
PACKAGES="qubes-core-agent-networking qubes-core-agent-network-manager iputils curl nftables"
MAX_SERVERS=5

die() { echo "error: $*" >&2; exit 1; }
exists() { qvm-check -q "$1" 2>/dev/null; }
has_tag() { qvm-tags "$1" list "$2" >/dev/null 2>&1; }

# qvm-run sends the command and our stdin down the same pipe. A multi-line command
# would have its tail eaten by the first "cat", so %q squeezes it into one line.
in_vpn() { qvm-run -q -p -u root "$VPN" "bash -c $(printf '%q' "$1")"; }

is_tor() { [[ $1 == *whonix* ]] || has_tag "$1" anon-gateway; }

# Click-to-select window. Prints the chosen numbers, fails if there is no GTK or display.
pick_window() {
    python3 - "$VPN" "$@" 2>/dev/null <<'EOF'
import sys
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk

if not Gtk.init_check([])[0]:
    sys.exit(1)

vpn, labels = sys.argv[1], sys.argv[2:]
chosen = []

win = Gtk.Window(title="Mullvad", default_width=520, default_height=480, border_width=12)
win.set_position(Gtk.WindowPosition.CENTER)
win.connect("destroy", Gtk.main_quit)
page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
win.add(page)
page.pack_start(Gtk.Label(label=f"Click the qubes that should use {vpn}", xalign=0), False, False, 0)

def highlight(button):
    style = button.get_style_context()
    (style.add_class if button.get_active() else style.remove_class)("suggested-action")

rows = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
buttons = []
for text in labels:
    button = Gtk.ToggleButton(label=text)
    button.get_child().set_xalign(0)
    button.connect("toggled", highlight)
    rows.pack_start(button, False, False, 0)
    buttons.append(button)
scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER)
scroll.add(rows)
page.pack_start(scroll, True, True, 0)

def select_all(_):
    state = not all(b.get_active() for b in buttons)
    for b in buttons:
        b.set_active(state)

def finish(_):
    chosen.extend(str(n) for n, b in enumerate(buttons, 1) if b.get_active())
    win.destroy()

bar = Gtk.Box(spacing=8)
for text, action, pack in (("Select all", select_all, bar.pack_start),
                           ("Next", finish, bar.pack_end),
                           ("Cancel", lambda _: win.destroy(), bar.pack_end)):
    button = Gtk.Button(label=text)
    button.connect("clicked", action)
    pack(button, False, False, 0)
page.pack_start(bar, False, False, 0)

win.show_all()
Gtk.main()
print(*chosen)
EOF
}

switch_qubes() {
    local names=() nets=() labels=() tor=() picked=() name class net provides note i answer

    while IFS='|' read -r name class net provides; do
        [[ $class == AppVM || $class == StandaloneVM ]] || continue
        [[ $net != - && $net != "$VPN" ]] || continue
        note=
        if [ "$provides" = True ]; then
            # The only gateway worth moving: you -> VPN -> Tor
            is_tor "$name" </dev/null || continue
            note=" - hides Tor from your internet provider (ISP)"
        elif is_tor "$net" </dev/null; then
            tor+=("$name")
            continue
        fi
        names+=("$name")
        nets+=("$net")
        labels+=("$name ($net)$note")
    done < <(qvm-ls --raw-data -O name,class,netvm,provides_network)

    [ ${#tor[@]} -eq 0 ] || echo "Left on Tor: ${tor[*]}"
    [ ${#names[@]} -gt 0 ] || { echo "No other qubes to switch."; return; }

    if ! answer=$(pick_window "${labels[@]}"); then
        echo "Qubes not using $VPN:"
        for i in "${!labels[@]}"; do
            printf '%4d) %s\n' $((i + 1)) "${labels[i]}"
        done
        read -r -p "Switch which ones? Numbers, \"all\", or Enter for none: " answer
        answer=${answer//,/ }
    fi

    if [ "$answer" = all ]; then
        picked=("${!names[@]}")
    else
        for i in $answer; do
            if [[ $i =~ ^[1-9][0-9]{0,3}$ ]] && [ "$i" -le ${#names[@]} ]; then
                picked+=($((i - 1)))
            else
                echo "  skipping \"$i\": not on the list"
            fi
        done
    fi

    [ ${#picked[@]} -gt 0 ] || echo "Nothing switched."
    for i in ${picked[@]+"${picked[@]}"}; do
        qvm-prefs "${names[i]}" netvm "$VPN" &&
            echo "  ${names[i]}: done (undo: qvm-prefs ${names[i]} netvm ${nets[i]})"
    done
}

# The files come from another qube, so only pass on values that look exactly right.
read_configs() {
    local n conf key peer addr dns endpoint
    local ip='([0-9]{1,3}\.){3}[0-9]{1,3}' wgkey='^[A-Za-z0-9+/]{43}=$'
    get() { sed -n "s/^$1=//p" <<<"$conf" | head -n 1 | cut -d, -f1; }

    for ((n = 1; n <= MAX_SERVERS; n++)); do
        conf=$(qvm-run -q -p "$SOURCE" \
            "f=\$(ls -t ~/Downloads/*.conf | sed -n ${n}p); [ -n \"\$f\" ] && head -c 4096 -- \"\$f\"" \
            </dev/null 2>/dev/null | tr -d ' \r\0')
        [ -n "$conf" ] || break

        key=$(get PrivateKey) peer=$(get PublicKey) addr=$(get Address)
        dns=$(get DNS) endpoint=$(get Endpoint)
        if ! [[ $key =~ $wgkey && $peer =~ $wgkey && $addr =~ ^$ip/32$ &&
                $dns =~ ^$ip$ && $endpoint =~ ^$ip:[0-9]{1,5}$ ]]; then
            echo "  skipping file $n: not a Mullvad IPv4 config"
            continue
        fi
        [[ " ${ENDPOINTS[*]-} " != *" $endpoint "* ]] || continue

        DNS=${DNS:-$dns}
        ENDPOINTS+=("$endpoint")
        CONFIGS+=("[Interface]
PrivateKey = $key
Address = $addr
DNS = $DNS

[Peer]
PublicKey = $peer
AllowedIPs = 0.0.0.0/0
Endpoint = $endpoint
PersistentKeepalive = 25")
    done
}

prepare_template() {
    if [ "$TEMPLATE" != "$CLONE" ]; then
        exists "$TEMPLATE" || die "no such template: $TEMPLATE"
        return
    fi
    if ! exists "$CLONE"; then
        if ! exists "$BASE"; then
            qvm-template install "$BASE"
            exists "$BASE" || die "could not install $BASE, try BASE=fedora-44-minimal"
        fi
        qvm-clone "$BASE" "$CLONE" || die "could not clone $BASE"
    fi
    if ! has_tag "$CLONE" mullvad-ready; then
        qvm-run -p -u root "$CLONE" "dnf install -y $PACKAGES" </dev/null ||
            die "package install failed in $CLONE, run the script again to retry"
        qvm-shutdown --wait "$CLONE" || die "could not shut down $CLONE"
        qvm-tags "$CLONE" add mullvad-ready
    fi
}

create_vpn_qube() {
    qvm-create -l green -t "$TEMPLATE" --property netvm="$UPLINK" \
        --property provides_network=True --property memory=400 --property maxmem=800 \
        "$VPN" || die "could not create $VPN"
    qvm-tags "$VPN" add mullvad-setup
    qvm-service "$VPN" network-manager on
    qvm-prefs "$VPN" autostart True
}

# Enforced by $UPLINK: the VPN qube itself can only reach the chosen servers.
set_firewall() {
    local e count=${#ENDPOINTS[@]}
    for e in "${ENDPOINTS[@]}"; do
        qvm-firewall "$VPN" add --before 0 accept \
            dsthost="${e%:*}/32" proto=udp dstports="${e#*:}" || die "could not add firewall rule"
    done
    while [ "$(qvm-firewall --raw "$VPN" list | wc -l)" -gt "$count" ]; do
        qvm-firewall "$VPN" del --rule-no "$count" || die "could not remove old firewall rule"
    done
}

# Enforced inside the VPN qube: client traffic leaves through the tunnel or not at all.
set_killswitch() {
    in_vpn 'f=/rw/config/qubes-firewall-user-script; cat > $f && chmod 755 $f && $f' <<EOF ||
#!/bin/sh
nft -f - <<'NFT'
table inet mullvad
delete table inet mullvad
table inet mullvad {
    chain forward {
        type filter hook forward priority filter - 10; policy accept;
        iifname "vif*" oifname != "mullvad" counter drop
        oifname "vif*" iifname != "mullvad" counter drop
        meta nfproto ipv6 drop
        tcp flags syn / syn,rst tcp option maxseg size set rt mtu
    }
}
table ip mullvad-dns
delete table ip mullvad-dns
table ip mullvad-dns {
    chain prerouting {
        type nat hook prerouting priority dstnat - 10; policy accept;
        iifname "vif*" udp dport 53 dnat to $DNS
        iifname "vif*" tcp dport 53 dnat to $DNS
    }
}
NFT
EOF
        die "could not set up the kill switch"
}

# One NetworkManager profile per server. The interface is always "mullvad",
# which is what the kill switch matches on.
import_servers() {
    local n saved count=${#CONFIGS[@]}
    in_vpn 'for i in $(seq 30); do nmcli -t general >/dev/null 2>&1 && break; sleep 1; done
        systemctl stop mullvad-watchdog 2>/dev/null
        for p in $(nmcli -t -f NAME connection show | grep "^mullvad"); do
            nmcli connection delete "$p" >/dev/null
        done; true' </dev/null

    for ((n = 1; n <= count; n++)); do
        in_vpn "umask 077
            f=/run/mullvad.conf
            cat > \$f
            nmcli connection import type wireguard file \$f >/dev/null; rc=\$?
            rm -f \$f
            [ \$rc = 0 ] || exit 1
            nmcli connection modify mullvad connection.id mullvad-$n connection.autoconnect no || exit 1
            nmcli connection down mullvad-$n >/dev/null 2>&1
            exit 0" <<<"${CONFIGS[n-1]}" || die "NetworkManager rejected server $n"
    done

    saved=$(in_vpn 'nmcli -t -f NAME connection show' </dev/null | grep -c '^mullvad-[0-9]$')
    [ "$saved" = "$count" ] || die "only $saved of $count servers were saved"
}

start_watchdog() {
    in_vpn 'cat > /rw/config/mullvad-watchdog' <<'EOF' || die "could not write the watchdog"
#!/bin/bash
# Stay on a server while it answers, otherwise try the next one.
alive() {
    for _ in 1 2 3; do
        ping -c 1 -W 3 -I mullvad 10.64.0.1 >/dev/null 2>&1 && return 0
        sleep 2
    done
    return 1
}

while true; do
    for p in $(nmcli -t -f NAME connection show | grep '^mullvad-' | sort); do
        echo "connecting: $p"
        if nmcli -w 20 connection up "$p" >/dev/null; then
            while alive; do sleep 15; done
            echo "no answer: $p"
        fi
        nmcli connection down "$p" >/dev/null 2>&1
    done
    sleep 5
done
EOF
    in_vpn 'cat > /rw/config/rc.local && chmod 755 /rw/config/rc.local &&
        { systemctl reset-failed mullvad-watchdog 2>/dev/null; /rw/config/rc.local; }' <<'EOF' ||
#!/bin/sh
systemd-run --quiet --unit=mullvad-watchdog -p Restart=always /bin/bash /rw/config/mullvad-watchdog
EOF
        die "could not start the watchdog"
}

check_connection() {
    local _
    for _ in $(seq 20); do
        in_vpn 'curl -s -m 10 https://am.i.mullvad.net/connected' </dev/null 2>/dev/null |
            head -c 300 | grep -q '^You are connected to Mullvad' && return
        sleep 3
    done
    in_vpn 'nmcli -f NAME,DEVICE,STATE connection show
        ip -s link show mullvad
        ping -c 2 -W 3 -I mullvad 10.64.0.1
        curl -sS -m 10 https://am.i.mullvad.net/connected
        journalctl -u mullvad-watchdog -n 8 --no-pager' </dev/null 2>&1
    die "no connection to Mullvad, no qube was switched. Is the account paid and $UPLINK online?"
}

if [ "${1:-}" = --switch ]; then
    exists "$VPN" || die "$VPN does not exist yet"
    switch_qubes
    exit
fi

SOURCE=${1:-}
if [ -z "$SOURCE" ]; then
    echo "Running qubes:"
    qvm-ls --running --raw-data -O name,class |
        awk -F'|' '$2 != "AdminVM" && $2 != "TemplateVM" {print "  " $1}'
    read -r -p "Which one has the Mullvad .conf files? " SOURCE
fi
exists "$SOURCE" || die "no such qube: $SOURCE"
exists "$UPLINK" || die "no such qube: $UPLINK"

CONFIGS=() ENDPOINTS=() DNS=
echo "Reading configs from $SOURCE"
read_configs
[ ${#CONFIGS[@]} -gt 0 ] || die "no usable .conf files in $SOURCE:~/Downloads"
printf '  %s\n' "${ENDPOINTS[@]}"

if exists "$VPN"; then
    has_tag "$VPN" mullvad-setup ||
        die "$VPN was not created by this script, pick another name with VPN=..."
else
    echo "Preparing template $TEMPLATE"
    prepare_template
    echo "Creating $VPN"
    create_vpn_qube
fi

echo "Setting up the firewall"
set_firewall
qvm-start --skip-if-running "$VPN" || die "could not start $VPN"
missing=$(in_vpn 'for p in nmcli nft ping curl; do command -v $p >/dev/null || echo $p; done' \
    </dev/null | tr -cd 'a-z\n' | tr '\n' ' ')
[ -z "$missing" ] || die "missing in the template of $VPN: $missing"
set_killswitch

echo "Setting up WireGuard"
import_servers
unset CONFIGS
start_watchdog

echo "Checking the connection"
check_connection
echo "Connected to Mullvad."
echo
switch_qubes
echo
echo "Done. Delete the .conf files in $SOURCE, they contain your private key."

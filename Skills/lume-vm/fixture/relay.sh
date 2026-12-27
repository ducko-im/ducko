#!/bin/zsh
# The TURN relay of the VM test fixture and the address it has. The address is the guest's own on the network it
# shares with the Mac, since the clients on the Mac can resolve no fixture name. It comes from DHCP and can change with
# a boot, so coturn and Prosody each read it from here when they start.
# fixture-guest.sh deploys this file to /Users/lume/fixture/etc.
#
#   relay.sh address   print the address, or fail while the guest has none
#   relay.sh serve     run coturn on it. launchd starts it again until there is one
set -eu
F=/Users/lume/fixture

address() {
    local interface
    interface=$(/sbin/route -n get default 2>/dev/null | /usr/bin/awk '$1 == "interface:" { print $2 }')
    /usr/sbin/ipconfig getifaddr "$interface"
}

case ${1-} in
address) address ;;
serve)
    ip=$(address)
    exec $F/coturn/bin/turnserver -c $F/etc/turnserver.conf --listening-ip=$ip --relay-ip=$ip
    ;;
*) print -r -- "usage: relay.sh address|serve" >&2; exit 2 ;;
esac

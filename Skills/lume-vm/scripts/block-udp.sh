#!/bin/zsh
# Breaks the media path of a call in the guest: a packet filter rule drops the UDP packets between app ports, on the
# loopback interface too, where packets between two apps in the guest travel. TCP goes on, and with it SSH and XMPP.
#
#   block-udp.sh <seconds>            drop them all
#   block-udp.sh <seconds> <pid>...   drop only those of the ports that these processes hold now, so new ports work
#   block-udp.sh off                  stop dropping any
#
# It returns at once. The rule goes after <seconds> by itself, since what removes it is started before the rule is set
# and depends on no caller. A restart of the guest removes it too. Run it through `vm.sh gui`, since what a `vm.sh sh`
# call leaves running ends with that call.
set -eu
[[ $(sysctl -n kern.hv_vmm_present) == 1 ]] || { print -r -- "block-udp.sh: runs only in the VM" >&2; exit 1; }

# The guest's own rules evaluate everything under com.apple.
ANCHOR=com.apple/ducko-call
RULES=/tmp/ducko-block-udp.rules

# Also ends what an earlier run left waiting, which would cut a new one short.
unblock() {
    sudo -n pkill -f "pfctl -q -a $ANCHOR -F rules" || true
    sudo -n pfctl -q -a $ANCHOR -F rules
}

case ${1-} in
off) unblock; exit ;;
<1-600>) seconds=$1; shift ;;
*) print -r -- "usage: block-udp.sh <seconds> [pid...] | off" >&2; exit 2 ;;
esac

if (( $# )); then
    ports=(${(fu)"$(lsof -nP -a -p ${(j:,:)@} -iUDP -Fn | sed -n 's/^n[^>]*:\([0-9][0-9]*\).*$/\1/p')"})
    (( $#ports )) || { print -r -- "block-udp.sh: no UDP port is open in $*" >&2; exit 1; }
    print -r -- "block drop quick proto udp from any port { $ports } to any
block drop quick proto udp from any to any port { $ports }" >$RULES
else
    print -r -- "block drop quick proto udp from any port 1024:65535 to any port 1024:65535" >$RULES
fi

unblock
nohup sudo -n sh -c "sleep $seconds; pfctl -q -a $ANCHOR -F rules" >/dev/null 2>&1 </dev/null &!
sudo -n pfctl -q -a $ANCHOR -f $RULES
# Fails when the packet filter runs already.
sudo -n pfctl -q -e 2>/dev/null || true
print -r -- "blocked for $seconds seconds:"
cat $RULES

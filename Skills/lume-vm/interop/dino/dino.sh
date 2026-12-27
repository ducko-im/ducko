#!/bin/zsh
# Dino as a call peer for the VM's test servers, in a podman container with its own screen, microphone, speaker and
# camera. Touches only what is named ducko-dino. The lume-vm skill's Interop clients describes the commands.
#
#   dino.sh build                                        about 2 minutes, 1 GB
#   dino.sh start ACCOUNT [--tone HZ] [--color 0xRRGGBB] [--screen WxH]
#                                                        signs in an account of fixture/interop-accounts
#   dino.sh COMMAND [ARGS]                               drives it, see peer/ctl.py
#   dino.sh log | shell                                  Dino's log with its stanzas; a shell in the container
#   dino.sh stop | remove                                remove also deletes the image and the network
set -eu -o pipefail
here=${0:A:h} podman=${PODMAN:-podman}
skill=${here:h:h}
run=${skill:h:h}/.build/dino
domain=interop.ducko.test
die() { print -u2 -r -- "dino.sh: $1"; exit 1; }

start() {
    local account=${1:?usage: dino.sh start ACCOUNT [--tone HZ] [--color 0xRRGGBB] [--screen WxH]} server password extra=()
    shift
    while (( $# )); do case $1 in
        --tone) extra+=(-e TONE=$2); shift 2 ;;
        --color) extra+=(-e COLOR=$2); shift 2 ;;
        --screen) extra+=(-e SCREEN=$2); shift 2 ;;
        *) die "unknown option $1" ;;
    esac; done
    password=$(awk -v jid=$account@$domain '$1 == jid { print $2 }' $skill/fixture/interop-accounts)
    [[ -n $password ]] || die "fixture/interop-accounts has no $account@$domain"
    server=$(zsh $skill/scripts/vm.sh status | awk '/^ducko / && match($0, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/) { print substr($0, RSTART, RLENGTH) }')
    [[ -n $server ]] || die "the VM has no address: start it first"
    rm -rf $run && mkdir -p $run/ca
    # The fixture serves its leaf alone. Dino trusts that too, so the fixture CA stays inside the VM.
    openssl s_client -starttls xmpp -xmpphost $domain -connect $server:5222 -showcerts </dev/null 2>/dev/null |
        sed -n '/BEGIN CERTIFICATE/,/END CERTIFICATE/p' >$run/ca/server.crt || true
    [[ -s $run/ca/server.crt ]] || die "no certificate from $server:5222"

    $podman network exists ducko-dino || $podman network create ducko-dino >/dev/null
    # Without a STUN server from its own server, Dino asks stun.dino.im. The name leads nowhere here.
    $podman run -d --rm --init --name ducko-dino --network ducko-dino --add-host $domain:$server --add-host stun.dino.im:127.0.0.1 \
        -e JID=$account@$domain -e PASSWORD=$password $extra -v $run/ca:/ca:ro -v $run:/logs ducko-dino >/dev/null
    for _ in {1..150}; do
        # The first stanza after the resource is bound: signed in.
        grep -q 'urn:ietf:params:xml:ns:xmpp-bind}:jid' $run/dino.log 2>/dev/null && { print "signed in as $account@$domain"; return; }
        sleep 0.3
    done
    die "Dino did not sign in, see $run/dino.log"
}

command=${1:-help}
(( $# )) && shift
case $command in
build) $podman build -t ducko-dino $here ;;
start) start "$@" ;;
log) cat $run/dino.log ;;
shell) $podman exec -it ducko-dino bash ;;
stop) $podman stop -t 3 ducko-dino >/dev/null ;;
remove)
    $podman stop -t 3 ducko-dino >/dev/null 2>&1 || true
    $podman network rm ducko-dino >/dev/null 2>&1 || true
    $podman rmi ducko-dino
    ;;
help) sed -n '2,/^set /{/^#/p;}' ${0:A} ;;
*) $podman exec ducko-dino timeout 120 python3 /opt/peer/ctl.py $command "$@" | sed "s|/logs/|$run/|" ;;
esac

#!/bin/zsh
# Runs a vm.sh subcommand's guest work while holding the guest's run lock, so two sessions never sync, reset or test
# at once. The lock is a kernel flock that lockf holds for as long as the command runs. A caller that finds
# it held exits 1 at once without running its command, and prints who holds it.
#
# usage: vm-locked.sh <subcommand> <checkout> -- <command> [args]
#
# The command's output goes to <lock>.log, which this wrapper relays, so the command keeps running, and keeps the
# lock, when the SSH session that started it ends. The host sees the relayed output only once the command ends.
set -eu
LOCK=${DUCKO_VM_LOCK:-/Users/lume/.ducko-vm-lock}
(( $# >= 4 )) && [[ $3 == -- ]] || { print -r -- "usage: vm-locked.sh <subcommand> <checkout> -- <command> [args]" >&2; exit 2; }
subcommand=$1 checkout=$2
shift 3

# lockf exits 75 only when the lock is held, since the locked part maps a command's own 75 to 1.
locked='
print -r -- "$2 ($1) since $(date "+%Y-%m-%d %H:%M:%S")" >"$3.holder"
log=$3.log
shift 3
: >"$log"
"$@" >>"$log" 2>&1 &
command=$!
tail -n +1 -f "$log" &
reader=$!
wait $command && code=0 || code=$?
sleep 0.5
kill $reader 2>/dev/null || true
(( code == 75 )) && code=1
exit $code'
/usr/bin/lockf -k -s -t 0 "$LOCK" /bin/zsh -c "$locked" vm-locked "$subcommand" "$checkout" "$LOCK" "$@" && exit 0 || code=$?
if (( code == 75 )); then
    print -r -- "the VM is busy: $(cat "$LOCK.holder" 2>/dev/null || print another command) holds its lock; wait for it to finish" >&2
    exit 1
fi
exit $code

#!/bin/zsh
# Makes the VM fixture's ejabberd offer the XEP-0480 upgrade to SCRAM-SHA-256 again, as SASLUpgradeTests needs before
# each run. It registers the test account when it is missing and deletes its SCRAM-SHA-256 credential. It fails unless
# exactly the SCRAM-SHA-1 credential (stored type `sha`) remains. Registering stores every hash type, so registering
# alone never resets.
# fixture-guest.sh deploys it to /Users/lume/fixture/etc.
set -eu
F=/Users/lume/fixture
B=/opt/homebrew
source $F/etc/fixture.env
user=${DUCKO_TEST_SASL_UPGRADE_JID%@*}
host=${DUCKO_TEST_SASL_UPGRADE_JID#*@}

ejabberdctl() {
    HOME=$F/data/ejabberd $B/sbin/ejabberdctl --config $F/etc/ejabberd.yml --ctl-config $F/etc/ejabberdctl.cfg \
        --spool $F/data/ejabberd/spool --logs $F/logs "$@"
}
ejabberdctl registered_users $host | grep -qx $user || ejabberdctl register $user $host $DUCKO_TEST_SASL_UPGRADE_PASSWORD

read -r -d '' code <<'ERL' || true
[U, H] = [list_to_binary(A) || A <- init:get_plain_arguments()],
Node = ejabberd@localhost,
Types = fun() -> lists:sort(rpc:call(Node, mnesia, dirty_select, [passwd, [{{passwd, {U, H, '$1'}, '_'}, [], ['$1']}]])) end,
Before = Types(),
ok = rpc:call(Node, mnesia, dirty_delete, [passwd, {U, H, sha256}]),
After = Types(),
io:format("~s@~s: stored types ~p -> ~p~n", [U, H, Before, After]),
halt(case After of [sha] -> 0; _ -> 1 end).
ERL
cd /tmp
exec $B/bin/erl -sname reset$$@localhost -setcookie "$(<$F/data/ejabberd/.erlang.cookie)" -noshell -hidden \
    -eval "$code" -extra $user $host

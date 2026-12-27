#!/bin/zsh
# Guest side of the VM test fixture: Prosody, ejabberd, coturn and Openfire under /Users/lume/fixture, trusted through a
# CA that only this guest trusts. vm.sh runs provision, reset, itest and tlstest under vm-locked.sh. See ../SKILL.md.
#
#   provision <fixture dir>                  install, build and configure everything, then reset all; safe to re-run
#   reset <fixture dir> [prosody|openfire|all]   redeploy the configs and recreate the servers' baseline (default: prosody)
#   itest <tree> [--server prosody|openfire|all] [swift args]   build, reset, and run the integration suites (default: prosody)
#   tlstest <tree> [swift args]              run DuckoXMPPTests' TLS matrix and its opt-in trust-store cases
#   check-openfire                           confirm Openfire's baseline without resetting it
#   relay stop|start                         take coturn away, which Prosody goes on offering, or bring it back
#   stanza-log                               log every stanza of Prosody's clients until the next reset, or empty that log
#   captcha-pow <1-64>|off                   set ejabberd's registration proof of work
#
# Work whose failure is isolated and captured, such as the Openfire reset or one server's share of itest, runs as a
# child process (reset-openfire, itest-unit). zsh turns errexit off inside a subshell or function whose status is
# captured, as in `( … ) || code=$?`, while a child zsh keeps its own `set -eu`.
set -eu

F=/Users/lume/fixture
B=/opt/homebrew
LUA=$B/opt/lua@5.4
OSSL=$B/opt/openssl@3
ICU=$B/opt/icu4c@79
SCRIPTS=${0:A:h}
# Prosody's scripts run `env lua`, which must be Lua 5.4 rather than Homebrew's newer default lua.
export PATH=$LUA/bin:$B/bin:$B/sbin:/usr/bin:/bin:/usr/sbin:/sbin
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ANALYTICS=1

PROSODY_LABEL=im.ducko.fixture.prosody
EJABBERD_LABEL=im.ducko.fixture.ejabberd
COTURN_LABEL=im.ducko.fixture.coturn
OPENFIRE_LABEL=im.ducko.fixture.openfire
DNS_LABEL=im.ducko.fixture.dns
CA_NAME="Ducko VM Fixture CA"
# Every name the fixture serves, all mapped to 127.0.0.1 in the guest's /etc/hosts.
DOMAINS=(ducko.test conference.ducko.test upload.ducko.test proxy.ducko.test interop.ducko.test conference.interop.ducko.test ejabberd.ducko.test
    openfire.ducko.test conference.openfire.ducko.test)
# The hosts whose data every reset deletes, as Prosody's data folder names them.
RESET_HOSTS=(ducko%2etest conference%2educko%2etest upload%2educko%2etest proxy%2educko%2etest)

step() { print -r -- "== $*"; }
fail() { print -r -- "fixture: $*" >&2; exit 1; }

rocks_path() { luarocks --lua-dir=$LUA --tree=$F/rocks path --lr-path; }
rocks_cpath() { luarocks --lua-dir=$LUA --tree=$F/rocks path --lr-cpath; }
prosodyctl() { LUA_PATH="$(rocks_path);;" LUA_CPATH="$(rocks_cpath);;" $F/prosody/bin/prosodyctl --config $F/etc/prosody.cfg.lua "$@"; }
ejabberdctl() {
    HOME=$F/data/ejabberd $B/sbin/ejabberdctl --config $F/etc/ejabberd.yml --ctl-config $F/etc/ejabberdctl.cfg \
        --spool $F/data/ejabberd/spool --logs $F/logs "$@"
}

# Runs a Lua chunk inside the running Prosody and prints its result. The admin shell reports a raised error as a
# line starting with "!", which this turns into a failure.
prosody_eval() {
    local output
    output=$(prosodyctl shell "> $1" 2>&1) || { print -r -- "$output" >&2; return 1; }
    print -r -- "$output" | grep -E '^(Result:|!)' || true
    ! print -r -- "$output" | grep -q '^!'
}

download() { # url sha256 destination
    if [[ ! -f $3 ]] || [[ $(shasum -a 256 <"$3" | cut -d' ' -f1) != "$2" ]]; then
        curl -fsSL --retry 3 -o "$3.part" "$1"
        mv "$3.part" "$3"
    fi
    [[ $(shasum -a 256 <"$3" | cut -d' ' -f1) == "$2" ]] || fail "$1 does not match its pinned SHA-256"
}

install_formulae() {
    [[ -x $B/bin/brew ]] || NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    local missing=() formula
    for formula in ${=BREW_FORMULAE}; do
        brew list --versions $formula >/dev/null || missing+=$formula
    done
    (( ! $#missing )) || brew install $missing
    brew pin ejabberd
    print -r -- "ejabberd $(brew list --versions ejabberd | cut -d' ' -f2)"
}

build_prosody() {
    local marker="$PROSODY_VERSION $PROSODY_SHA256 ${ROCKS}"
    [[ -f $F/prosody/.built && $(<$F/prosody/.built) == "$marker" ]] && return
    step "building Prosody $PROSODY_VERSION"
    mkdir -p $F/src
    download $PROSODY_URL $PROSODY_SHA256 $F/src/prosody-$PROSODY_VERSION.tar.gz
    local rock name version
    for rock in ${(s:|:)ROCKS}; do
        name=${rock%% *} version=${rock##* }
        luarocks --lua-dir=$LUA --tree=$F/rocks list --porcelain $name | grep -q "^$name	$version	" && continue
        case $name in
        luasec) luarocks --lua-dir=$LUA --tree=$F/rocks install $name $version OPENSSL_DIR=$OSSL ;;
        *) luarocks --lua-dir=$LUA --tree=$F/rocks install $name $version ;;
        esac
    done
    rm -rf $F/src/prosody-$PROSODY_VERSION $F/prosody
    tar -xzf $F/src/prosody-$PROSODY_VERSION.tar.gz -C $F/src
    cd $F/src/prosody-$PROSODY_VERSION
    ./configure --ostype=macosx --prefix=$F/prosody --with-lua=$LUA --with-lua-include=$LUA/include/lua5.4 \
        --lua-version=5.4 --idn-library=icu --with-idn=$ICU
    # --ostype=macosx drops --ldflags, so the library paths go to make. Flags given to make replace the ICU define
    # configure adds, so CFLAGS repeats it. macOS has no O_DIRECT, which pposix.c uses.
    local flags=(CFLAGS="-fPIC -std=c99 -Wall -I$ICU/include -I$OSSL/include -I$LUA/include/lua5.4 -DUSE_STRINGPREP_ICU -DO_DIRECT=0"
        LDFLAGS="-bundle -undefined dynamic_lookup -L$ICU/lib -L$OSSL/lib")
    make $flags
    make install $flags
    cd $F
    print -r -- "$marker" >$F/prosody/.built
}

# What versions.env pins of coturn, which the installed build records.
coturn_marker() { print -r -- "$COTURN_VERSION $COTURN_SHA256 $LIBEVENT_VERSION $LIBEVENT_SHA256"; }

build_coturn() {
    [[ -f $F/coturn/.built && $(<$F/coturn/.built) == "$(coturn_marker)" ]] && return
    step "building coturn $COTURN_VERSION"
    mkdir -p $F/src
    download $LIBEVENT_URL $LIBEVENT_SHA256 $F/src/libevent-$LIBEVENT_VERSION.tar.gz
    download $COTURN_URL $COTURN_SHA256 $F/src/coturn-$COTURN_VERSION.tar.gz
    rm -rf $F/src/libevent-$LIBEVENT_VERSION $F/src/libevent $F/src/coturn-$COTURN_VERSION $F/coturn
    tar -xzf $F/src/libevent-$LIBEVENT_VERSION.tar.gz -C $F/src
    tar -xzf $F/src/coturn-$COTURN_VERSION.tar.gz -C $F/src
    # libevent goes into coturn as a static library, so nothing else sees it.
    cd $F/src/libevent-$LIBEVENT_VERSION
    ./configure --prefix=$F/src/libevent --disable-shared --disable-samples --disable-libevent-regress \
        CPPFLAGS=-I$OSSL/include LDFLAGS=-L$OSSL/lib
    make install
    # Without the optional parts, configure needs pkg-config only for the libraries these settings name.
    cd $F/src/coturn-$COTURN_VERSION
    PKGCONFIG=/usr/bin/false SSL_CFLAGS=-I$OSSL/include SSL_LIBS="-L$OSSL/lib -lssl -lcrypto" \
        EVENT_CFLAGS=-I$F/src/libevent/include EVENT_LIBS="-L$F/src/libevent/lib -levent_openssl -levent_pthreads -levent" \
        TURN_NO_PROMETHEUS=1 TURN_NO_SQLITE=1 TURN_NO_PQ=1 TURN_NO_MYSQL=1 TURN_NO_MONGO=1 TURN_NO_HIREDIS=1 \
        ./configure --prefix=$F/coturn
    make
    make install
    cd $F
    coturn_marker >$F/coturn/.built
}

# Unpacks the pinned prosody-modules into $F/modules and links the modules the config loads into
# $F/modules-enabled, the config's plugin path. Prosody searches that path before its own modules, so linking the
# whole collection would shadow built-in ones such as mod_server_contact_info.
install_modules() {
    if [[ ! -f $F/modules/.revision || $(<$F/modules/.revision) != "$PROSODY_MODULES_REVISION" ]]; then
        step "installing prosody-modules $PROSODY_MODULES_REVISION"
        mkdir -p $F/src
        download $PROSODY_MODULES_URL $PROSODY_MODULES_SHA256 $F/src/prosody-modules-$PROSODY_MODULES_REVISION.tar.gz
        rm -rf $F/modules $F/src/modules
        mkdir -p $F/src/modules
        tar -xzf $F/src/prosody-modules-$PROSODY_MODULES_REVISION.tar.gz -C $F/src/modules --strip-components 1
        mv $F/src/modules $F/modules
        print -r -- $PROSODY_MODULES_REVISION >$F/modules/.revision
    fi
    rm -rf $F/modules-enabled
    mkdir -p $F/modules-enabled
    local module
    for module in ${=PROSODY_MODULES}; do
        [[ -d $F/modules/mod_$module ]] || fail "prosody-modules $PROSODY_MODULES_REVISION has no mod_$module"
        ln -s $F/modules/mod_$module $F/modules-enabled/mod_$module
    done
}

# The CA stays in the guest. The leaf is reissued when it expires within 30 days or misses a fixture name.
issue_certificates() {
    local tls=$F/tls openssl=$OSSL/bin/openssl names="DNS:${(j.,DNS:.)DOMAINS},DNS:localhost"
    mkdir -p $tls && chmod 700 $tls
    if [[ ! -f $tls/ca.pem ]]; then
        (umask 077; $openssl req -x509 -newkey rsa:3072 -noenc -days 3650 -keyout $tls/ca.key -out $tls/ca.pem \
            -subj "/CN=$CA_NAME" -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign") 2>/dev/null
        rm -f $tls/leaf.pem
    fi
    if [[ -f $tls/leaf.pem ]] && $openssl x509 -in $tls/leaf.pem -noout -checkend $((30 * 86400)) >/dev/null &&
        [[ -f $tls/leaf.names && $(<$tls/leaf.names) == "$names" ]]; then
        return
    fi
    (umask 077
        $openssl req -newkey rsa:2048 -noenc -keyout $tls/leaf.key -out $tls/leaf.csr -subj "/CN=ducko.test" 2>/dev/null
        print -r -- "basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=$names" >$tls/leaf.ext
        $openssl x509 -req -in $tls/leaf.csr -CA $tls/ca.pem -CAkey $tls/ca.key -CAcreateserial -out $tls/leaf.pem \
            -days 825 -sha256 -extfile $tls/leaf.ext 2>&1 | grep -v -E '^(Certificate request self-signature ok|subject=)' >&2 || true)
    $openssl verify -CAfile $tls/ca.pem $tls/leaf.pem >/dev/null || fail "issuing the fixture leaf failed"
    print -r -- $names >$tls/leaf.names
}

trust_ca() {
    local leaf=$F/tls/leaf.pem
    security verify-cert -c $leaf -p ssl -n ducko.test >/dev/null 2>&1 && return
    step "trusting $CA_NAME in the System keychain"
    # A copy from an earlier CA would stay listed beside the new one.
    while sudo -n security delete-certificate -c "$CA_NAME" /Library/Keychains/System.keychain >/dev/null 2>&1; do :; done
    sudo -n security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain $F/tls/ca.pem
    security verify-cert -c $leaf -p ssl -n ducko.test >/dev/null || fail "the System keychain does not trust $CA_NAME"
}

write_hosts() {
    local block="# BEGIN ducko fixture
127.0.0.1 ${(j: :)DOMAINS}
# END ducko fixture" current
    current=$(sed -n '/^# BEGIN ducko fixture$/,/^# END ducko fixture$/p' /etc/hosts)
    [[ $current == "$block" ]] && return
    { sed '/^# BEGIN ducko fixture$/,/^# END ducko fixture$/d' /etc/hosts; print -r -- "$block"; } >$F/hosts.new
    sudo -n cp $F/hosts.new /etc/hosts
    rm -f $F/hosts.new
    sudo -n dscacheutil -flushcache
}

EJABBERD_APPLIED=$F/data/ejabberd/applied-config.sha256
# ejabberd's config and the leaf it serves.
ejabberd_config_hash() { cat $F/etc/ejabberd.yml $F/etc/ejabberdctl.cfg $F/etc/captcha.sh $F/tls/leaf.pem | shasum -a 256; }

# Copies the fixture configs to $F/etc. Prints "ejabberd" when ejabberd's config or leaf differs from the one it last
# started with, also when an interrupted run changed it without the restart.
deploy_configs() {
    local dir=$1
    [[ -f $dir/prosody.cfg.lua ]] || fail "no fixture configs in $dir"
    mkdir -p $F/etc $F/data/prosody $F/data/ejabberd/spool $F/logs
    # The share can answer the first lookup of a replaced file with the old copy; a dry run refreshes it.
    rsync -an --delete $dir/ $F/etc/ >/dev/null
    rsync -a --delete $dir/ $F/etc/
    cp $SCRIPTS/ejabberd-reset-upgrade.sh $F/etc/
    chmod 755 $F/etc/*.sh
    [[ -f $F/data/ejabberd/captcha.yml ]] || print "captcha_pow: false" >$F/data/ejabberd/captcha.yml
    [[ -f $EJABBERD_APPLIED && $(ejabberd_config_hash) == "$(<$EJABBERD_APPLIED)" ]] || print ejabberd
}

write_daemon() { # label plist-body
    local plist=/Library/LaunchDaemons/$1.plist new=$F/$1.plist
    print -r -- "<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\"><dict>
<key>Label</key><string>$1</string>
<key>UserName</key><string>lume</string>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>$F/logs/$1.out</string>
<key>StandardErrorPath</key><string>$F/logs/$1.out</string>
$2
</dict></plist>" >$new
    if ! cmp -s $new $plist; then
        sudo -n cp $new $plist
        sudo -n chown root:wheel $plist
        sudo -n chmod 644 $plist
        sudo -n launchctl bootout system/$1 2>/dev/null || true
        sudo -n launchctl bootstrap system $plist
    fi
    rm -f $new
    job_loaded $1 || sudo -n launchctl bootstrap system $plist
}

install_daemons() {
    write_daemon $PROSODY_LABEL "<key>ProgramArguments</key><array>
<string>$F/prosody/bin/prosody</string><string>--config</string><string>$F/etc/prosody.cfg.lua</string></array>
<key>EnvironmentVariables</key><dict>
<key>PATH</key><string>$LUA/bin:/usr/bin:/bin</string>
<key>LUA_PATH</key><string>$(rocks_path);;</string>
<key>LUA_CPATH</key><string>$(rocks_cpath);;</string></dict>"
    write_daemon $EJABBERD_LABEL "<key>ProgramArguments</key><array>
<string>$B/sbin/ejabberdctl</string><string>--config</string><string>$F/etc/ejabberd.yml</string>
<string>--ctl-config</string><string>$F/etc/ejabberdctl.cfg</string><string>--spool</string><string>$F/data/ejabberd/spool</string>
<string>--logs</string><string>$F/logs</string><string>foreground</string></array>
<key>EnvironmentVariables</key><dict>
<key>HOME</key><string>$F/data/ejabberd</string>
<key>PATH</key><string>$B/bin:$B/sbin:/usr/bin:/bin</string></dict>"
    write_daemon $COTURN_LABEL "<key>ProgramArguments</key><array>
<string>/bin/zsh</string><string>$F/etc/relay.sh</string><string>serve</string></array>"
}

fingerprint() { $OSSL/bin/openssl x509 -noout -fingerprint -sha256 "$@" 2>/dev/null | cut -d= -f2; }

# Waits until host:port completes STARTTLS with a certificate the fixture CA issued for it, and prints the channel
# bindings it advertises.
await_tls() { # domain port
    local attempt
    for attempt in {1..60}; do
        python3 -I $SCRIPTS/fixture-binding.py $1 $2 $F/tls/ca.pem 2>/dev/null && return
        sleep 1
    done
    python3 -I $SCRIPTS/fixture-binding.py $1 $2 $F/tls/ca.pem || fail "$1:$2 does not accept TLS"
}

# Whether the server on port $1 serves the current fixture leaf when STARTTLS names the domain $2.
serves_fixture_leaf() { # port domain
    local served
    served=$(print | $OSSL/bin/openssl s_client -connect 127.0.0.1:$1 -starttls xmpp -xmpphost $2 2>/dev/null | fingerprint)
    [[ $served == "$(fingerprint -in $F/tls/leaf.pem)" ]]
}

restart_ejabberd() {
    step "restarting ejabberd"
    sudo -n launchctl kickstart -k system/$EJABBERD_LABEL
    await_tls ejabberd.ducko.test 5322 >/dev/null
    serves_fixture_leaf 5322 ejabberd.ducko.test || fail "ejabberd does not serve the current fixture leaf"
    ejabberd_config_hash >$EJABBERD_APPLIED
}

# Recreates the two accounts on the server without a relay, so that no archive or contact outlives a reset.
create_ejabberd_accounts() {
    source $F/etc/fixture.env
    local name jid user host
    for name in ERIN FRANK; do
        jid=${(P)${:-DUCKO_TEST_${name}_JID}}
        user=${jid%@*} host=${jid#*@}
        if ejabberdctl registered_users $host | grep -qx $user; then ejabberdctl unregister $user $host; fi
        ejabberdctl register $user $host ${(P)${:-DUCKO_TEST_${name}_PASSWORD}}
    done
}

# Ends a reset on a VM that was provisioned without the coturn build versions.env pins, before it deletes anything.
require_coturn() {
    source $F/etc/versions.env
    [[ -f $F/coturn/.built && $(<$F/coturn/.built) == "$(coturn_marker)" && -f /Library/LaunchDaemons/$COTURN_LABEL.plist ]] ||
        fail "this VM has no coturn $COTURN_VERSION yet; run vm.sh provision, then try again"
}

relay_address() { zsh $F/etc/relay.sh address || fail "the guest has no network address, which the relay needs"; }

# Starts coturn when it does not run, and waits until it answers.
start_coturn() {
    job_loaded $COTURN_LABEL || sudo -n launchctl bootstrap system /Library/LaunchDaemons/$COTURN_LABEL.plist
    local address attempt
    address=$(relay_address)
    for attempt in {1..30}; do
        $F/coturn/bin/turnutils_stunclient -t 1000 $address >/dev/null 2>&1 && return
        sleep 1
    done
    fail "coturn does not answer at $address:3478; see $F/logs/$COTURN_LABEL.out"
}

# Prints the STUN and TURN services that the server of the account $1 offers, one a line.
services() { # jid password port
    python3 -I $SCRIPTS/fixture-services.py $1 $2 $3 $F/tls/ca.pem || fail "cannot ask ${1#*@} for its STUN and TURN services (above)"
}

# Confirms that Prosody's hosts offer coturn at its present address and that ejabberd offers nothing. Then it sends a
# message from one relayed address to another with the credentials Prosody gave, as a call does when both ends may use
# the relay only.
check_relay() {
    source $F/etc/fixture.env
    local address account offered relay result
    address=$(relay_address)
    for account in "$DUCKO_TEST_ALICE_JID $DUCKO_TEST_ALICE_PASSWORD" "$(grep -m 1 -v -E '^(#|$)' $F/etc/interop-accounts)"; do
        offered=$(services ${=account} 5222)
        [[ $(print -r -- $offered | cut -d' ' -f1-4 | LC_ALL=C sort) == "stun udp $address 3478"$'\n'"turn udp $address 3478" ]] ||
            fail "${${account%% *}#*@} offers '$(print -r -- $offered | cut -d' ' -f1-4 | paste -s -d, -)', not stun and turn over udp at $address 3478"
    done
    relay=(${=${(M)${(f)offered}:#turn *}})
    result=$($F/coturn/bin/turnutils_uclient -y -n 1 -u $relay[5] -w $relay[6] $address 2>&1) && [[ $result == *"Total lost packets 0 "* ]] ||
        fail "coturn relays nothing with the credentials Prosody gives: $(print -r -- $result | tail -1)"
    offered=$(services $DUCKO_TEST_ERIN_JID $DUCKO_TEST_ERIN_PASSWORD $DUCKO_TEST_NO_RELAY_PORT)
    [[ -z $offered ]] || fail "ejabberd.ducko.test offers STUN or TURN services, but has to stand for a server without any"
    print -r -- "relay: $address:3478, offered by Prosody's hosts and not by ejabberd"
}

# Waits until Prosody accepts TLS on c2s and its admin shell answers.
await_prosody() {
    await_tls ducko.test 5222 >/dev/null
    local attempt
    for attempt in {1..30}; do prosodyctl shell "server:version()" >/dev/null 2>&1 && return; sleep 1; done
    fail "Prosody's admin shell does not answer"
}

check_binding() {
    local bindings
    bindings=$(await_tls ducko.test 5222)
    [[ " $bindings " == *" tls-exporter "* && " $bindings " != *" tls-server-end-point "* ]] ||
        fail "ducko.test:5222 advertises the channel bindings '$bindings', not tls-exporter alone"
    print -r -- "ducko.test channel bindings: $bindings"
}

# Whether launchd has the system job $1. launchctl exits 113 for a job it does not have; any other failure, such as
# sudo asking for a password, leaves that unknown and stops the script.
job_loaded() {
    local code=0
    sudo -n launchctl print system/$1 >/dev/null 2>&1 || code=$?
    (( code != 113 )) || return 1
    (( code == 0 )) || fail "cannot tell whether $1 is loaded: launchctl print exited $code"
}

check_idle() {
    local name pids found=0
    for name in DuckoUITest DuckoCLI ducko; do
        pids=$(pgrep -x $name || true)
        [[ -n $pids ]] || continue
        print -r -- "a $name process runs in the VM (PIDs: ${pids//$'\n'/ }); it would reconnect with the fixture accounts during the reset" >&2
        found=1
    done
    (( ! found )) || fail "stop it first: vm.sh ui ducko-stop.sh for the DuckoUITest copy; for DuckoCLI, end the smoke-test party, or append quit to a detached REPL's input file"
}

# Boots the system job $1 out and waits until launchd has unloaded it, so its data can be deleted.
boot_out() {
    sudo -n launchctl bootout system/$1 2>/dev/null || true
    local attempt
    for attempt in {1..30}; do job_loaded $1 || break; sleep 1; done
    if job_loaded $1; then
        fail "$1 is still loaded 30 s after its bootout"
    fi
}

# Redeploys the configs, then resets the servers $2 names: prosody, the default, openfire, or all. With all, Prosody
# is reset first, and a failed Openfire reset is reported and returned without undoing Prosody's.
reset() { # fixture-dir [prosody|openfire|all]
    local server=${2:-prosody}
    [[ $server == (prosody|openfire|all) ]] || fail "usage: fixture-guest.sh reset <fixture dir> [prosody|openfire|all]"
    check_idle
    local changed
    changed=$(deploy_configs $1)
    if [[ $server != openfire ]]; then
        require_coturn
        reset_prosody $changed
    fi
    [[ $server == prosody ]] && return
    local code=0
    zsh $SCRIPTS/fixture-guest.sh reset-openfire || code=$?
    if (( code )) && [[ $server == all ]]; then
        print -r -- "fixture: Prosody and ejabberd are ready; Openfire is not" >&2
    fi
    return $code
}

reset_prosody() { # what deploy_configs printed
    step "resetting ducko.test"
    boot_out $PROSODY_LABEL
    local host
    for host in $RESET_HOSTS; do rm -rf "$F/data/prosody/$host"; done
    # Also when a test left it stopped, or the guest's address changed.
    boot_out $COTURN_LABEL
    start_coturn
    sudo -n launchctl bootstrap system /Library/LaunchDaemons/$PROSODY_LABEL.plist
    [[ ${1-} == *ejabberd* ]] && restart_ejabberd
    await_prosody
    step "seeding"
    prosody_eval "return dofile('$F/etc/seed.lua')" || fail "seeding failed (above); Prosody is running without the baseline"
    await_tls ejabberd.ducko.test 5322 >/dev/null
    create_ejabberd_accounts
    step "checking the baseline"
    prosody_eval "return dofile('$F/etc/check.lua')" || fail "the baseline check failed (above)"
    check_binding
    check_relay
}

OPENFIRE_REST=http://127.0.0.1:9090/plugins/restapi/v1
# Openfire's baseline: its accounts, by the <NAME> of openfire.env's DUCKO_TEST_<NAME>_JID, and each one's contacts.
OPENFIRE_ACCOUNTS=(ALICE BOB CAROL DAVE)
typeset -A OPENFIRE_CONTACTS=(ALICE "BOB CAROL" BOB ALICE CAROL ALICE DAVE "")

# Sends a request to Openfire's REST API as admin, with any further curl arguments, and prints the response body.
# Returns 1 when curl fails, or, after printing the status and body on stderr, when the answer's status is not $1.
openfire_rest() { # status method resource [curl args]
    local expected=$1 method=$2 resource=$3 response code body
    shift 3
    response=$(curl -sS --max-time 10 -u "admin:$OPENFIRE_ADMIN_PASSWORD" -X $method -w '\n%{http_code}' "$OPENFIRE_REST$resource" "$@") || return 1
    code=${response##*$'\n'} body=${response%$'\n'*}
    print -r -- $body
    [[ $code == $expected ]] && return
    print -r -- "fixture: $method $resource answered $code: $body" >&2
    return 1
}

# The Openfire part's prerequisites, each skipped when already in place: its JDK, the DNS stub with its resolver entry,
# and the pinned build and plugins. Only reset-openfire runs it, so a failure here never stops the other servers.
install_openfire() {
    source $F/etc/versions.env
    if ! brew list --versions $OPENFIRE_JDK >/dev/null; then
        step "installing $OPENFIRE_JDK"
        brew install $OPENFIRE_JDK
    fi
    brew pin $OPENFIRE_JDK
    JDK_HOME=$B/opt/$OPENFIRE_JDK/libexec/openjdk.jdk/Contents/Home
    [[ -x $JDK_HOME/bin/keytool ]] || fail "$OPENFIRE_JDK has no keytool in $JDK_HOME"
    install_dns
    step "Openfire $OPENFIRE_BUILD and its plugins, pinned as OPENFIRE_* in versions.env; a failed download means a daily build's pin has aged out"
    mkdir -p $F/src/openfire-plugins
    download $OPENFIRE_URL $OPENFIRE_SHA256 $F/src/openfire-$OPENFIRE_BUILD.tar.gz
    local plugin fields
    for plugin in ${(s:|:)OPENFIRE_PLUGINS}; do
        fields=(${=plugin})
        download $fields[2] $fields[3] $F/src/openfire-plugins/$fields[1]
    done
}

# Installs the DNS stub that answers Openfire's service record, and the resolver entry that sends lookups under
# openfire.ducko.test to it. The stub runs from its own copy in $F/dns, since every deploy replaces $F/etc.
install_dns() {
    local script=$F/dns/fixture-dns.py changed=0
    if ! cmp -s $SCRIPTS/fixture-dns.py $script; then
        mkdir -p $F/dns
        cp $SCRIPTS/fixture-dns.py $script
        changed=1
    fi
    write_daemon $DNS_LABEL "<key>ProgramArguments</key><array>
<string>$B/bin/python3</string><string>-I</string><string>$script</string></array>"
    (( ! changed )) || sudo -n launchctl kickstart -k system/$DNS_LABEL
    write_resolver
}

write_resolver() {
    local entry=$'nameserver 127.0.0.1\nport 53536' resolver=/etc/resolver/openfire.ducko.test
    [[ -f $resolver && $(<$resolver) == "$entry" ]] && return
    sudo -n mkdir -p /etc/resolver
    print -r -- $entry | sudo -n tee $resolver >/dev/null
    sudo -n dscacheutil -flushcache
}

# The <users> block of Openfire's autosetup: the baseline's accounts and contacts, which autosetup writes at
# subscription=both, each roster item named after the contact's localpart.
openfire_users() {
    local index=0 item name contact jid password peer
    print -r -- "<users>"
    for name in $OPENFIRE_ACCOUNTS; do
        (( ++index ))
        jid=${(P)${:-DUCKO_TEST_${name}_JID}} password=${(P)${:-DUCKO_TEST_${name}_PASSWORD}}
        [[ $jid == *@openfire.ducko.test ]] || fail "openfire.env has no $name account on openfire.ducko.test"
        print -r -- "<user$index><username>${jid%@*}</username><password>$password</password><roster>"
        item=0
        for contact in ${=OPENFIRE_CONTACTS[$name]}; do
            (( ++item ))
            peer=${(P)${:-DUCKO_TEST_${contact}_JID}}
            print -r -- "<item$item><jid>$peer</jid><nickname>${peer%@*}</nickname></item$item>"
        done
        print -r -- "</roster></user$index>"
    done
    print -r -- "</users>"
}

# Rebuilds Openfire from an empty install of the pinned build, seeds it through its REST API and checks the baseline.
# It reads the pins and openfire.env from $F/etc, which the caller's reset deployed. Runs as reset-openfire.
reset_openfire() {
    install_openfire
    source $F/etc/openfire.env
    step "resetting openfire.ducko.test"
    boot_out $OPENFIRE_LABEL
    rm -rf $F/openfire
    tar -xzf $F/src/openfire-$OPENFIRE_BUILD.tar.gz -C $F
    [[ -f $F/openfire/bin/openfire.sh ]] || fail "the Openfire tarball did not unpack to $F/openfire"
    # Openfire serves the fixture leaf from its keystore and then generates no certificate of its own.
    local p12=$F/openfire-leaf.p12 output
    (umask 077; $OSSL/bin/openssl pkcs12 -export -in $F/tls/leaf.pem -inkey $F/tls/leaf.key -certfile $F/tls/ca.pem \
        -name openfire.ducko.test -passout pass:changeit -out $p12)
    rm -f $F/openfire/resources/security/keystore
    output=$($JDK_HOME/bin/keytool -importkeystore -noprompt -srckeystore $p12 -srcstoretype PKCS12 -srcstorepass changeit \
        -destkeystore $F/openfire/resources/security/keystore -deststoretype JKS -deststorepass changeit 2>&1) ||
        { print -r -- $output >&2; rm -f $p12; fail "building Openfire's keystore failed"; }
    rm -f $p12
    local template users
    template=$(<$F/etc/openfire.xml)
    users=$(openfire_users)
    template=${template//"@OPENFIRE_ADMIN_PASSWORD@"/$OPENFIRE_ADMIN_PASSWORD}
    print -r -- ${template//"<!-- USERS -->"/$users} >$F/openfire/conf/openfire.xml
    local plugin
    for plugin in ${(s:|:)OPENFIRE_PLUGINS}; do cp $F/src/openfire-plugins/${plugin%% *} $F/openfire/plugins/; done
    write_daemon $OPENFIRE_LABEL "<key>ProgramArguments</key><array>
<string>/bin/sh</string><string>$F/openfire/bin/openfire.sh</string></array>
<key>EnvironmentVariables</key><dict>
<key>JAVA_HOME</key><string>$JDK_HOME</string>
<key>OPENFIRE_HOME</key><string>$F/openfire</string>
<key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin</string></dict>"
    await_tls openfire.ducko.test 5422 >/dev/null
    await_openfire_rest
    step "seeding"
    local alice=${DUCKO_TEST_ALICE_JID%@*} room=$DUCKO_TEST_PUBLIC_ROOM
    openfire_rest 200 PUT /users/$alice/vcard -H 'Content-Type: application/xml' \
        --data-binary "<vCard xmlns='vcard-temp'><FN>Alice Fixture</FN><NICKNAME>$alice</NICKNAME></vCard>" >/dev/null ||
        fail "seeding $alice's vCard failed (above)"
    openfire_rest 201 POST "/chatrooms?servicename=${${room#*@}%%.*}" -H 'Content-Type: application/json' \
        --data-binary "{\"roomName\":\"${room%@*}\",\"naturalName\":\"$DUCKO_TEST_PUBLIC_ROOM_NAME\",\"description\":\"$DUCKO_TEST_PUBLIC_ROOM_NAME\",\"persistent\":true,\"publicRoom\":true}" >/dev/null ||
        fail "creating $room failed (above)"
    check_openfire
}

# Waits until Openfire's REST API answers the admin, polling once a second up to 60 times.
await_openfire_rest() {
    local attempt code=
    for attempt in {1..60}; do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 -u "admin:$OPENFIRE_ADMIN_PASSWORD" $OPENFIRE_REST/users || true)
        [[ $code == 200 ]] && return
        sleep 1
    done
    [[ $code == 302 ]] && fail "Openfire's REST API redirects to login.jsp, so the admin console does not exclude restapi/*"
    fail "Openfire's REST API answers $code, not 200, after 60 s"
}

# Prints the roster items in the REST API's JSON on stdin as sorted "<jid> <subscription>" lines, with each
# subscriptionType named. Sorting in Python keeps its exit status, so JSON it cannot read fails rather than reading as
# an empty roster.
roster_items() {
    python3 -I -c 'import json, sys
names = {-1: "remove", 0: "none", 1: "to", 2: "from", 3: "both"}
items = json.load(sys.stdin).get("rosterItem") or []
items = items if isinstance(items, list) else [items]
print("\n".join(sorted("%s %s" % (item["jid"], names.get(item["subscriptionType"], item["subscriptionType"])) for item in items)))'
}

# Confirms the baseline reset_openfire seeds, reading openfire.env's accounts and room, and fails naming the first item
# that does not hold.
check_openfire() {
    step "checking the baseline"
    local name contact user expected actual body
    local -a peers
    for name in $OPENFIRE_ACCOUNTS; do
        user=${${(P)${:-DUCKO_TEST_${name}_JID}}%@*}
        openfire_rest 200 GET /users/$user -H 'Accept: application/json' >/dev/null ||
            fail "baseline check failed: $user exists"
        peers=()
        for contact in ${=OPENFIRE_CONTACTS[$name]}; do peers+=${(P)${:-DUCKO_TEST_${contact}_JID}}; done
        expected=$(for contact in $peers; do print -r -- "$contact both"; done | LC_ALL=C sort)
        body=$(openfire_rest 200 GET /users/$user/roster -H 'Accept: application/json') ||
            fail "baseline check failed: reading $user's roster"
        actual=$(print -r -- $body | roster_items) || fail "baseline check failed: reading $user's roster items (above)"
        [[ $actual == "$expected" ]] ||
            fail "baseline check failed: $user's roster holds exactly ${${(j:, :)peers}:-nobody} at subscription=both (it holds: ${${actual//$'\n'/, }:-nobody})"
    done
    user=${DUCKO_TEST_ALICE_JID%@*}
    body=$(openfire_rest 200 GET /users/$user/vcard -H 'Accept: application/xml') ||
        fail "baseline check failed: reading $user's vCard"
    [[ $body == *'<FN>Alice Fixture</FN>'* ]] || fail "baseline check failed: $user's vCard holds the seeded full name"
    local room=$DUCKO_TEST_PUBLIC_ROOM
    body=$(openfire_rest 200 GET "/chatrooms/${room%@*}?servicename=${${room#*@}%%.*}" -H 'Accept: application/json') ||
        fail "baseline check failed: $room exists"
    actual=$(print -r -- $body | python3 -I -c 'import json, sys; room = json.load(sys.stdin); print(room.get("persistent"), room.get("publicRoom"), room.get("naturalName"))')
    [[ $actual == "True True $DUCKO_TEST_PUBLIC_ROOM_NAME" ]] ||
        fail "baseline check failed: $room is a persistent, public room named $DUCKO_TEST_PUBLIC_ROOM_NAME (persistent, public, name: $actual)"
    local bindings
    bindings=$(await_tls openfire.ducko.test 5422)
    [[ " $bindings " == *" tls-server-end-point "* ]] ||
        fail "baseline check failed: openfire.ducko.test:5422 advertises the channel bindings '$bindings', without tls-server-end-point"
    serves_fixture_leaf 5422 openfire.ducko.test || fail "baseline check failed: Openfire serves the current fixture leaf"
    print -r -- "openfire.ducko.test channel bindings: $bindings"
}

create_interop_accounts() {
    local jid password
    while read -r jid password; do
        [[ -z $jid || $jid == \#* ]] && continue
        prosody_eval "local um = require 'prosody.core.usermanager'; local u, h = ('$jid'):match('^(.-)@(.+)$'); return um.user_exists(u, h) or um.create_user(u, '$password', h)" >/dev/null ||
            fail "creating $jid failed"
    done <$F/etc/interop-accounts
    prosody_eval "return dofile('$F/etc/interop-contacts.lua')" >/dev/null || fail "making the interop accounts contacts of each other failed"
}

provision() {
    local dir=$1
    source $dir/versions.env
    step "Homebrew formulae"
    install_formulae
    build_prosody
    build_coturn
    install_modules
    step "certificates, trust and hosts"
    issue_certificates
    trust_ca
    write_hosts
    local changed
    changed=$(deploy_configs $dir)
    step "daemons"
    install_daemons
    [[ $changed == *ejabberd* ]] && restart_ejabberd
    await_prosody
    create_interop_accounts
    # Installs Openfire's prerequisites and sets it up too. A failure there is reported once Prosody and ejabberd are
    # ready, and ends provision with its status.
    reset $dir all
    step "provisioned"
}

# The proxy-only file transfer test's name as a regular expression, and a --skip pattern that leaves only that test.
# swift test matches its patterns against each test's ID. A test function's ID ends in `/<file>.swift:<line>:<column>`,
# parameterized or not, and a suite's ID has no source location. The pattern skips every function but that one
# and no suite, so the caller's own --filter and --skip still decide whether it runs.
PROXY_TEST='Jingle transfer completes over the server.s proxy'
PROXY_ONLY="^(?!.*FileTransferTests/.$PROXY_TEST).*\\.swift:[0-9]+:[0-9]+\$"
# A --skip pattern that leaves only the Protocol and CLI layers' test functions, for the Openfire passes. Like
# PROXY_ONLY, it matches only IDs with a source location, so it never skips a suite, which would take the kept tests
# with it.
OPENFIRE_ONLY='^(?!.*/(ProtocolLayer|CLILayer)/).*\.swift:[0-9]+:[0-9]+$'

# Builds what the selected servers' suites run, then runs each server's share as an itest-unit child, which resets
# that server and runs the suites with its settings. Prosody, the default, gets every suite. Its build packages the app
# the UI suites launch, which also builds the DuckoCLI the CLI suites spawn. Openfire gets the Protocol and CLI layers,
# so only the DuckoCLI is built. With all, Openfire runs even when Prosody failed, unless Prosody's unit ended with a
# usage error. Returns the first failing unit's status.
itest() { # tree [--server prosody|openfire|all] [swift args]
    local tree=${1:A} server=prosody given arguments=() index=1
    shift
    given=("$@")
    while (( index <= $#given )); do
        case $given[index] in
        --server) server=${given[index+1]-}; (( index += 2 )) ;;
        --server=*) server=${given[index]#--server=}; (( index++ )) ;;
        *) arguments+=$given[index]; (( index++ )) ;;
        esac
    done
    if [[ $server != (prosody|openfire|all) ]]; then
        print -r -- "fixture: usage: fixture-guest.sh itest <tree> [--server prosody|openfire|all] [swift test args]" >&2
        return 64
    fi
    cd $tree
    if [[ $server == openfire ]]; then
        step "building DuckoCLI"
        swift build --product DuckoCLI
    else
        step "packaging the app"
        SIGNING_MODE=adhoc ./Scripts/package_app.sh debug
    fi
    local units=($server) unit code=0 unit_code
    [[ $server == all ]] && units=(prosody openfire)
    for unit in $units; do
        unit_code=0
        zsh $SCRIPTS/fixture-guest.sh itest-unit $unit $tree "${arguments[@]}" || unit_code=$?
        code=$(first_failure $code $unit_code)
        # 64 is swift test's usage error, which the next unit would only repeat.
        (( unit_code != 64 )) || return $code
    done
    return $code
}

first_failure() { (( $1 )) && print $1 || print $2; }

# One server's share of itest, run as a child process so its own errexit ends it at a failed reset, before any test.
itest_unit() { # prosody|openfire tree [swift args]
    local server=$1 tree=$2
    shift 2
    reset $tree/Skills/lume-vm/fixture $server
    cd $tree
    source $tree/Skills/lume-vm/fixture/fixture.env
    if [[ $server == openfire ]]; then
        source $tree/Skills/lume-vm/fixture/openfire.env
        integration_passes openfire --skip $OPENFIRE_ONLY "$@"
    else
        integration_passes '' "$@"
    fi
}

# Runs the integration suites. The proxy-only transfer test needs a client that offers no direct candidates, so it
# runs in a pass of its own when the caller's arguments select it. A caller's --xunit-output report gets
# "-<suffix>" for the main pass when a suffix is given, and "-<suffix>-proxy", or "-proxy" without one, for the proxy
# pass. Returns the first failing pass's status.
integration_passes() { # report suffix or '' [swift args]
    local suffix=$1 code=0
    shift
    # The main pass's xUnit report lists every test the arguments select, the proxy-only one included, which skips
    # itself there. The last --xunit-output wins. SwiftPM writes the Swift Testing report beside that path as
    # <name>-swift-testing<.extension>, or at the path itself under --disable-xctest.
    # Each pass's arguments keep the caller's order, its report option rewritten in place, since swift test reads a
    # `--` and an empty --xunit-output= by their position. What follows a `--` is positional and passes through as is.
    local arguments=("$@") report=$F/logs/itest-selection.xml main=() others=() index=1 xctest=1 rewrite value
    local own=(--xunit-output=$report)
    while (( index <= $#arguments )); do
        rewrite=0
        case $arguments[index] in
        --) main+=("${(@)arguments[index,-1]}"); others+=("${(@)arguments[index,-1]}"); break ;;
        --xunit-output=*) rewrite=1 value=${arguments[index]#--xunit-output=} ;;
        --xunit-output)
            # A missing value, or an option in its place, is swift test's usage error, so it passes through as is.
            if (( index < $#arguments )) && [[ $arguments[index+1] != -* ]]; then
                rewrite=1 value=$arguments[index+1]
                (( ++index ))
            fi ;;
        --disable-xctest) xctest=0 ;;
        --enable-xctest) xctest=1 ;;
        esac
        if (( ! rewrite )); then
            main+=$arguments[index]; others+=$arguments[index]
        elif [[ -z $value ]]; then
            own=() report=
            main+=--xunit-output=; others+=--xunit-output=
        else
            own=()
            [[ -n $suffix ]] && report=$(pass_report $value $suffix) || report=$value
            main+="--xunit-output=$report"
            others+="--xunit-output=$(pass_report $value ${suffix:+$suffix-}proxy)"
        fi
        (( ++index ))
    done
    local selection=
    if [[ -n $report ]]; then
        (( xctest )) && selection=$(pass_report $report swift-testing) || selection=$report
        rm -f -- $selection
    fi
    step "integration tests${suffix:+ ($suffix)}"
    swift test --package-path IntegrationTests "${own[@]}" "${main[@]}" || code=$?
    # 64 is swift test's usage error, which the second pass would only repeat.
    (( code != 64 )) || return $code
    # Only a complete report settles that the arguments left the proxy-only test out. A missing or cut-off one, as from
    # a main pass that crashed, leaves it open, so the proxy pass runs then.
    if [[ -n $selection ]] && grep -q -e '</testsuites>' -- $selection 2>/dev/null &&
        ! grep -q -E -e "$PROXY_TEST" -- $selection; then
        return $code
    fi

    step "proxy-only file transfer${suffix:+ ($suffix)}"
    local proxy=0
    DUCKO_JINGLE_PROXY_ONLY=1 swift test --package-path IntegrationTests --skip $PROXY_ONLY "${others[@]}" || proxy=$?
    return $(first_failure $code $proxy)
}

# The caller's report path with "-<suffix>" before its extension: a later pass's own report, or the Swift Testing
# report SwiftPM writes beside the XCTest one.
pass_report() { [[ -n ${1:e} ]] && print -r -- "${1:r}-$2.${1:e}" || print -r -- "$1-$2"; }

# Removes the root a tlstest run trusted, and its resolver entry, also when an interrupted run left them behind. The
# fixture's own CA is never touched.
untrust_tlstest_root() {
    local recorded=$F/tlstest-root.sha256
    if [[ -f $recorded ]]; then
        local hash=$(<$recorded) listed
        if [[ -n $hash ]]; then
            sudo -n security remove-trusted-cert -d $F/tlstest-root.pem 2>/dev/null || true
            while sudo -n security delete-certificate -Z $hash /Library/Keychains/System.keychain >/dev/null 2>&1; do :; done
            listed=$(security find-certificate -a -Z /Library/Keychains/System.keychain) || fail "cannot list the System keychain to confirm the tlstest root is gone"
            [[ ${(L)listed} != *${(L)hash}* ]] || fail "the tlstest root $hash is still in the System keychain; its records stay in $F for the next run"
        fi
        rm -f $recorded $F/tlstest-root.pem
    fi
    sudo -n rm -f /etc/resolver/registration.ducko.test
}

# Runs the TLS matrix, then the installed-root and removed-root passes, and returns the first failing pass's status.
# swift test ORs repeated filters, so a caller's --filter replaces the matrix pass's default rather than widening it.
# The trust-store passes keep their own filters. A caller's --xunit-output report gets one file per pass. Every other
# argument, --skip included, goes to all three passes.
tlstest() {
    local tree=${1:A} code=0 report=
    shift
    local arguments=("$@") filters=() others=() index=1
    while (( index <= $#arguments )); do
        # A flag without its value, or with an option in its place, goes through as it is, so swift test reports the
        # usage error.
        if [[ $arguments[index] == (--filter|--xunit-output) ]] && { (( index == $#arguments )) || [[ $arguments[index+1] == -* ]] }; then
            others+=$arguments[index]
            (( index++ ))
            continue
        fi
        case $arguments[index] in
        --filter) filters+=(--filter $arguments[index+1]); (( index += 2 )) ;;
        --filter=*) filters+=$arguments[index]; (( index++ )) ;;
        --xunit-output) report=$arguments[index+1]; (( index += 2 )) ;;
        --xunit-output=) others+=$arguments[index]; (( index++ )) ;;
        --xunit-output=*) report=${arguments[index]#--xunit-output=}; (( index++ )) ;;
        *) others+=$arguments[index]; (( index++ )) ;;
        esac
    done
    (( $#filters )) || filters=(--filter 'NIO|Transport|TLSInfo')
    untrust_tlstest_root
    trap untrust_tlstest_root EXIT
    cd $tree
    local tls=(DUCKO_TLS_PYTHON=$B/bin/python3 DUCKO_TLS_OPENSSL=$OSSL/bin/openssl) matrix=() installed=() removed=()
    if [[ -n $report ]]; then
        matrix=("--xunit-output=$report")
        installed=("--xunit-output=$(pass_report $report installed-root)")
        removed=("--xunit-output=$(pass_report $report removed-root)")
    fi
    step "TLS matrix with per-scenario identities"
    env $tls swift test "${filters[@]}" "${others[@]}" $matrix || code=$?
    # 64 is swift test's usage error, which the trust-store passes would only repeat.
    (( code != 64 )) || return $code

    step "installed-root and service-record cases"
    local identity=$F/tlstest-identity
    rm -rf $identity && mkdir -p $identity
    python3 -I -c 'import pathlib, sys; sys.path.insert(0, sys.argv[1]); from tls_identity import make_identity; make_identity(pathlib.Path(sys.argv[2]), "registration-direct")' \
        $tree/Tests/DuckoXMPPTests/Fixtures $identity
    cp $identity/root.pem $F/tlstest-root.pem
    fingerprint -in $identity/root.pem | tr -d : >$F/tlstest-root.sha256
    sudo -n security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain $identity/root.pem
    sudo -n mkdir -p /etc/resolver
    print "nameserver 127.0.0.1\nport 53535" | sudo -n tee /etc/resolver/registration.ducko.test >/dev/null
    env $tls DUCKO_TLS_FIXTURE_DIRECTORY=$identity DUCKO_TLS_INSTALLED_ROOT=1 DUCKO_TLS_SRV_FIXTURE=1 \
        swift test --filter 'NIODefaultClientHandshakeTests|NIODefaultTransportTests|NIOProtocolVersionTests' "${others[@]}" $installed ||
        { local pass=$?; (( code )) || code=$pass; }

    step "removed-root case"
    untrust_tlstest_root
    env $tls DUCKO_TLS_FIXTURE_DIRECTORY=$identity DUCKO_TLS_EXPECT_UNTRUSTED=1 \
        swift test --filter NIODefaultUntrustedTests "${others[@]}" $removed || { local pass=$?; (( code )) || code=$pass; }
    return $code
}

relay() {
    case $1 in
    stop) boot_out $COTURN_LABEL ;;
    start) start_coturn ;;
    *) fail "usage: fixture-guest.sh relay stop|start" ;;
    esac
}

captcha_pow() {
    local value
    case $1 in
    off) value=false ;;
    <1-64>) value=$1 ;;
    *) fail "usage: fixture-guest.sh captcha-pow <difficulty 1-64>|off" ;;
    esac
    print "captcha_pow: $value" >$F/data/ejabberd/captcha.yml
    ejabberdctl reload_config
}

(( $# )) || fail "usage: fixture-guest.sh provision|reset <fixture dir> | itest|tlstest <tree> [args] | check-openfire | relay stop|start | stanza-log | captcha-pow <n>|off"
command=$1
shift
case $command in
provision) (( $# == 1 )) || fail "usage: fixture-guest.sh provision <fixture dir>"; provision ${1:A} ;;
reset) (( $# == 1 || $# == 2 )) || fail "usage: fixture-guest.sh reset <fixture dir> [prosody|openfire|all]"; reset ${1:A} ${2-} ;;
reset-openfire) (( $# == 0 )) || fail "usage: fixture-guest.sh reset-openfire (internal: reset runs it)"; reset_openfire ;;
check-openfire)
    (( $# == 0 )) || fail "usage: fixture-guest.sh check-openfire"
    source $F/etc/openfire.env
    check_openfire
    ;;
itest) (( $# >= 1 )) || fail "usage: fixture-guest.sh itest <tree> [--server prosody|openfire|all] [swift test args]"; itest "$@" ;;
itest-unit) (( $# >= 2 )) || fail "usage: fixture-guest.sh itest-unit prosody|openfire <tree> [swift test args] (internal: itest runs it)"; itest_unit "$@" ;;
tlstest) (( $# >= 1 )) || fail "usage: fixture-guest.sh tlstest <tree> [swift test args]"; tlstest "$@" ;;
relay) (( $# == 1 )) || fail "usage: fixture-guest.sh relay stop|start"; relay $1 ;;
stanza-log) (( $# == 0 )) || fail "usage: fixture-guest.sh stanza-log"; prosody_eval "return dofile('$F/etc/stanza-log.lua')" ;;
captcha-pow) (( $# == 1 )) || fail "usage: fixture-guest.sh captcha-pow <difficulty 1-64>|off"; captcha_pow $1 ;;
*) fail "unknown command $command" ;;
esac

#!/bin/zsh
# Guest side of the VM test fixture: Prosody and ejabberd under /Users/lume/fixture, trusted through a CA that only
# this guest trusts. vm.sh runs provision, reset, itest and tlstest under vm-locked.sh. See ../SKILL.md.
#
#   provision <fixture dir>        install, build and configure everything, then reset; safe to re-run
#   reset <fixture dir>            redeploy the configs and recreate the test accounts' baseline
#   itest <tree> [swift args]      reset, package the app, and run the integration suites against the fixture
#   tlstest <tree> [swift args]    run DuckoXMPPTests' TLS matrix and its opt-in trust-store cases
#   captcha-pow <1-64>|off         set ejabberd's registration proof of work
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
CA_NAME="Ducko VM Fixture CA"
# Every name the fixture serves, all mapped to 127.0.0.1 in the guest's /etc/hosts.
DOMAINS=(ducko.test conference.ducko.test upload.ducko.test proxy.ducko.test interop.ducko.test conference.interop.ducko.test ejabberd.ducko.test)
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

restart_ejabberd() {
    step "restarting ejabberd"
    sudo -n launchctl kickstart -k system/$EJABBERD_LABEL
    await_tls ejabberd.ducko.test 5322 >/dev/null
    local served
    served=$(print | $OSSL/bin/openssl s_client -connect 127.0.0.1:5322 -starttls xmpp -xmpphost ejabberd.ducko.test 2>/dev/null | fingerprint)
    [[ $served == "$(fingerprint -in $F/tls/leaf.pem)" ]] || fail "ejabberd does not serve the current fixture leaf"
    ejabberd_config_hash >$EJABBERD_APPLIED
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

reset() {
    check_idle
    local changed
    changed=$(deploy_configs $1)
    step "resetting ducko.test"
    sudo -n launchctl bootout system/$PROSODY_LABEL 2>/dev/null || true
    local attempt
    for attempt in {1..30}; do job_loaded $PROSODY_LABEL || break; sleep 1; done
    if job_loaded $PROSODY_LABEL; then
        fail "$PROSODY_LABEL is still loaded 30 s after its bootout, so its data stays in place"
    fi
    local host
    for host in $RESET_HOSTS; do rm -rf "$F/data/prosody/$host"; done
    sudo -n launchctl bootstrap system /Library/LaunchDaemons/$PROSODY_LABEL.plist
    [[ $changed == *ejabberd* ]] && restart_ejabberd
    await_prosody
    step "seeding"
    prosody_eval "return dofile('$F/etc/seed.lua')" || fail "seeding failed (above); Prosody is running without the baseline"
    await_tls ejabberd.ducko.test 5322 >/dev/null
    step "checking the baseline"
    prosody_eval "return dofile('$F/etc/check.lua')" || fail "the baseline check failed (above)"
    check_binding
}

create_interop_accounts() {
    local jid password
    while read -r jid password; do
        [[ -z $jid || $jid == \#* ]] && continue
        prosody_eval "local um = require 'prosody.core.usermanager'; local u, h = ('$jid'):match('^(.-)@(.+)$'); return um.user_exists(u, h) or um.create_user(u, '$password', h)" >/dev/null ||
            fail "creating $jid failed"
    done <$F/etc/interop-accounts
}

provision() {
    local dir=$1
    source $dir/versions.env
    step "Homebrew formulae"
    install_formulae
    build_prosody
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
    reset $dir
    step "provisioned"
}

# The proxy-only file transfer test's name as a regular expression, and a --skip pattern that leaves only that test.
# swift test matches its patterns against each test's ID. A test function's ID ends in `/<file>.swift:<line>:<column>`,
# parameterized or not, and a suite's ID has no source location. The pattern skips every function but that one
# and no suite, so the caller's own --filter and --skip still decide whether it runs.
PROXY_TEST='Jingle transfer completes over the server.s proxy'
PROXY_ONLY="^(?!.*FileTransferTests/.$PROXY_TEST).*\\.swift:[0-9]+:[0-9]+\$"

# Resets the fixture, packages the app the UI suites launch (which also builds the DuckoCLI the CLI suites spawn),
# and runs the integration suites with the fixture's settings. The proxy-only transfer test needs a client that
# offers no direct candidates, so it runs in a pass of its own when the caller's arguments select it. Returns the first
# failing pass's status.
itest() {
    local tree=${1:A} code=0
    shift
    reset $tree/Skills/lume-vm/fixture
    cd $tree
    step "packaging the app"
    SIGNING_MODE=adhoc ./Scripts/package_app.sh debug
    source $tree/Skills/lume-vm/fixture/fixture.env

    # The main pass's xUnit report lists every test the arguments select, the proxy-only one included, which skips
    # itself there. The last --xunit-output wins. SwiftPM writes the Swift Testing report beside that path as
    # <name>-swift-testing<.extension>, or at the path itself under --disable-xctest. The proxy pass gets the caller's
    # arguments with a report path of its own.
    local arguments=("$@") report=$F/logs/itest-selection.xml own=(--xunit-output=$F/logs/itest-selection.xml)
    local others=() index=1 xctest=1 value
    while (( index <= $#arguments )); do
        value=
        case $arguments[index] in
        --xunit-output)
            # A missing value, or an option in its place, is swift test's usage error.
            (( index < $#arguments )) && [[ $arguments[index+1] != -* ]] && value=$arguments[index+1]
            if [[ -z $value ]]; then
                others+=$arguments[index]; (( index++ )); continue
            fi
            (( index += 2 )) ;;
        --xunit-output=*) value=${arguments[index]#--xunit-output=}; (( index++ )) ;;
        --disable-xctest) xctest=0; others+=$arguments[index]; (( index++ )); continue ;;
        --enable-xctest) xctest=1; others+=$arguments[index]; (( index++ )); continue ;;
        *) others+=$arguments[index]; (( index++ )); continue ;;
        esac
        report=$value
        own=()
        [[ -z $value ]] && others+=--xunit-output= || others+="--xunit-output=$(pass_report $value proxy)"
    done
    local selection=
    if [[ -n $report ]]; then
        (( xctest )) && selection=$(pass_report $report swift-testing) || selection=$report
        rm -f -- $selection
    fi
    step "integration tests"
    swift test --package-path IntegrationTests $own "$@" || code=$?
    # 64 is swift test's usage error, which the second pass would only repeat.
    (( code != 64 )) || return $code
    # Only a complete report settles that the arguments left the proxy-only test out. A missing or cut-off one, as from
    # a main pass that crashed, leaves it open, so the proxy pass runs then.
    if [[ -n $selection ]] && grep -q -e '</testsuites>' -- $selection 2>/dev/null &&
        ! grep -q -E -e "$PROXY_TEST" -- $selection; then
        return $code
    fi

    step "proxy-only file transfer"
    local proxy=0
    DUCKO_JINGLE_PROXY_ONLY=1 swift test --package-path IntegrationTests $others --skip $PROXY_ONLY || proxy=$?
    (( code )) || code=$proxy
    return $code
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

(( $# )) || fail "usage: fixture-guest.sh provision|reset <fixture dir> | itest|tlstest <tree> [args] | captcha-pow <n>|off"
command=$1
shift
case $command in
provision) (( $# == 1 )) || fail "usage: fixture-guest.sh provision <fixture dir>"; provision ${1:A} ;;
reset) (( $# == 1 )) || fail "usage: fixture-guest.sh reset <fixture dir>"; reset ${1:A} ;;
itest) (( $# >= 1 )) || fail "usage: fixture-guest.sh itest <tree> [swift test args]"; itest "$@" ;;
tlstest) (( $# >= 1 )) || fail "usage: fixture-guest.sh tlstest <tree> [swift test args]"; tlstest "$@" ;;
captcha-pow) (( $# == 1 )) || fail "usage: fixture-guest.sh captcha-pow <difficulty 1-64>|off"; captcha_pow $1 ;;
*) fail "unknown command $command" ;;
esac

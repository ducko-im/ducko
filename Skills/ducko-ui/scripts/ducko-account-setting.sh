#!/bin/bash
# Change one setting in the detail of an account in Preferences > Accounts, where it saves in place. Opens Preferences
# on the Accounts tab and selects the account first, and expands Advanced for the settings it holds.
# A text field is typed and committed with Return, and a toggle is clicked unless it already shows the value.
# Checks once, 1.5 seconds after the change. It succeeds when the detail shows no save error (account-settings-error)
# and a toggle still shows the value, since a failed save turns it back. Fails with the inline port error (account-port-error) for a port outside 1 to 65535, or
# for a port without a server while the account has no saved server.
# Usage: ducko-account-setting.sh ACCOUNT_JID SETTING VALUE
#   ACCOUNT_JID: the account to change, or "" for the first account in the list
#   display-name VALUE:  the name, or "" for none
#   endpoint VALUE:      SERVER, SERVER:PORT or :PORT, or "" for automatic. A server without a port saves port 5222.
#                        Clearing a saved server clears the port too, so :PORT saves automatic while the account has
#                        a saved server, and fails with the inline port error while it has none
#   resource VALUE:      the resource, or "" for automatic
#   enabled|connect-on-launch|require-tls|allow-plain VALUE: on or off. allow-plain is shown only for an account that
#                        signs in with a password
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ducko-helpers.sh"
ducko_require_vm_or_host_opt_in

USAGE="Usage: ducko-account-setting.sh ACCOUNT_JID <display-name|endpoint|resource|enabled|connect-on-launch|require-tls|allow-plain> VALUE"
if [[ $# -ne 3 ]]; then
    echo "$USAGE" >&2
    exit 1
fi

ACCOUNT_JID="$1"
SETTING="$2"
VALUE="$3"
SECOND_VALUE=""

case "$SETTING" in
    display-name)      FIELD_ID="account-display-name-field" ;;
    resource)          FIELD_ID="account-resource-field" ;;
    endpoint)
        FIELD_ID="account-host-field"
        if [[ "$VALUE" == *:* ]]; then
            SECOND_VALUE="${VALUE##*:}"
            VALUE="${VALUE%:*}"
        fi ;;
    enabled)           FIELD_ID="account-enabled-toggle" ;;
    connect-on-launch) FIELD_ID="account-connect-on-launch-toggle" ;;
    require-tls)       FIELD_ID="requireTLSToggle" ;;
    allow-plain)       FIELD_ID="allowPlainToggle" ;;
    *)                 echo "$USAGE" >&2; exit 1 ;;
esac

KIND=text
case "$SETTING" in
    enabled|connect-on-launch|require-tls|allow-plain)
        KIND=toggle
        case "$VALUE" in
            on)  VALUE=1 ;;
            off) VALUE=0 ;;
            *)   echo "Usage: ducko-account-setting.sh ACCOUNT_JID $SETTING <on|off>" >&2; exit 1 ;;
        esac ;;
esac

case "$SETTING" in
    endpoint|resource|require-tls|allow-plain) IN_ADVANCED=yes ;;
    *)                                         IN_ADVANCED=no ;;
esac

"$SCRIPT_DIR/ducko-preferences.sh" > /dev/null
"$SCRIPT_DIR/ducko-preferences-tab.sh" Accounts > /dev/null
sleep 0.5

RESULT=$(osascript - "$ACCOUNT_JID" "$FIELD_ID" "$KIND" "$VALUE" "$SECOND_VALUE" "$IN_ADVANCED" << APPLESCRIPT
$(ducko_as_handlers)
on run argv
    set accountJid to item 1 of argv
    set fieldId to item 2 of argv
    set controlKind to item 3 of argv
    set settingValue to item 4 of argv
    set portValue to item 5 of argv
    set inAdvanced to item 6 of argv
    tell application "System Events"
        set frontmost of process "DuckoUITest" to true
        delay 0.3
$(ducko_as_select_account_row accountJid)
        tell process "DuckoUITest"
            $(ducko_as_raise_scene_window "$DUCKO_SETTINGS_SCENE" "Preferences window not found" "prefsWin")
            if inAdvanced is "yes" then
$(ducko_as_expand_section '"account-advanced-section"' prefsWin "Advanced" '"account-host-field"')
            end if
            $(ducko_as_find_element_by_id 'fieldId' prefsWin '" & fieldId & " not found; is it shown for this account?' settingControl)
            if controlKind is "toggle" then
                if ((value of settingControl) as text) is not settingValue then click settingControl
            else
                $(ducko_as_fill_element "settingControl" "settingValue")
                if fieldId is "account-host-field" then
                    $(ducko_as_fill_field_by_id '"account-port-field"' prefsWin 'portValue' 'account-port-field not found')
                end if
                keystroke return
            end if
            delay 1.5
            set settingError to my findByAttr(prefsWin, "AXIdentifier", "account-settings-error", 0, 30)
            if settingError is not missing value then return "ERROR: " & (value of settingError)
            set portError to my findByAttr(prefsWin, "AXIdentifier", "account-port-error", 0, 30)
            if portError is not missing value then return "ERROR: " & (value of portError)
            if controlKind is "toggle" then
                if ((value of settingControl) as text) is not settingValue then return "ERROR: the toggle turned back; the setting was not saved"
            end if
            return "ok"
        end tell
    end tell
end run
APPLESCRIPT
)

ducko_check_result "$RESULT" "Set $SETTING for ${ACCOUNT_JID:-the first account}"

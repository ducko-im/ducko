#!/bin/bash
# Starts the virtual screen, sound and camera, then Dino signed in as $JID with $PASSWORD.
# TONE is the pitch of the beeps the virtual microphone hears, COLOR the virtual camera's picture as 0xRRGGBB, and SCREEN the
# virtual screen's size.
set -u
export HOME=/root XDG_RUNTIME_DIR=/run/user/0 XDG_DATA_HOME=/data DISPLAY=:0 LANG=C.UTF-8 NO_AT_BRIDGE=0
export GTK_A11Y=atspi GSK_RENDERER=cairo LIBGL_ALWAYS_SOFTWARE=1 XDG_CURRENT_DESKTOP=ducko
L=/logs; mkdir -p $XDG_RUNTIME_DIR $XDG_DATA_HOME/dino; chmod 700 $XDG_RUNTIME_DIR
cp /ca/server.crt /usr/local/share/ca-certificates/ducko.crt && update-ca-certificates > $L/ca.log 2>&1

Xvfb :0 -screen 0 "${SCREEN:-1280x960}x24" -nolisten tcp > $L/xvfb.log 2>&1 &
for _ in $(seq 50); do xdpyinfo > /dev/null 2>&1 && break; sleep 0.1; done
eval "$(dbus-launch --sh-syntax)"
# For ctl.py, which runs in a process of its own.
printf 'DBUS_SESSION_BUS_ADDRESS=%s DISPLAY=%s XDG_RUNTIME_DIR=%s XDG_DATA_HOME=%s GTK_A11Y=atspi LANG=C.UTF-8\n' \
    "$DBUS_SESSION_BUS_ADDRESS" "$DISPLAY" "$XDG_RUNTIME_DIR" "$XDG_DATA_HOME" > /run/peer.env
openbox > $L/openbox.log 2>&1 &
/usr/libexec/at-spi-bus-launcher --launch-immediately > $L/atspi.log 2>&1 &

pipewire > $L/pipewire.log 2>&1 &
sleep 0.5
wireplumber > $L/wireplumber.log 2>&1 &
pipewire-pulse > $L/pipewire-pulse.log 2>&1 &
for _ in $(seq 100); do pactl info > /dev/null 2>&1 && break; sleep 0.1; done
pactl load-module module-null-sink sink_name=micfeed sink_properties=device.description=micfeed > /dev/null
pactl load-module module-null-sink sink_name=speaker sink_properties=device.description=speaker > /dev/null
pactl load-module module-remap-source master=micfeed.monitor source_name=mic source_properties=device.description=mic > /dev/null
pactl set-default-sink speaker; pactl set-default-source mic
# Beeps, because Dino's noise suppression removes a steady tone. Another pitch than Ducko's 440 Hz, because its echo
# cancellation removes what it plays itself.
gst-launch-1.0 -q audiotestsrc is-live=true wave=ticks freq="${TONE:-1000}" volume=0.5 tick-interval=1000000000 \
    sine-periods-per-tick=$(( ${TONE:-1000} / 2 )) ! audio/x-raw,rate=48000,channels=1 ! audioconvert \
    ! pulsesink device=micfeed > $L/tone.log 2>&1 &
while :; do /opt/peer/camera "${COLOR:-0x20a040}"; sleep 1; done > $L/camera.log 2>&1 &

# Dino creates its database on a first run. The account is written into it, since the sign-in dialog cannot be scripted.
DB=$XDG_DATA_HOME/dino/dino.db
timeout 20 dino-im > $L/dino-first.log 2>&1 &
first=$!
for _ in $(seq 150); do sqlite3 "$DB" 'select 1 from account limit 1' > /dev/null 2>&1 && break; sleep 0.1; done
sleep 1; kill $first; wait $first
sqlite3 "$DB" "insert into account(bare_jid,resourcepart,password,alias,enabled) values('$JID','dino.peer','$PASSWORD','',1)"
export G_MESSAGES_DEBUG="dino libdino xmpp-vala rtp ice"
# Dino 0.5.1 can crash when a call window closes while ctl.py reads it.
while :; do
    dino-im --print-xmpp="show-ns;no-ansi;all" >> $L/dino.log 2>&1
    echo "Dino ended with status $?, starting it again" >> $L/dino.log
    sleep 1
done

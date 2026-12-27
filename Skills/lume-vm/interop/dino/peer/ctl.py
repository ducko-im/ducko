#!/usr/bin/python3
"""Drives the Dino in this container through its accessibility tree and D-Bus actions. Run as `dino.sh COMMAND`:

call-audio JID, call-video JID   start a call
accept, decline [SECONDS]        wait for a call (60), then take or decline it
wait [STATUS] [SECONDS]          wait until the call is connected, or shows another status (30)
state                            the newest call, and what the call window says
mic, camera                      turn it off or on
hangup                           end the call, or take back one that still rings
record [SECONDS] [FILE]          record what this peer hears, and say which pitch is in it
look [FILE]                      the colour of the other side's picture and of the own one, and whether they move
enlarge                          the call window as large as the virtual screen, to read a shared one
screenshot [FILE]                the whole virtual screen
tree                             the accessibility tree
"""
import os, re, sqlite3, subprocess, sys, time, warnings, wave

for line in open("/run/peer.env"):
    os.environ.update(re.findall(r"(\w+)=(\S+)", line))

warnings.simplefilter("ignore")
import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, Gio, GLib

DB = os.environ["XDG_DATA_HOME"] + "/dino/dino.db"
WAIT = 15


def fail(text):
    sys.exit("ctl: " + text)


def until(what, probe, seconds=WAIT):
    end = time.time() + seconds
    while time.time() < end:
        found = probe()
        if found:
            return found
        time.sleep(0.2)
    fail(f"timed out after {seconds} s waiting for {what}")


def app_call(method, signature, *args):
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    bus.call_sync("im.dino.Dino", "/im/dino/Dino", "org.freedesktop.Application", method,
                  GLib.Variant(signature, args), None, Gio.DBusCallFlags.NO_AUTO_START, 5000)


# The accessibility tree

def walk(node, depth=0):
    if node is None or depth > 60:
        return
    yield node, depth
    try:
        count = node.get_child_count()
    except GLib.Error:
        return
    for i in range(min(count, 500)):
        try:
            child = node.get_child_at_index(i)
        except GLib.Error:
            continue
        yield from walk(child, depth + 1)


def windows():
    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app and "dino" in (app.get_name() or "").lower():
            for j in range(app.get_child_count()):
                yield app.get_child_at_index(j)


def actions(node):
    """The node's actions as (index, name). GTK counts switched-off ones too, but gives an error for them."""
    for i in range(node.get_n_actions()):
        try:
            yield i, node.get_action_name(i)
        except GLib.Error:
            pass


def showing(node):
    return node.get_state_set().contains(Atspi.StateType.SHOWING)


def cmd_tree():
    for window in windows():
        for node, depth in walk(window):
            try:
                names = ",".join(name for _, name in actions(node))
                print("  " * depth + f"{node.get_role_name()} {node.get_name()!r}"
                      + ("" if showing(node) else " (hidden)") + (f" [{names}]" if names else ""))
            except GLib.Error as e:
                print("  " * depth + f"? {e.message}")


# Calls

def open_chat(jid):
    app_call("Open", "(asa{sv})", [f"xmpp:{jid}?message"], {})


def start(jid, kind):
    open_chat(jid)

    def button():
        for window in windows():
            for node, _ in walk(window):
                if (node.get_name() or "") == "Start call":
                    for index, name in actions(node):
                        if name == kind:
                            return node, index

    node, index = until("the call button to be free (is another call still on?)", button)
    node.do_action(index)
    until("the call window (does the contact still have a session that no client answers for?)", call_window)


def cmd_call_audio(jid):
    start(jid, "call.audio")


def cmd_call_video(jid):
    start(jid, "call.video")


def last_call():
    """The newest call's ids and peer. Its state in the database is "ended" until the call is over, so it says nothing."""
    db = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
    try:
        return db.execute("select k.id, c.id, j.bare_jid from call k join conversation c on c.jid_id=k.counterpart_id "
                          "and c.account_id=k.account_id and c.type=0 join jid j on j.id=k.counterpart_id "
                          "order by k.id desc limit 1").fetchone()
    finally:
        db.close()


def card():
    """The texts of the newest call in the open chat, such as "Incoming call" or "Call started"."""
    titles = ("Incoming call", "Incoming video call", "Calling…", "Call started", "Call ended", "Call missed",
              "Call declined", "Call failed")
    newest = None
    for window in windows():
        if not window or window == call_window():
            continue
        labels = [n.get_name() or "" for n, _ in walk(window) if n.get_role_name() == "label"]
        for i, text in enumerate(labels[:-1]):
            if text in titles and labels[i + 1]:
                newest = (text, labels[i + 1])
    return newest


def call_window():
    """The call window has no title. Its participants carry the "Debug information" menu, which nothing else has."""
    for window in windows():
        for node, _ in walk(window) if window else ():
            if any(name == "menu.debuginfo" for _, name in actions(node)):
                return window


def window_status():
    window = call_window()
    if not window:
        return "no call window"
    labels = [n.get_name() or "" for n, _ in walk(window) if n.get_role_name() == "label" and showing(n)]
    for text in labels:
        if re.search("ended the call|declined|couldn|failed", text) or text in ("Calling…", "Ringing…", "Connecting…"):
            return text
    return "connected"


def cmd_state():
    print(" / ".join(card() or ("no call",)), "|", window_status())


def cmd_wait(status="connected", seconds=30):
    until(f"the call to be {status}", lambda: window_status() == status, int(seconds))


opened = set()


def incoming():
    """The newest call, once its card says that it is ringing. Opens its chat for that."""
    call = last_call()
    if call and call[0] not in opened:
        opened.add(call[0])
        open_chat(call[2])
        time.sleep(0.5)
    return call if call and (card() or ("",))[0].startswith("Incoming") else None


def answer(action, wait):
    call = until("an incoming call", incoming, int(wait))
    app_call("ActivateAction", "(sava{sv})", action, [GLib.Variant("(ii)", (call[1], call[0]))], {})


def cmd_accept(wait=60):
    answer("accept-call", wait)
    until("the call window", call_window)


def cmd_decline(wait=60):
    answer("reject-call", wait)
    until("the call to be declined", lambda: not incoming())


# The call window's buttons

def x_call_window():
    """The call window's X id. Both windows are called "Dino", but the main one was there first."""
    ids = subprocess.run(["xdotool", "search", "--onlyvisible", "--class", "dino-im"], capture_output=True, text=True).stdout
    return max(ids.split(), key=int) if len(ids.split()) > 1 else None


def reveal():
    """The buttons hide themselves during video, and leave the tree with that. A moving pointer brings them back."""
    window = x_call_window()
    for x in (200, 230, 210) if window else ():
        subprocess.run(["xdotool", "windowraise", window, "mousemove", "--window", window, str(x), "80"])
        time.sleep(0.05)


def round_buttons():
    """The microphone, camera and hang-up buttons, in that order: the only unnamed ones that hold just an image."""
    window = call_window()
    if not window:
        fail("no call window")
    found = [n for n, _ in walk(window) if n.get_role_name() == "button" and not n.get_name() and n.get_child_count() == 1
             and n.get_child_at_index(0).get_role_name() == "image"]
    if len(found) == 3:
        return found
    reveal()


def click_round(index):
    until("the call's buttons", round_buttons)[index].do_action(0)


def cmd_mic():
    click_round(0)


def cmd_camera():
    click_round(1)


def cmd_hangup():
    """Also clears calls the other side left without a word."""
    if not call_window():
        fail("no call window")
    for _ in range(5):
        try:
            click_round(2)
        except GLib.Error:
            pass  # the window went away by itself, as it does 3 s after the other side hung up
        time.sleep(0.5)
        if not call_window():
            return


# What this peer hears and sees

def cmd_record(seconds=8, name="speaker.wav"):
    path, wanted = "/logs/" + os.path.basename(name), int(seconds) * 48000 * 2
    source = subprocess.Popen(["timeout", str(int(seconds) + 15), "parec", "-d", "speaker.monitor", "--raw",
                               "--format=s16le", "--rate=48000", "--channels=1"], stdout=subprocess.PIPE)
    sound = source.stdout.read(wanted)
    source.terminate()
    with wave.open(path, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(48000)
        out.writeframes(sound)
    subprocess.run([sys.executable, "/opt/peer/tone.py", path])


def cmd_screenshot(name="screen.png"):
    path = "/logs/" + os.path.basename(name)
    subprocess.run(["scrot", "-o", path], check=True)
    print(path)


def cmd_enlarge():
    window = x_call_window()
    if not window:
        fail("no call window")
    subprocess.run(["xdotool", "windowraise", window, "windowmove", window, "0", "0", "windowsize", window, "100%", "100%"])


def cmd_look(name="look.png"):
    """#212121 is no picture. With the own camera off, `own` is just what lies underneath."""
    window = x_call_window()
    if not window:
        fail("no call window")
    subprocess.run(["xdotool", "windowraise", window])
    time.sleep(0.5)
    where = dict(re.findall(r"(\w+)=(-?\d+)", subprocess.run(
        ["xdotool", "getwindowgeometry", "--shell", window], capture_output=True, text=True).stdout))
    x, y, w, h = (int(where[k]) for k in ("X", "Y", "WIDTH", "HEIGHT"))
    screen_width = int(subprocess.run(["xdotool", "getdisplaygeometry"], capture_output=True, text=True).stdout.split()[0])
    shots = []
    for _ in range(4):
        path = "/logs/" + os.path.basename(name)
        subprocess.run(["scrot", "-o", path], check=True)
        # gdk-pixbuf would decode in a nested sandbox, which does not start in a container.
        subprocess.run(f"gst-launch-1.0 -q filesrc location={path} ! pngdec ! videoconvert ! video/x-raw,format=RGB "
                       "! filesink location=/tmp/look.rgb", shell=True, check=True)
        shots.append(open("/tmp/look.rgb", "rb").read())
        time.sleep(0.4)

    def patch(shot, left, top, right, bottom):
        """Every second pixel of a box given in percent of the window."""
        return [shot[(v * screen_width + u) * 3 + c] for v in range(y + h * top // 100, y + h * bottom // 100, 2)
                for u in range(x + w * left // 100, x + w * right // 100, 2) for c in range(3)]

    def colour(*box):
        pixels = patch(shots[0], *box)
        return "#%02x%02x%02x" % tuple(sum(pixels[c::3]) // len(pixels[c::3]) for c in range(3))

    def moves(*box):
        first = patch(shots[0], *box)
        changed = max(sum(abs(a - b) > 40 for a, b in zip(first, patch(shot, *box))) for shot in shots[1:])
        return "moving" if changed > 10 else "still"

    print(f"theirs {colour(8, 25, 20, 40)} {moves(25, 42, 75, 53)}, own {colour(80, 79, 82, 81)} {moves(80, 83, 95, 89)}")


COMMANDS = {name[4:].replace("_", "-"): value for name, value in list(globals().items()) if name.startswith("cmd_")}
if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        fail("commands: " + " ".join(COMMANDS))
    try:
        COMMANDS[sys.argv[1]](*sys.argv[2:])
    except GLib.Error as error:
        fail(f"{error.message}. When Dino crashed, it is back in a few seconds without its call")

"""Stages marketing scenes from a demo app copy with its own profile and bundle ID, beside a kept reference work folder.

Usage: python3 marketing.py <work> <profile> <bundle id> bootstrap
       python3 marketing.py <work> <profile> <bundle id> stage <variant,variant,…> [unread json]

  bootstrap   builds <work>/baseline/ from <work>/content.json, as reference.py bootstrap does for its own profile
  stage       restores the baseline, seeds one conversation variant per peer (a tab's variant, else the first in
              content.json), opens the chat window with those tabs (the first selected), sets the unread counts, such
              as '{"jonas": 1}', launches the copy, waits until it is connected and every room is joined, dismisses
              error banners, and prints `pid <pid>`. The copy keeps running after the script exits.

The stub must be running on <work>/content.json, on the port the profile's account was added with.
"""
import json
import os
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import reference as R  # noqa: E402


def configure(profile, bundle_id):
    # reference.py reads these module globals at call time.
    R.PROFILE = profile
    R.STORE = os.path.expanduser("~/Library/Application Support/Ducko-Dev-%s" % profile)
    R.DOMAINS = ["im.ducko.dev.%s" % profile, bundle_id]


def stage(work, tabs, unread):
    content = work.content()
    conversations = content["conversations"]
    with open(os.path.join(work.baseline, "conversations.json")) as f:
        baseline = json.load(f)
    if baseline["contentSha256"] != R.sha256(work.content_path):
        R.fail("content.json changed since the baseline was built: run bootstrap again")
    unknown = [v for v in tabs + list(unread) if v not in conversations]
    if unknown:
        R.fail("not in content.json conversations: %s" % ", ".join(unknown))
    # A peer has one transcript folder, which the seeder empties first, so each peer gets one variant: its tab's,
    # else the first in content.json.
    chosen = {}
    for variant in tabs:
        peer = conversations[variant]["peer"]
        if peer in chosen:
            R.fail("tabs %s and %s share the peer %s" % (chosen[peer], variant, peer))
        chosen[peer] = variant
    for variant, conversation in conversations.items():
        chosen.setdefault(conversation["peer"], variant)

    work.stop()
    work.restore(work.baseline)
    shutil.rmtree(work.joined, ignore_errors=True)
    for peer, variant in chosen.items():
        folder = os.path.join(R.STORE, "Transcripts", baseline["folders"][peer])
        command = [sys.executable, os.path.join(R.SCRIPTS, "seed_transcript.py"), folder, variant, "--content", work.content_path]
        result = subprocess.run(command, capture_output=True, text=True)
        if result.returncode != 0:
            R.fail("seed %s: %s" % (variant, result.stderr.strip()))
    work.sql("UPDATE ZCONVERSATIONRECORD SET ZUNREADCOUNT = 0")
    for variant, count in unread.items():
        work.sql("UPDATE ZCONVERSATIONRECORD SET ZUNREADCOUNT = ? WHERE ZJID = ?", count, R.peer_jid(content, conversations[variant]))
    saved = [{"accountID": baseline["accountID"], "jid": R.peer_jid(content, conversations[v])} for v in tabs]
    blob = json.dumps({"orderedTabs": saved, "selectedKey": saved[0], "isWindowOpen": True}, separators=(",", ":"))
    subprocess.run(["defaults", "write", R.DOMAINS[0], "chatSavedTabs", "-data", blob.encode().hex()], check=True)

    pid = work.launch()

    def connected():
        result = subprocess.run([work.tool("drive"), str(pid), "value", "contact-list"], capture_output=True, text=True)
        return result.stdout.strip() == "connected"

    if not R.wait_until(connected, 40):
        R.fail("not connected after 40 s; read %s" % os.path.join(work.path, "stub.log"))
    for room in content["rooms"]:
        if not R.wait_until(lambda room=room: os.path.exists(os.path.join(work.joined, room["jid"])), 20):
            R.fail("%s not joined after 20 s" % room["key"])
    # A restored chat can show "Couldn't load older messages" from a request sent just before the connection was up.
    time.sleep(2)
    try:
        print(work.drive(pid, "dismiss-banners"))
    except R.Skip as error:
        R.fail(str(error))
    print("pid", pid)


def main():
    if len(sys.argv) < 5 or sys.argv[4] not in ("bootstrap", "stage"):
        sys.exit(__doc__)
    path, profile, bundle_id, command = sys.argv[1:5]
    configure(profile, bundle_id)
    work = R.Work(path)
    if command == "bootstrap":
        R.bootstrap(work)
    else:
        if len(sys.argv) < 6:
            sys.exit(__doc__)
        unread = json.loads(sys.argv[6]) if len(sys.argv) > 6 else {}
        stage(work, sys.argv[5].split(","), unread)


if __name__ == "__main__":
    main()

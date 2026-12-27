#!/usr/bin/env python3
"""What the Android emulator plays, and what its microphone hears, over its own gRPC. Uses no audio device of the Mac.

emulator-audio.py record SECONDS FILE.wav   records, and says how much of it holds Ducko's 440 Hz tone
emulator-audio.py beep SECONDS              feeds half-second beeps of 1000 Hz to the microphone

`beep` crashes the emulator unless an app is recording, so start it once a call is connected. One run goes on across
calls, but can fall silent after about two minutes, until the next call.
"""
import array, contextlib, glob, math, os, struct, subprocess, sys, threading, time, wave

RATE = 16000
SERVICE = "android.emulation.control.EmulatorController"
FORMAT = b"\x08\x80\x7d\x18\x01"  # AudioFormat { samplingRate: 16000, format: AUD_FMT_S16 }


def request(method, *options):
    """A curl process that sends gRPC frames from its stdin to the emulator started last."""
    pattern = os.path.expanduser("~/Library/Caches/TemporaryItems/avd/running/pid_*.ini")
    files = sorted(glob.glob(pattern), key=os.path.getmtime)
    if not files:
        sys.exit("no emulator runs")
    settings = dict(line.rstrip("\n").split("=", 1) for line in open(files[-1]) if "=" in line)
    return subprocess.Popen(
        ["curl", "-sSN", "--http2-prior-knowledge", "-X", "POST", "-H", "content-type: application/grpc", "-H", "te: trailers",
         "-H", f"authorization: Bearer {settings['grpc.token']}", *options,
         f"http://127.0.0.1:{settings['grpc.port']}/{SERVICE}/{method}"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)


def frame(message):
    return b"\0" + struct.pack(">I", len(message)) + message


def varint(number):
    out = b""
    while number > 127:
        out += bytes([number & 127 | 128])
        number >>= 7
    return out + bytes([number])


def fields(message):
    """The numbered fields of a protobuf message that holds only numbers and byte strings."""
    position = 0

    def number():
        nonlocal position
        value = shift = 0
        while True:
            byte = message[position]
            position += 1
            value |= (byte & 127) << shift
            shift += 7
            if byte < 128:
                return value

    while position < len(message):
        key, value = number(), number()
        if key & 7 == 2:
            position += value
            value = message[position - value:position]
        yield key >> 3, value


def record(seconds, path):
    curl = request("streamAudio", "--data-binary", "@-")
    curl.stdin.write(frame(FORMAT))
    curl.stdin.close()
    # Nothing arrives while the emulator plays nothing.
    threading.Timer(seconds + 2, curl.kill).start()
    sound = b""
    while len(sound) < seconds * RATE * 2:
        head = curl.stdout.read(5)
        if len(head) < 5:
            break
        message = curl.stdout.read(struct.unpack(">I", head[1:])[0])
        sound += b"".join(value for field, value in fields(message) if field == 3)
    curl.kill()
    with wave.open(path, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(sound)

    samples = array.array("h", sound)
    size, tones = RATE // 10, 0
    blocks = [samples[i:i + size] for i in range(0, len(samples) - size, size)]
    for block in blocks:
        energy = sum(s * s for s in block)
        k = 2 * math.cos(2 * math.pi * 440 / RATE)
        a = b = 0.0
        for s in block:
            a, b = s + k * a - b, a
        tones += energy > size * 100 and (a * a + b * b - k * a * b) * 2 / size > energy / 2
    print(f"{len(samples) / RATE:.1f} s, peak {max(map(abs, samples), default=0)}, 440 Hz in {tones} of {len(blocks)} tenths of a second")


def beep(seconds):
    curl = request("injectAudio", "-T", "-")
    begin, sent, size = time.time(), 0, RATE // 50
    try:
        while time.time() - begin < seconds:
            samples = [int(12000 * math.sin(2 * math.pi * 1000 * i / RATE)) if i // (RATE // 2) % 2 == 0 else 0 for i in range(sent, sent + size)]
            sound = struct.pack(f"<{size}h", *samples)
            curl.stdin.write(frame(b"\x0a" + varint(len(FORMAT)) + FORMAT + b"\x1a" + varint(len(sound)) + sound))
            curl.stdin.flush()
            sent += size
            time.sleep(max(0, begin + sent / RATE - time.time() - 0.15))
        curl.stdin.close()
        curl.wait(5)
    except (BrokenPipeError, subprocess.TimeoutExpired):
        curl.kill()
        with contextlib.suppress(BrokenPipeError):
            curl.stdin.close()


if len(sys.argv) == 4 and sys.argv[1] == "record":
    record(float(sys.argv[2]), sys.argv[3])
elif len(sys.argv) == 3 and sys.argv[1] == "beep":
    beep(float(sys.argv[2]))
else:
    sys.exit(__doc__)

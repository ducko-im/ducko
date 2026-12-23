import Foundation
import Testing

/// Runs `Skills/ducko-cli/scripts/tcp-relay.py` on loopback, on the system Python that the Lume VM has too.
struct TCPRelayTests {
    /// A command counts for every accepted connection, also while the relay is still connecting to the server.
    @Test(arguments: ["withhold", "drop"])
    func `a command reaches a connection whose server side is still opening`(command: String) throws {
        let relay = ScriptRunner.skillsDirectory.appendingPathComponent("ducko-cli/scripts/tcp-relay.py")
        let result = try ScriptRunner.bash(["-c", "/usr/bin/python3 -c \"$1\" \"$2\" \"$3\"", "bash", Self.driver, relay.path, command])
        #expect(result.exitCode == 0, "\(result.stderr)")
    }

    /// Runs the relay in a child process whose connections to the server wait until the `gate` file exists.
    private static let driver = #"""
    import os, socket, subprocess, sys, tempfile, time

    GATED_RELAY = """
    import asyncio, os, runpy, sys
    gate, sys.argv = sys.argv[1], sys.argv[2:]
    connect = asyncio.open_connection
    async def gated(*arguments):
        while not os.path.exists(gate):
            await asyncio.sleep(0.01)
        return await connect(*arguments)
    asyncio.open_connection = gated
    runpy.run_path(sys.argv[0], run_name="__main__")
    """

    def listener():
        server = socket.create_server(("127.0.0.1", 0))
        server.settimeout(10)
        return server

    def free_port():
        with listener() as server:
            return server.getsockname()[1]

    def connect(port):
        for _ in range(200):
            try:
                return socket.create_connection(("127.0.0.1", port), 10)
            except ConnectionRefusedError:
                time.sleep(0.05)
        raise SystemExit("the relay does not listen")

    def command(name):
        with connect(control) as client:
            client.sendall(name.encode() + b"\n")
            return client.makefile().readline().strip()

    def withhold(count, failure):
        for _ in range(200):
            if command("withhold") == f"withhold: {count} connections":
                return
            time.sleep(0.01)
        raise SystemExit(failure)

    def open_server_side():
        open(gate, "w").close()
        upstream, _ = server.accept()
        upstream.settimeout(10)
        return upstream

    def expect(value, expected, what):
        if value != expected:
            raise SystemExit(f"{what}: {value!r} instead of {expected!r}")

    def received(client):
        try:
            return client.recv(100)
        except ConnectionError:
            return b""

    folder = tempfile.TemporaryDirectory()
    gate = os.path.join(folder.name, "gate")
    server, port, control = listener(), free_port(), free_port()
    relay = subprocess.Popen(
        [sys.executable, "-c", GATED_RELAY, gate, sys.argv[1], str(port), str(control), "127.0.0.1", str(server.getsockname()[1])],
        stdout=subprocess.DEVNULL,
    )
    try:
        connect(control).close()
        client = connect(port)
        client.sendall(b"early")
        withhold(1, "withhold misses the accepted connection")
        if sys.argv[2] == "withhold":
            upstream = open_server_side()
            expect(upstream.recv(100), b"early", "the server received")
            upstream.sendall(b"held")
            client.settimeout(0.5)
            try:
                expect(client.recv(100), None, "the client received before allow")
            except socket.timeout:
                pass
            client.settimeout(10)
            command("allow")
            expect(client.recv(100), b"held", "the client received after allow")
        else:
            expect(command("drop"), "drop: 1 connections", "drop answered")
            expect(received(client), b"", "the client received after drop")
            expect(received(open_server_side()), b"", "the server received after drop")
            withhold(0, "the relay still lists the dropped connection")
    finally:
        relay.terminate()
        relay.wait(10)
    """#
}

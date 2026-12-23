"""TCP relay for staging a connection that drops, stalls or cannot be made again.

Usage: python3 tcp-relay.py <listen-port> <control-port> <target-host> [target-port]

Forwards 127.0.0.1:<listen-port> to <target-host>:<target-port> (default 5222).
Send a command to the control port, as in `echo drop | nc 127.0.0.1 <control-port>`:

withhold  holds back what the server sends on the present connections, which stay
          open, while what the client sends still reaches the server
refuse    refuses new connections and leaves the present ones open
allow     delivers what was held back, and takes connections again
drop      closes every relayed connection, and what was held back on it is lost;
          the client can reconnect through the relay unless it refuses
"""

from __future__ import annotations

import asyncio
import sys
from dataclasses import dataclass, field

if len(sys.argv) not in (4, 5):
    sys.exit(__doc__)

LISTEN_PORT = int(sys.argv[1])
CONTROL_PORT = int(sys.argv[2])
TARGET_HOST = sys.argv[3]
TARGET_PORT = int(sys.argv[4]) if len(sys.argv) > 4 else 5222


@dataclass(eq=False)
class Connection:
    """A client's connection, listed from when it is accepted. The writer to the server joins once that is reached."""

    writers: list[asyncio.StreamWriter]
    server_data_flows: asyncio.Event = field(default_factory=asyncio.Event)


connections: set[Connection] = set()
listener: asyncio.Server | None = None


async def pump(reader: asyncio.StreamReader, writer: asyncio.StreamWriter, flows: asyncio.Event) -> None:
    try:
        while True:
            data = await reader.read(65536)
            await flows.wait()
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except ConnectionError:
        pass
    finally:
        writer.close()


async def handle(client_reader: asyncio.StreamReader, client_writer: asyncio.StreamWriter) -> None:
    connection = Connection([client_writer])
    connection.server_data_flows.set()
    connections.add(connection)
    try:
        server_reader, server_writer = await asyncio.open_connection(TARGET_HOST, TARGET_PORT)
    except OSError as error:
        print(f"relay: upstream connect failed: {error}", flush=True)
        connections.discard(connection)
        client_writer.close()
        return
    if client_writer.is_closing():  # Dropped meanwhile, so what the client had sent must not reach the server.
        connections.discard(connection)
        server_writer.transport.abort()
        return
    print("relay: connection opened", flush=True)
    connection.writers.append(server_writer)
    always = asyncio.Event()
    always.set()

    async def pump_client() -> None:
        await pump(client_reader, server_writer, always)
        # Without its client, nothing is left to hold data back from.
        connection.server_data_flows.set()

    await asyncio.gather(pump_client(), pump(server_reader, client_writer, connection.server_data_flows))
    connections.discard(connection)
    print("relay: connection closed", flush=True)


async def listen() -> None:
    global listener
    if listener is None:
        listener = await asyncio.start_server(handle, "127.0.0.1", LISTEN_PORT)


async def withhold() -> None:
    for connection in connections:
        connection.server_data_flows.clear()


async def refuse() -> None:
    global listener
    if listener is not None:
        listener.close()
        listener = None


async def allow() -> None:
    for connection in connections:
        connection.server_data_flows.set()
    await listen()


async def drop() -> None:
    for connection in connections:
        for writer in connection.writers:
            writer.transport.abort()
        connection.server_data_flows.set()


COMMANDS = {"withhold": withhold, "refuse": refuse, "allow": allow, "drop": drop}


async def control(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    name = (await reader.readline()).decode(errors="replace").strip()
    command = COMMANDS.get(name)
    if command is None:
        reply = f"unknown command, expected one of: {', '.join(COMMANDS)}"
    else:
        await command()
        reply = f"{name}: {len(connections)} connections"
        print(f"relay: {reply}", flush=True)
    writer.write(f"{reply}\n".encode())
    writer.close()


async def main() -> None:
    await listen()
    controller = await asyncio.start_server(control, "127.0.0.1", CONTROL_PORT)
    print(
        f"relay: listening on 127.0.0.1:{LISTEN_PORT} -> {TARGET_HOST}:{TARGET_PORT}, "
        f"commands on 127.0.0.1:{CONTROL_PORT}",
        flush=True,
    )
    async with controller:
        await controller.serve_forever()


asyncio.run(main())

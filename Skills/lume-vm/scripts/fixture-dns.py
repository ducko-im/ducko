"""DNS stub of the VM test fixture, run by the LaunchDaemon im.ducko.fixture.dns. /etc/resolver/openfire.ducko.test
sends the guest's lookups under openfire.ducko.test here. It answers the client service record of openfire.ducko.test,
which points at Openfire's c2s port, and every other question with an empty answer, since /etc/hosts holds the
addresses.

usage: fixture-dns.py
"""
import socket
import struct

PORT = 53536
SERVICE = ['_xmpp-client', '_tcp', 'openfire', 'ducko', 'test']
TARGET = b'\x08openfire\x05ducko\x04test\x00'
CLIENT_PORT = 5422


def answer(request):
    labels, offset = [], 12
    while request[offset]:
        count = request[offset]
        labels.append(request[offset + 1:offset + 1 + count].decode('ascii').lower())
        offset += count + 1
    offset += 1
    kind, record_class = struct.unpack('!HH', request[offset:offset + 4])
    question = request[12:offset + 4]
    record = b''
    if labels == SERVICE and kind == 33 and record_class == 1:
        value = struct.pack('!HHH', 0, 0, CLIENT_PORT) + TARGET
        record = b'\xc0\x0c' + struct.pack('!HHIH', 33, 1, 0, len(value)) + value
    header = request[:2] + struct.pack('!HHHHH', 0x8400, 1, bool(record), 0, 0)
    return header + question + record


server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
server.bind(('127.0.0.1', PORT))
while True:
    request, address = server.recvfrom(4096)
    try:
        response = answer(request)
    except (IndexError, struct.error, UnicodeDecodeError):
        continue
    server.sendto(response, address)

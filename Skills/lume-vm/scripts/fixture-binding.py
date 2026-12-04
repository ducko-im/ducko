"""Negotiates STARTTLS with an XMPP server of the VM test fixture and prints the channel-binding types its post-TLS
stream features advertise (XEP-0440), space-separated. Exits non-zero when the server does not complete TLS with a
certificate the given CA issued for the domain.

usage: fixture-binding.py <domain> <port> <ca.pem>
"""
import re
import socket
import ssl
import sys

domain, port, ca = sys.argv[1], int(sys.argv[2]), sys.argv[3]
header = ("<?xml version='1.0'?><stream:stream to='%s' version='1.0' xmlns='jabber:client' "
          "xmlns:stream='http://etherx.jabber.org/streams'>" % domain).encode()


def read_until(connection, marker):
    data = b''
    while marker not in data:
        chunk = connection.recv(4096)
        if not chunk:
            raise SystemExit('the stream ended before %r' % marker)
        data += chunk
    return data.decode('utf-8', 'replace')


plain = socket.create_connection((domain, port), timeout=10)
plain.sendall(header)
read_until(plain, b'</stream:features>')
plain.sendall(b"<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>")
if 'proceed' not in read_until(plain, b'>'):
    raise SystemExit('the server refused STARTTLS')
context = ssl.create_default_context(cafile=ca)
secure = context.wrap_socket(plain, server_hostname=domain)
secure.sendall(header)
features = read_until(secure, b'</stream:features>')
binding = re.search(r"<sasl-channel-binding[^>]*>(.*?)</sasl-channel-binding>", features, re.S)
types = re.findall(r"<channel-binding[^>]*type=['\"]([^'\"]+)['\"]", binding.group(1)) if binding else []
print(' '.join(types))
secure.sendall(b'</stream:stream>')
secure.close()

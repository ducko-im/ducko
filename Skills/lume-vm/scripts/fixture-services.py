"""Signs in to an XMPP server of the VM test fixture and prints the STUN and TURN services it offers (XEP-0215), one a
line: type, transport, host, port and, for a relay, username and password. Prints nothing when the server does not know
the request. Exits non-zero when it cannot be asked, or answers with any other error.

usage: fixture-services.py <jid> <password> <port> <ca.pem>
"""
import base64
import re
import socket
import ssl
import sys

NAMESPACE = 'urn:xmpp:extdisco:2'

jid, password, port, ca = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
user, domain = jid.split('@')
header = ("<?xml version='1.0'?><stream:stream to='%s' version='1.0' xmlns='jabber:client' "
          "xmlns:stream='http://etherx.jabber.org/streams'>" % domain)


def exchange(connection, text, *markers):
    """Sends `text` and returns what arrives up to the first of `markers`, or up to an element that refuses it."""
    connection.sendall(text.encode())
    data = b''
    while not any(marker.encode() in data for marker in markers + ('</failure>', '</stream:error>')):
        chunk = connection.recv(4096)
        if not chunk:
            break
        data += chunk
    answer = data.decode('utf-8', 'replace')
    if not any(marker in answer for marker in markers):
        raise SystemExit('%s: expected %s, got: %s' % (domain, ' or '.join(markers), answer))
    return answer


def attributes(element):
    return dict((name, value) for name, _, value in re.findall(r"([\w-]+)=(['\"])(.*?)\2", element))


plain = socket.create_connection((domain, port), timeout=10)
exchange(plain, header, '</stream:features>')
exchange(plain, "<starttls xmlns='urn:ietf:params:xml:ns:xmpp-tls'/>", '<proceed')
secure = ssl.create_default_context(cafile=ca).wrap_socket(plain, server_hostname=domain)
exchange(secure, header, '</stream:features>')
token = base64.b64encode(('\0%s\0%s' % (user, password)).encode()).decode()
exchange(secure, "<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='PLAIN'>%s</auth>" % token, '<success')
exchange(secure, header, '</stream:features>')
exchange(secure, "<iq type='set' id='bind'><bind xmlns='urn:ietf:params:xml:ns:xmpp-bind'/></iq>", '</iq>')
answer = exchange(secure, "<iq type='get' id='services' to='%s'><services xmlns='%s'/></iq>" % (domain, NAMESPACE), '</iq>')
if "<error" in answer and 'service-unavailable' not in answer and 'feature-not-implemented' not in answer:
    raise SystemExit('%s refused to name its services: %s' % (domain, answer))
for service in re.findall(r'<service\s[^>]*>', answer):
    found = attributes(service)
    print(' '.join(found[name] for name in ('type', 'transport', 'host', 'port', 'username', 'password') if name in found))
secure.sendall(b'</stream:stream>')
secure.close()

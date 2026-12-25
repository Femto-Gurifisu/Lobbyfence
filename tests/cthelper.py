"""The connection-tracking helpers of the connections to a port, asked from the kernel (what "conntrack -L -o extended"
shows as helper=): one "<source> <server port> <helper or ->" line for each. usage: cthelper.py <server port>"""
import socket
import struct
import sys

s = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, 12)   # NETLINK_NETFILTER
s.bind((0, 0))
s.settimeout(3)
# IPCTNL_MSG_CT_GET, dump, IPv4
s.send(struct.pack("=IHHII", 20, (1 << 8) | 1, 0x301, 1, 0) + struct.pack("=BBH", socket.AF_INET, 0, 0))


def attrs(b):
    out, i = {}, 0
    while i + 4 <= len(b):
        n, t = struct.unpack_from("=HH", b, i)
        if n < 4:
            break
        out[t & 0x3fff] = b[i + 4:i + n]
        i += (n + 3) & ~3
    return out


done = False
while not done:
    data = s.recv(65536)
    i = 0
    while i + 16 <= len(data):
        n, typ = struct.unpack_from("=IH", data, i)
        if typ in (2, 3) or n < 16:   # an error, or the end
            done = True
            break
        a = attrs(data[i + 20:i + n])
        t = attrs(a.get(1, b""))       # CTA_TUPLE_ORIG: 1 = addresses, 2 = protocol
        ip, pr = attrs(t.get(1, b"")), attrs(t.get(2, b""))
        if 3 in pr and struct.unpack(">H", pr[3])[0] == int(sys.argv[1]):
            h = attrs(a.get(5, b"")).get(1, b"-").rstrip(b"\0").decode()   # CTA_HELP: its name
            print(socket.inet_ntoa(ip[1]), sys.argv[1], h)
        i += (n + 3) & ~3

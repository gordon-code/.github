"""Turns on the kernel's audit log (AUDIT_SET, enabled = 1), which Landlock needs to write down refusals."""
import socket, struct

with socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, 9) as sock:
    body = struct.pack("10I", 1, 1, 0, 0, 0, 0, 0, 0, 0, 0)
    sock.send(struct.pack("IHHII", 16 + len(body), 1001, 5, 1, 0) + body)
    print("audit answer:", struct.unpack_from("i", sock.recv(4096), 16)[0])

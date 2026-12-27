"""Name filter: answers only listed names. Gets its sockets from systemd and may change the firewall, nothing else."""
import concurrent.futures, ipaddress, json, os, secrets, socket, struct, subprocess, sys, threading, time

CONFIG = json.load(open("/run/builds-probe/filter.json"))
UPSTREAM = (CONFIG["upstream"], 53)
LOG = open("/run/builds-probe-filter/filter.log", "a", buffering=1)
lock = threading.Lock()
known = set()


def log(*words):
    with lock:
        print(round(time.time(), 3), *words, file=LOG)


def read_name(data, pos):
    labels, end, jumps = [], None, 0
    while data[pos]:
        size = data[pos]
        if size & 0xC0 == 0xC0:
            end = pos + 2 if end is None else end
            pos = struct.unpack("!H", data[pos : pos + 2])[0] & 0x3FFF
            jumps += 1
            if jumps > 20:
                raise ValueError("loop")
            continue
        if size > 63:
            raise ValueError("label")
        labels.append(data[pos + 1 : pos + 1 + size].decode("ascii").lower())
        pos += size + 1
    return ".".join(labels), (pos + 1 if end is None else end)


def ports_for(name):
    ports = set()
    for entry in CONFIG["allow"]:
        host, _, port = entry.partition(":")
        if name == host or (host.startswith("*.") and name.endswith(host[1:]) and len(name) > len(host) - 1):
            ports.add(int(port or 443))
    return ports


def usable(address):
    value = ipaddress.ip_address(address)
    return value.is_global and address != "168.63.129.16"


def ask(question, name):
    query_id = secrets.token_bytes(2)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.connect(UPSTREAM)
        log("PORT", sock.getsockname()[1])
        sock.send(query_id + b"\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00" + question)
        deadline = time.monotonic() + 3
        while True:
            sock.settimeout(max(0.01, deadline - time.monotonic()))
            data, source = sock.recvfrom(4096)
            if source == UPSTREAM and data[:2] == query_id and data[2] & 0x80 and data[12 : 12 + len(question)] == question:
                break
    count = struct.unpack("!H", data[6:8])[0]
    pos, cnames, found = 12 + len(question), {}, []
    for _ in range(count):
        owner, pos = read_name(data, pos)
        rtype, _, _, size = struct.unpack("!HHIH", data[pos : pos + 10])
        pos += 10
        if rtype == 5:
            cnames[owner] = read_name(data, pos)[0]
        elif rtype == 1 and size == 4:
            found.append((owner, socket.inet_ntoa(data[pos : pos + 4])))
        pos += size
    end, seen = name, set()
    while end in cnames and end not in seen:
        seen.add(end)
        end = cnames[end]
    return data[3] & 15, [a for owner, a in found if owner == end and usable(a)]


def allow(addresses, ports):
    new = [(a, p) for a in addresses for p in ports if (a, p) not in known]
    if not new:
        return
    items = ", ".join(f"{a} . {p}" for a, p in new)
    subprocess.run(["/usr/sbin/nft", "add", "element", "inet", "lockdown_probe", "allowed", "{ " + items + " }"], check=True, timeout=5, stdin=subprocess.DEVNULL)
    for a, p in new:
        subprocess.run(["/usr/sbin/nft", "get", "element", "inet", "lockdown_probe", "allowed", f"{{ {a} . {p} }}"], check=True, timeout=5, stdout=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
    known.update(new)


def answer(data, via):
    try:
        if data[2] & 0x80 or struct.unpack("!H", data[4:6])[0] != 1:
            return None
        name, pos = read_name(data, 12)
        qtype, qclass = struct.unpack("!HH", data[pos : pos + 4])
        question = data[12 : pos + 4]
    except (ValueError, IndexError, struct.error, UnicodeDecodeError):
        log("BROKEN", via)
        return None

    def reply(code, addresses=()):
        body = b"".join(b"\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04" + socket.inet_aton(a) for a in addresses)
        return data[:2] + bytes([0x81, 0x80 | code]) + struct.pack("!4H", 1, len(addresses), 0, 0) + question + body

    ports = ports_for(name)
    if not ports or qclass != 1:
        log("REFUSED", name, qtype, via)
        return reply(CONFIG.get("refusal", 5))
    if qtype != 1:
        log("EMPTY", name, qtype, via)
        return reply(0)
    started = time.monotonic()
    try:
        code, addresses = ask(question, name)
        allow(addresses, ports)
    except (OSError, ValueError, IndexError, struct.error, subprocess.SubprocessError) as error:
        log("FAILED", name, repr(error))
        return reply(2)
    log("ALLOWED", name, ",".join(addresses) or "none", f"{(time.monotonic() - started) * 1000:.1f}ms", via)
    return reply(code, addresses)


def serve_udp(sock, data, client):
    result = answer(data, "udp")
    if result:
        sock.sendto(result, client)


def serve_tcp(conn):
    with conn:
        conn.settimeout(3)
        try:
            size = struct.unpack("!H", conn.recv(2, socket.MSG_WAITALL))[0]
            result = answer(conn.recv(size, socket.MSG_WAITALL), "tcp")
            if result:
                conn.sendall(struct.pack("!H", len(result)) + result)
        except (OSError, struct.error):
            pass


def main():
    count = int(os.environ.get("LISTEN_FDS", "0"))
    socks = [socket.socket(fileno=3 + i) for i in range(count)]
    log("STARTED", count, "uid", os.getuid())
    pool = concurrent.futures.ThreadPoolExecutor(16)

    def listen(sock):
        while True:
            if sock.type == socket.SOCK_DGRAM:
                data, client = sock.recvfrom(4096)
                pool.submit(serve_udp, sock, data, client)
            else:
                pool.submit(serve_tcp, sock.accept()[0])

    for sock in socks:
        sock.setblocking(True)
    for sock in socks[1:]:
        threading.Thread(target=listen, args=(sock,), daemon=True).start()
    listen(socks[0])


sys.exit(main())

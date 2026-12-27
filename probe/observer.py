"""Root service: writes the DNS names seen on every interface, and the firewall sets, to world-readable files."""
import json, os, socket, struct, subprocess, sys, time

OUT = "/run/builds-probe"
NFT = "/usr/sbin/nft"
TABLE = sys.argv[1] if len(sys.argv) > 1 else "probe"


def name_at(data, pos, depth=0):
    labels = []
    end = None
    while True:
        size = data[pos]
        if size == 0:
            pos += 1
            break
        if size & 0xC0 == 0xC0:
            if end is None:
                end = pos + 2
            pos = struct.unpack("!H", data[pos : pos + 2])[0] & 0x3FFF
            depth += 1
            if depth > 20:
                raise ValueError("loop")
            continue
        labels.append(data[pos + 1 : pos + 1 + size].decode("ascii", "replace"))
        pos += 1 + size
    return ".".join(labels).lower(), (end if end is not None else pos)


def parse(data):
    ident, flags, qd, an, _, _ = struct.unpack("!6H", data[:12])
    pos = 12
    name, pos = name_at(data, pos)
    qtype = struct.unpack("!H", data[pos : pos + 2])[0]
    pos += 4
    addresses = []
    if flags & 0x8000:
        for _ in range(an):
            _, pos = name_at(data, pos)
            rtype, _, _, size = struct.unpack("!HHIH", data[pos : pos + 10])
            pos += 10
            if rtype == 1 and size == 4:
                addresses.append(socket.inet_ntoa(data[pos : pos + 4]))
            pos += size
    return bool(flags & 0x8000), flags & 15, name, qtype, addresses


names, queries = {}, {}
sniffer = socket.socket(socket.AF_PACKET, socket.SOCK_DGRAM, socket.htons(3))
sniffer.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 << 20)
sniffer.settimeout(0.5)
last = 0.0
errors = 0


def write(path, text):
    with open(path + ".new", "w") as handle:
        handle.write(text)
    os.chmod(path + ".new", 0o644)
    os.replace(path + ".new", path)


while True:
    try:
        data, info = sniffer.recvfrom(65535)
        if info[1] == 0x0800 and data[9] == 17:
            head = (data[0] & 15) * 4
            sport, dport = struct.unpack("!HH", data[head : head + 4])
            if 53 in (sport, dport):
                answer, code, name, qtype, addresses = parse(data[head + 8 :])
                server = socket.inet_ntoa(data[12:16] if answer else data[16:20])
                if answer:
                    for address in addresses:
                        names.setdefault(address, [])
                        if name not in names[address]:
                            names[address].append(name)
                else:
                    key = f"{name}|{server}"
                    queries[key] = queries.get(key, 0) + 1
    except socket.timeout:
        pass
    except (ValueError, IndexError, struct.error):
        errors += 1
    if time.monotonic() - last > 1:
        last = time.monotonic()
        write(f"{OUT}/names.json", json.dumps({"names": names, "queries": queries, "errors": errors}))
        dump = subprocess.run([NFT, "-j", "list", "table", "inet", TABLE], capture_output=True, text=True)
        write(f"{OUT}/nft.json", dump.stdout or dump.stderr)
        # The packet counters, in a form people can read.
        dump = subprocess.run([NFT, "list", "table", "inet", TABLE], capture_output=True, text=True)
        write(f"{OUT}/nft.txt", dump.stdout or dump.stderr)

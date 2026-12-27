"""Root service: records program starts from its own tracing instance, as binary records."""
import collections, json, os, re, resource, signal, socket, struct, sys, threading, time

TRACING = "/sys/kernel/tracing"
INSTANCE = f"{TRACING}/instances/builds_probe"
BUFFER_KB = int(sys.argv[1]) if len(sys.argv) > 1 else 1024
SOCKET = "/run/builds-probe/programs.sock"


def read(path):
    with open(path) as handle:
        return handle.read()


def write(path, text):
    with open(path, "w") as handle:
        handle.write(text)


def field(text, name):
    found = re.search(r"field:[^;]*\b" + name + r"(?:\[\d*\])?;\s*offset:(\d+);\s*size:(\d+);", text)
    return int(found[1]), int(found[2])


os.makedirs(INSTANCE, exist_ok=True)
write(f"{INSTANCE}/buffer_size_kb", str(BUFFER_KB))
event = f"{INSTANCE}/events/sched/sched_process_exec"
layout = read(f"{event}/format")
EVENT_ID = int(re.search(r"^ID: (\d+)", layout, re.M)[1])
FILENAME = field(layout, "filename")[0]
TYPE = field(layout, "common_type")
page = read(f"{TRACING}/events/header_page")
COMMIT = field(page, "commit")
DATA = field(page, "data")
PAGE = DATA[0] + DATA[1]
print("header_page:", " / ".join(page.split("\n")), flush=True)
print("header_event:", " / ".join(read(f"{TRACING}/events/header_event").split("\n")), flush=True)

programs = collections.Counter()
state = dict.fromkeys(("events", "unreadable", "other", "pages", "time_records", "padding", "missed_flags"), 0)


def record(body):
    if struct.unpack_from("H", body, TYPE[0])[0] != EVENT_ID:
        state["other"] += 1
        return
    where = struct.unpack_from("I", body, FILENAME)[0]
    offset, size = where & 0xFFFF, where >> 16
    name = body[offset : offset + size]
    if not size or len(name) != size or name[-1:] != b"\0":
        state["unreadable"] += 1
        return
    state["events"] += 1
    programs[os.fsdecode(name[:-1].rsplit(b"/", 1)[-1])] += 1


def parse(data):
    state["pages"] += 1
    commit = int.from_bytes(data[COMMIT[0] : COMMIT[0] + COMMIT[1]], sys.byteorder)
    if commit & (1 << 31):
        state["missed_flags"] += 1
    pos, end = DATA[0], DATA[0] + (commit & 0xFFFFF)
    while pos + 4 <= end:
        head = struct.unpack_from("I", data, pos)[0]
        kind, delta = head & 31, head >> 5
        pos += 4
        if kind == 29:  # padding; without a length it runs to the end of the page
            state["padding"] += 1
            if not delta:
                return
            pos += struct.unpack_from("I", data, pos)[0]
        elif kind in (30, 31):  # time extend, time stamp
            state["time_records"] += 1
            pos += 4
        elif kind == 0:
            size = struct.unpack_from("I", data, pos)[0]
            record(data[pos + 4 : pos + size])
            pos += size
        else:
            record(data[pos : pos + kind * 4])
            pos += kind * 4


# A processor that is off has no buffer, so only those that are on are read.
cpus = []
for part in read("/sys/devices/system/cpu/online").strip().split(","):
    first, _, last = part.partition("-")
    cpus += [f"cpu{n}" for n in range(int(first), int(last or first) + 1)]
pipes = [os.open(f"{INSTANCE}/per_cpu/{cpu}/trace_pipe_raw", os.O_RDONLY | os.O_NONBLOCK) for cpu in cpus]


def drain():
    for pipe in pipes:
        while True:
            try:
                data = os.read(pipe, PAGE)
            except BlockingIOError:
                break
            if not data:
                break
            try:
                parse(data)
            except (struct.error, IndexError):
                state["unreadable"] += 1


lock = threading.Lock()


def reader():
    while True:
        with lock:
            drain()
        time.sleep(0.2)


def report():
    with lock:
        drain()
        lost = {"overrun": 0, "commit overrun": 0, "dropped events": 0}
        for cpu in cpus:
            for line in read(f"{INSTANCE}/per_cpu/{cpu}/stats").splitlines():
                key, _, value = line.partition(":")
                if key in lost:
                    lost[key] += int(value)
        usage = resource.getrusage(resource.RUSAGE_SELF)
        return {
            **state,
            "lost": lost,
            "names": len(programs),
            "programs": dict(programs),
            "cpu_s": round(usage.ru_utime + usage.ru_stime, 2),
            "memory_kb": usage.ru_maxrss,
            "buffer_kb": BUFFER_KB,
            "cpus": len(cpus),
        }


def stop(*_):
    write(f"{event}/enable", "0")
    for pipe in pipes:
        os.close(pipe)
    os.rmdir(INSTANCE)
    os._exit(0)


signal.signal(signal.SIGTERM, stop)
write(f"{event}/enable", "1")
threading.Thread(target=reader, daemon=True).start()
if os.path.exists(SOCKET):
    os.unlink(SOCKET)
server = socket.socket(socket.AF_UNIX)
server.bind(SOCKET)
os.chmod(SOCKET, 0o666)
server.listen(16)
while True:
    client, _ = server.accept()
    with client:
        client.settimeout(2)
        try:
            client.sendall(json.dumps(report()).encode())
        except OSError as error:
            print("client:", repr(error), flush=True)

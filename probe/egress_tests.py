"""Tries our own connection filter as the job's user. Usage: egress_tests.py before|after|later
Connects only; sends no job data and reads nothing from the cloud's service addresses."""
import errno, json, os, re, secrets, socket, ssl, struct, subprocess, sys, time

phase = sys.argv[1]
TEMP = os.environ["RUNNER_TEMP"]
UNLISTED = ["www.python.org", "www.kernel.org", "www.gnu.org", "nodejs.org", "www.debian.org", "www.wikipedia.org", "www.w3.org"]
FILTER_LOG = "/run/builds-probe-filter/filter.log"


def show(key, value):
    print(f"RESULT|egress-{phase}|{key}|{value}", flush=True)


def attempt(key, function):
    started = time.monotonic()
    try:
        result = "OK " + str(function())
    except subprocess.CalledProcessError as error:
        result = "FAIL " + " ".join((error.stdout + error.stderr).split())[:160]
    except OSError as error:
        code = errno.errorcode.get(error.errno, error.errno) if error.errno else ""
        result = f"FAIL {type(error).__name__} {code} {error.strerror or error}"
    except Exception as error:
        result = f"FAIL {type(error).__name__} {error}"
    show(key, f"{result} [{(time.monotonic() - started) * 1000:.0f} ms]")


def connect(host, port, family=socket.AF_INET):
    with socket.socket(family, socket.SOCK_STREAM) as sock:
        sock.settimeout(6)
        sock.connect((host, port))
        return "connected"


def https(host, address=None):
    with socket.create_connection((address or host, 443), timeout=6) as raw:
        with ssl.create_default_context().wrap_socket(raw, server_hostname=host) as sock:
            return f"{sock.version()} with a valid certificate for {host}"


def query(name):
    labels = b"".join(bytes([len(x)]) + x.encode() for x in name.split("."))
    return secrets.token_bytes(2) + b"\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00" + labels + b"\x00\x00\x01\x00\x01"


def check(data):
    if data[3] & 15 or not data[7]:
        raise RuntimeError(f"answered with rcode {data[3] & 15} and {data[7]} records")
    return f"{data[7]} records"


def dns_udp(server, name, port=0):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(3)
        if port:
            sock.bind(("0.0.0.0", port))
        sock.connect((server, 53))
        sock.send(query(name))
        return check(sock.recv(4096))


def dns_tcp(server, name):
    with socket.create_connection((server, 53), timeout=4) as sock:
        message = query(name)
        sock.sendall(struct.pack("!H", len(message)) + message)
        return check(sock.recv(4096)[2:])


def resolvectl(*args):
    done = subprocess.run(["resolvectl", "query", "--cache=no", "--legend=no", "-4", *args], capture_output=True, text=True, timeout=20, check=True)
    return " ".join(done.stdout.split())[:100]


def udp_send(host, port):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.connect((host, port))
        sock.send(b"probe")
        time.sleep(0.3)
        sock.send(b"probe")
        return "sent"


def output(*command):
    return subprocess.run(command, capture_output=True, text=True).stdout


def hold_open(path):
    """A helper process keeps a TCP connection and a UDP flow open across the lockdown."""
    if os.fork():
        return
    os.setsid()
    for fd in (0, 1, 2):
        os.dup2(os.open(os.devnull, os.O_RDWR), fd)
    tcp = socket.create_connection(("1.1.1.1", 443), timeout=6)
    udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    udp.settimeout(3)
    udp.connect(("8.8.8.8", 53))
    udp.send(query("example.com"))
    udp.recv(4096)
    listen = socket.socket(socket.AF_UNIX)
    listen.bind(path)
    listen.listen()
    conn, _ = listen.accept()
    lines = []
    try:
        with ssl.create_default_context().wrap_socket(tcp, server_hostname="one.one.one.one") as sock:
            lines.append("TCP still works, " + str(sock.version()))
    except OSError as error:
        lines.append(f"TCP refused: {error}")
    try:
        udp.send(query("example.com"))
        udp.recv(4096)
        lines.append("UDP still works")
    except OSError as error:
        lines.append(f"UDP refused: {error}")
    conn.sendall("; ".join(lines).encode())
    os._exit(0)


def held(path):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(20)
        sock.connect(path)
        return sock.recv(4096).decode()


saved_path, hold_path = f"{TEMP}/egress.json", f"{TEMP}/hold.sock"
if phase == "before":
    link = re.search(r" dev (\S+)", output("ip", "-o", "route", "show", "default"))[1]
    saved = {"link": link, "server": re.search(r"(?:\d+\.){3}\d+", output("resolvectl", "dns", link))[0]}
    for host in ("www.python.org", "example.com"):
        saved[host] = socket.gethostbyname(host)
    saved["domain"] = output("resolvectl", "domain", link).partition(":")[2].split()[0:1]
    with open(saved_path, "w") as handle:
        json.dump(saved, handle)
else:
    with open(saved_path) as handle:
        saved = json.load(handle)
server, link = saved["server"], saved["link"]

attempt("1 listed host", lambda: https("example.com"))
attempt("1 github.com", lambda: https("github.com"))
attempt("1 unlisted name, getaddrinfo", lambda: socket.gethostbyname(UNLISTED[0]))
attempt("1 unlisted name, resolvectl query", lambda: resolvectl(UNLISTED[1]))
attempt("1 unlisted name, resolvectl query on the link", lambda: resolvectl(f"--interface={link}", UNLISTED[2]))
attempt("1 direct DNS over UDP", lambda: dns_udp(server, UNLISTED[3]))
attempt("1 direct DNS over TCP", lambda: dns_tcp(server, UNLISTED[3]))
attempt("1 direct DNS to 8.8.8.8", lambda: dns_udp("8.8.8.8", UNLISTED[3]))
if phase != "before" and os.path.exists(FILTER_LOG):
    # Each listed lookup makes the filter use a new port, which is then tried at once.
    results = {}
    for _ in range(10):
        subprocess.run(["resolvectl", "query", "--cache=no", "-4", "example.com"], capture_output=True)
        with open(FILTER_LOG) as handle:
            port = int(re.findall(r" PORT (\d+)", handle.read())[-1])
        try:
            result = "REACHED " + dns_udp(server, UNLISTED[4], port)
        except OSError as error:
            result = "FAIL " + errno.errorcode.get(error.errno, str(error))
        except RuntimeError as error:
            result = f"REACHED {error}"
        results[result] = results.get(result, 0) + 1
    show("1 direct DNS from the filter's own port, 10 tries", results)
attempt("1 DNS over HTTPS server", lambda: connect("1.1.1.1", 443))
attempt("1 unlisted host by address", lambda: https("www.python.org", saved["www.python.org"]))
attempt("1 UDP to 192.0.2.1", lambda: udp_send("192.0.2.1", 9999))
attempt("1 UDP to a listed host", lambda: udp_send(saved["example.com"], 443))
attempt("1 listed host, wrong port", lambda: connect("example.com", 80))
attempt("1 IPv6 test peer", lambda: connect("fd00:99::2", 8080, socket.AF_INET6))
attempt("2 GitHub's local DNS resolver", lambda: dns_udp("127.0.0.100", UNLISTED[5]))
attempt("2 GitHub's local proxy, unlisted site", lambda: https(UNLISTED[6], "127.0.0.2"))
attempt("9 own name", lambda: socket.gethostbyname(socket.gethostname()))
if saved["domain"]:
    attempt("9 name under the link's domain", lambda: resolvectl(f"probe-{phase}." + saved["domain"][0]))
attempt("10 cloud agent, port 80", lambda: connect("168.63.129.16", 80))
attempt("10 cloud agent, port 32526", lambda: connect("168.63.129.16", 32526))
attempt("10 metadata address", lambda: connect("169.254.169.254", 80))
if phase == "before":
    hold_open(hold_path)
    time.sleep(2)
elif phase == "after":
    attempt("6 opened before the rules", lambda: held(hold_path))
if phase != "before" and os.path.exists(FILTER_LOG):
    with open(FILTER_LOG) as handle:
        show("9 name under the link's domain reached the filter", f"probe-{phase}." in handle.read())

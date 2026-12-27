"""Fetches the program recorder's report. Usage: ask.py <label> [name ...]"""
import json, socket, sys

label = sys.argv[1]
with socket.socket(socket.AF_UNIX) as sock:
    sock.settimeout(10)
    sock.connect("/run/builds-probe/programs.sock")
    data = b""
    while block := sock.recv(65536):
        data += block
report = json.loads(data)
programs = report.pop("programs")
print(f"RESULT|programs|{label}|{json.dumps(report)}")
for name in sys.argv[2:]:
    print(f"RESULT|programs|{label}: count of {name!r}|{programs.get(name, 0)}")
top = sorted(programs.items(), key=lambda item: -item[1])[:8]
print(f"RESULT|programs|{label}: most used|{top}")

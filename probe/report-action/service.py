"""Root service: anyone may connect, it sends one report and reads nothing."""
import json, os, resource, socket

PATH = "/run/builds-probe/report.sock"
server = socket.socket(socket.AF_UNIX)
server.bind(PATH)
os.chmod(PATH, 0o666)
server.listen(16)
while True:
    client, _ = server.accept()
    with client:
        client.settimeout(2)
        report = {
            "uid": os.getuid(),
            "value": "made-up-value-4711",
            "memory_kb": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
        }
        try:
            client.sendall(json.dumps(report).encode())
        except OSError:
            pass

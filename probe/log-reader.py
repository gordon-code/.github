"""Root service: keeps reading the containers' log pipes once Docker is gone, and throws the text away."""
import glob, os, select, subprocess, sys, time

# While Docker runs, it has to get every line itself.
while subprocess.run(["/usr/bin/pgrep", "-x", "dockerd"], stdout=subprocess.DEVNULL).returncode == 0:
    time.sleep(0.2)
poll = select.poll()
paths = set()
for container in sys.argv[1:]:
    for base in ("/run/docker", "/run/containerd"):
        paths.update(glob.glob(f"{base}/**/*{container}*/**/*-std*", recursive=True))
for path in sorted(paths):
    # Read and write, so that the pipe never reports "no writer".
    poll.register(os.open(path, os.O_RDWR | os.O_NONBLOCK), select.POLLIN)
    print("reading", path, flush=True)
total = shown = 0
while True:
    for fd, _ in poll.poll():
        try:
            total += len(os.read(fd, 65536))
        except BlockingIOError:
            pass
    if total - shown > 100_000:
        shown = total
        print("bytes", total, flush=True)

"""Times the hashing of every tracked file. Usage: hash.py <checkout> <label>"""
import hashlib, os, subprocess, sys, time

root, label = sys.argv[1:3]
listed = subprocess.run(["git", "-c", f"safe.directory={root}", "-C", root, "ls-files", "-z"], capture_output=True, check=True).stdout
files = [os.path.join(os.fsencode(root), name) for name in listed.split(b"\0") if name]


def stat_all():
    return sum(os.lstat(path).st_size for path in files)


def hash_all():
    total = 0
    for path in files:
        if os.path.islink(path) or not os.path.isfile(path):
            continue
        digest = hashlib.sha256()
        with open(path, "rb") as handle:
            while block := handle.read(1 << 20):
                digest.update(block)
                total += len(block)
    return total


def timed(function):
    started = time.monotonic()
    result = function()
    return result, time.monotonic() - started


for state in ("cold", "warm"):
    if state == "cold":
        os.sync()
        with open("/proc/sys/vm/drop_caches", "w") as handle:
            handle.write("3")
    _, stat_time = timed(stat_all)
    size, hash_time = timed(hash_all)
    mib = size / 2**20
    print(f"RESULT|hash|{label} {state}|{len(files)} files, {mib:.0f} MiB, stat {stat_time:.2f} s, hash {hash_time:.2f} s, {mib / hash_time:.0f} MiB/s", flush=True)

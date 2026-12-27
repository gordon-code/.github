#!/usr/bin/python3 -I
"""Runs a step's script inside a Landlock sandbox. Used as `shell: /usr/local/bin/probe-sandbox [--read DIR] [--write DIR] {0}`."""
import ctypes, os, pwd, struct, sys, tempfile

libc = ctypes.CDLL(None, use_errno=True)
CREATE, ADD, RESTRICT = 444, 445, 446
# Access rights, in the kernel's order.
EXECUTE, WRITE_FILE, READ_FILE, READ_DIR = 1, 2, 4, 8
IOCTL_DEV = 1 << 15
ALL_FS = (1 << 16) - 1
READ = EXECUTE | READ_FILE | READ_DIR
FILE_ONLY = EXECUTE | WRITE_FILE | READ_FILE | (1 << 14) | IOCTL_DEV
SCOPE_ABSTRACT_SOCKET, SCOPE_SIGNAL = 1, 2
LOG_NEW_EXEC_ON = 2


def stop(message):
    print(f"::error title=Sandbox::{message}")
    sys.exit(1)


def call(number, *args):
    result = libc.syscall(number, *args)
    if result < 0:
        stop(f"system call {number} failed: {os.strerror(ctypes.get_errno())}")
    return result


def main():
    args, reads, writes = sys.argv[1:], [], []
    home = pwd.getpwuid(os.getuid()).pw_dir
    while len(args) > 1:
        kind, path = args[0], args[1]
        if kind not in ("--read", "--write"):
            break
        path = home + path[1:] if path.startswith("~/") else path
        (reads if kind == "--read" else writes).append(path)
        args = args[2:]
    script = args[0]
    checkout = os.environ["GITHUB_WORKSPACE"]
    private = tempfile.mkdtemp(prefix="sandbox-", dir="/tmp")
    version = libc.syscall(CREATE, None, 0, 1)
    if version < 6:
        stop(f"Landlock version {version} is too old")

    rules = call(CREATE, struct.pack("QQQ", ALL_FS, 0, SCOPE_ABSTRACT_SOCKET | SCOPE_SIGNAL), 24, 0)

    def allow(path, access):
        try:
            fd = os.open(path, os.O_PATH | os.O_CLOEXEC)
        except FileNotFoundError:
            return
        if not os.path.isdir(path):
            access &= FILE_ONLY
        call(ADD, rules, 1, struct.pack("=Qi", access, fd), 0)
        os.close(fd)

    for path in ("/usr", "/bin", "/sbin", "/lib", "/lib64", "/etc", "/opt", "/proc", "/sys/devices/system/cpu", "/sys/fs/cgroup",
                 "/run/systemd/resolve", script, *reads):
        allow(path, READ)
    for path in ("/dev/null", "/dev/zero", "/dev/full", "/dev/random", "/dev/urandom", "/dev/tty", "/dev/ptmx", "/dev/pts", "/dev/shm"):
        allow(path, ALL_FS)
    for path in (checkout, private, *writes):
        allow(path, ALL_FS)

    if libc.prctl(38, 1, 0, 0, 0):  # no new privileges
        stop("could not turn off new privileges")
    # Newer versions can write refusals to the kernel's audit log, which shows the folders a tool needs.
    call(RESTRICT, rules, LOG_NEW_EXEC_ON if version >= 7 else 0)

    parent = f"/proc/{os.getppid()}/environ"
    try:
        os.close(os.open(parent, os.O_RDONLY))
    except PermissionError:
        pass
    else:
        stop("a process outside the sandbox can still be read")

    remove = {"SSH_AUTH_SOCK", "DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR", "DOCKER_HOST", "ACTIONS_RUNTIME_TOKEN", "GITHUB_ENV",
              "GITHUB_PATH", "GITHUB_OUTPUT", "GITHUB_STATE", "GITHUB_STEP_SUMMARY"}
    env = {k: v for k, v in os.environ.items() if k not in remove and not k.startswith("ACTIONS_ID_TOKEN_REQUEST")}
    env["TMPDIR"] = private
    os.closerange(3, 4096)
    os.execve("/usr/bin/bash", ["bash", "--noprofile", "--norc", "-eo", "pipefail", script], env)


main()

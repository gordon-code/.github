# gordon-code/.github

Default community health files for this organization, and shared GitHub Actions.

## `lockdown-runner`

Makes it harder for third-party code in a GitHub Actions job to steal secrets from the runner's memory or to become root.

### Use

Put it after trusted tool setup. Use long-lived keys right after it, before any third-party code runs.

Use the key in a `run:` step, as below. An action with a post step, such as `actions/create-github-app-token`, gets the key again at the end of the job, after third-party code has run.

An action from another repository can also have a pre step. GitHub runs it at the start of the job, before the lockdown, even if the action is listed after it. Use such an action only if you trust it, or put it in another job.

```yaml
steps:
  - uses: actions/checkout@<commit SHA> # version
    with:
      persist-credentials: false
  - uses: actions/setup-node@<commit SHA> # version

  - uses: gordon-code/.github/actions/lockdown-runner@<commit SHA> # version

  - name: Use the long-lived key
    run: ./scripts/mint-short-lived-token.sh
    env:
      PRIVATE_KEY: ${{ secrets.PRIVATE_KEY }}

  - run: npm ci
  - run: npm test
```

Pin it to a full commit SHA. It has no inputs. Use it once per job: a second use fails, because `sudo` is gone. Don't run it with `background: true` or inside `parallel`, because other steps could then run before it has finished.

It is tested every week on the GitHub-hosted `ubuntu-24.04` and `ubuntu-26.04` runners. When no containers are running, it takes up to 2 seconds on 26.04, and usually 3 to 10 seconds on 24.04, sometimes longer. It only works on GitHub-hosted Linux runners, and not on `ubuntu-slim`, which runs in a container. On a self-hosted runner it normally stops the job, because the runner is set up differently there, and the changes it made before that stay on the machine.

### What it does

| Change | Effect for the rest of the job |
|---|---|
| Sets `kernel.yama.ptrace_scope` to 3 | No process, even root, can open another process's memory in `/proc`. Root can't undo it without a reboot. |
| Turns off core dumps | Crashing a process no longer leaves a readable copy of its memory. |
| Closes the .NET diagnostics files in `/tmp` | The runner is a .NET program, and these files let any process of the same user control it. |
| Stops Docker, containerd and Podman's root service | Docker no longer works, through any address or any connection already open. It would otherwise give root. |
| Stops root services that a job doesn't need, and all system timers | Services such as `cron`, `ssh`, `snapd` and `polkit` no longer run and can't be started again. The job fails if it finds a root service or an open socket in `/run` that it doesn't know. [The full lists](actions/lockdown-runner/README.md) are in the action's folder. |
| Gives the runner's own files and the program that starts the runner to root, and locks their folders in place | The rest of the job can't change the programs that run it, or put others in their place, except through files that are already open. The images let the job's user write to them. The runner's log folder, `_diag`, stays writable, because the runner writes there during the job. |
| Stops `fusermount3`, `fusermount` and `ntfs-3g` from running as root | They no longer have the root rights that a mount visible to the whole job needs. On the images, `fusermount3` runs as root for every user, and on Ubuntu 26.04 `ntfs-3g` does too. `mount`, `umount` and, on some machines, `mount.cifs` still do, but let users mount only what `/etc/fstab` allows. |
| Makes `/usr`, `/opt` and `/var/lib/gems` read-only | The rest of the job can't add or change anything there, except through files and folders that are already open. The images let every user write to hundreds of thousands of files and folders there, including `/usr/share`, `/usr/local/bin` and the folder that lists D-Bus system services. |
| Empties `/etc/sudoers.d/runner` | `sudo` no longer works. |

For the runner's own files, the program that starts it, `/usr` and `/opt`, the self-test shows that the write access existed and is gone. For `/var/lib/gems`, where Ubuntu 24.04 leaves a few files writable, it shows that a writable folder added by the test is closed. For `fusermount3`, and for `ntfs-3g` on Ubuntu 26.04, it shows only that they ran as root for every user and no longer do. For a separate `fusermount`, it shows that a copy added by the test no longer does. It doesn't show whether any of that access could have been used, for example to get root.

Programs that the action runs as root are called by their full path. `sudo` otherwise looks in `/usr/local/bin`, where the images let every user write, before `/usr/bin`, so an earlier step's program with the same name would run instead. The job fails if one of these programs is missing, or if it or a folder on the way to it isn't owned by root or is writable by a group or everyone.

It checks each change and fails the job unless it can tell that the change worked. A change to the runner image can therefore stop a job until the action is fixed or removed. If it fails, is cancelled, or is skipped because an earlier step failed, post steps and steps with a condition such as `if: always()` still run, without the full protection, so don't use keys there. Don't set `continue-on-error` on it.

### What it does not protect

- **Secrets that third-party code can reach directly.** That means secrets you pass to it, and secrets used in any step after it has run. It shares a user with every other step, so it can tamper with the commands and actions they use.
- **Anything that ran before it,** including background steps that are still running, and pre steps and Docker image builds of actions listed later. Earlier code may already have read memory or changed the machine. Files and folders it already has open stay open, including the runner's debugger pipes and program files, and anything in the read-only folders. Files there also stay writable through links or mounts it made somewhere else. Root processes it started keep running, unless they are in a service that the action stops.
- **The lockdown itself, from code that ran before it.** Full paths only stop programs with the same name in another folder. Earlier code could use `sudo`, so it may have replaced the real programs, the libraries they load or the settings of `sudo`. It could also change the action's own files, or set variables such as `LD_PRELOAD` that affect the action's script itself, which doesn't run as root. System services have `/usr/local/bin` in their search list too, and can start programs from there as root, also during and after the lockdown. Docker and containerd can do so until they have stopped.
- **Tokens on disk**, such as `docker login` or the credentials `actions/checkout` keeps by default.
- **Environment variables of running steps.** Processes of the same user can still read them in `/proc`.
- **Publishing identity.** A job with `id-token: write` lets any of its steps get an identity token. Build and publish in separate jobs instead.
- **Outgoing connections.** It doesn't limit them.
- **Root programs that it keeps or can't see.** The [allowed services](actions/lockdown-runner/README.md#what-stays) still run as root. It doesn't look for root processes outside a system service, or for sockets outside `/run`, except those of .NET diagnostics and container daemons. It doesn't change the user's groups either.
- **The runner's other files.** Its logs, including one in `/opt` that is open during the job, its work folder with the downloaded actions, and its temporary files still belong to the job's user, because the runner and the steps write there. The runner's processes run as that user too, so later steps can stop them.
- **Code that gets root back.** Some tools give root back. The Nix installer does so unless `trust-runner-user` is `false`. Root can still reach memory, for example by turning core dumps on again, and can undo the protection of the runner's files and the read-only folders.

So it blocks scripts that look for secrets by opening the runner's memory in `/proc`. It does not stop code written to get around it. For that, keep the secret in a separate job.

### What stops working

Steps after it, and the post steps of actions used before it, can't use `sudo`, Docker, `gdb`, `strace` or core dumps. New FUSE mounts that go through `fusermount3` don't work either, for example with `sshfs` or `rclone mount`, some AppImages may not start, and `fusermount3 -u` can't unmount an earlier mount. Do that work before it, or in another job.

The runner can't update its own programs during the job.

Scheduled jobs, SSH logins to the runner, `snap`, and anything that asks `polkit` for permission stop working too. If an earlier step started a root service such as nginx, or a database with a socket in `/run` such as MySQL or PostgreSQL, the action fails and names it. Stop it first, or use another job.

Nothing can add to or update the tools in `/usr`, `/opt` and `/var/lib/gems` after it. That includes:

- `apt`, `npm install --global` and `pipx install`
- setup actions that save a tool in `/opt/hostedtoolcache` or, for .NET, `/usr/share/dotnet`
- `corepack enable`
- `pip install` into the Python from `actions/setup-python`; use a virtual environment instead
- additions to the preinstalled Android SDK, vcpkg, Ruby or Conda

Do this before it, or install into the home folder. For npm, set `NPM_CONFIG_PREFIX="$HOME/.local"`.

Disks and other mounts below these folders disappear from view. Mount them somewhere else.

Don't use it in a job with `services:` or `container:`. It stops the service containers, and it can't run inside a job container. Don't use it in a job with `snapshot:` either, because the custom image could keep its changes.

### Remove it

Delete the step or revert the commit that added it. Each GitHub-hosted job gets a new machine, so nothing carries over, unless a job saved its machine as a custom image.

## Working on this repo

Run `prek install` once, so that each commit runs the hooks in `prek.toml`. Every pull request runs them too.

After changing a `uses:` line in a workflow, run `gh actions-lock` (from the `github/gh-actions-lock` extension) and commit `.github/workflows/actions.lock` with it.

The self-test runs weekly and opens an issue when it fails on `main`. GitHub turns off scheduled workflows in a public repo after 60 days without activity. If that happens, turn it on again in the Actions tab.

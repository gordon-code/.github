# gordon-code/.github

Default community health files for this organization, and shared GitHub Actions.

## `lockdown-runner`

Makes it harder for third-party code in a GitHub Actions job to steal secrets from the runner's memory or to become root.

### Use

Put it after trusted tool setup. Use long-lived keys right after it, before any third-party code runs.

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

Pin it to a full commit SHA. It has no inputs.

It works on GitHub-hosted Ubuntu runners and is tested on `ubuntu-24.04` and `ubuntu-26.04`. Don't use it on a self-hosted runner that is reused between jobs, because its changes stay on the machine.

### What it does

| Change | Effect for the rest of the job |
|---|---|
| Sets `kernel.yama.ptrace_scope` to 3 | No process, even root, can attach to another process or open its memory. Only a reboot undoes it. |
| Turns off core dumps | Crashing a process no longer leaves a readable copy of its memory. |
| Removes the .NET diagnostics files in `/tmp` | The runner is a .NET program, and these files let any process of the same user control it. |
| Closes the Docker and containerd sockets | Docker no longer works. It would otherwise give root. |
| Empties `/etc/sudoers.d/runner` | `sudo` no longer works. |

It then checks each change and fails the job if one is missing. A change to the runner image can therefore stop a job until the action is fixed or removed.

### What it does not protect

- **Secrets you give to third-party code**, or to any step that runs after it. That code runs as the same user, so it can change `PATH`, git hooks or the files of later actions.
- **Anything that ran before it.** Earlier code may already have read memory or changed the machine.
- **Tokens on disk**, such as `docker login` or the credentials `actions/checkout` keeps by default.
- **Environment variables of running steps.** Processes of the same user can still read them in `/proc`.
- **Publishing identity.** With `id-token: write`, every step in the job can request a token. Build and publish in separate jobs instead.
- **Outgoing connections.** It doesn't limit them.
- **A determined attacker looking for root.** Hosted images leave some system folders writable by everyone, and other tools can give root back. The Nix installer does so unless `trust-runner-user` is `false`.

### What stops working

Steps after it can't use `sudo`, Docker, `gdb`, `strace` or core dumps. Do that work before it, or in another job.

Jobs with `services:` still pass, but the runner logs warnings because it can't remove the containers at the end. The action does not support jobs with `container:`.

### Remove it

Delete the step or revert the commit that added it. Each GitHub-hosted job gets a new machine, so nothing carries over.

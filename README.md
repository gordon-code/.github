# gordon-code/.github

Default community health files for this organization, and shared GitHub Actions.

## `lockdown-runner`

Makes it harder for third-party code in a GitHub Actions job to steal secrets from the runner's memory or to become root.

### Use

Put it after trusted tool setup. Use long-lived keys right after it, before any third-party code runs.

Use the key in a `run:` step, as below. An action with a post step, such as `actions/create-github-app-token`, gets the key again at the end of the job, after third-party code has run.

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

It is tested on the GitHub-hosted `ubuntu-24.04` and `ubuntu-26.04` runners and takes under a second. It does not support `ubuntu-slim`, which runs in a container. Don't use it on a self-hosted runner that is reused between jobs, because its changes stay on the machine.

### What it does

| Change | Effect for the rest of the job |
|---|---|
| Sets `kernel.yama.ptrace_scope` to 3 | No process, even root, can attach to another process or open its memory in `/proc`. Only a reboot undoes it. |
| Turns off core dumps | Crashing a process no longer leaves a readable copy of its memory. |
| Closes the .NET diagnostics files in `/tmp` | The runner is a .NET program, and these files let any process of the same user control it. |
| Closes the Docker and containerd sockets | Docker no longer works. It would otherwise give root. |
| Empties `/etc/sudoers.d/runner` | `sudo` no longer works. |

It then checks each change and fails the job if one is missing. A change to the runner image can therefore stop a job until the action is fixed or removed.

### What it does not protect

- **Secrets that third-party code can reach directly.** That means secrets you pass to it, and secrets used in any step after it has run. It shares a user with every other step, so it can tamper with the commands and actions they use.
- **Anything that ran before it.** Earlier code may already have read memory or changed the machine.
- **Tokens on disk**, such as `docker login` or the credentials `actions/checkout` keeps by default.
- **Environment variables of running steps.** Processes of the same user can still read them in `/proc`.
- **Publishing identity.** A job with `id-token: write` lets any of its steps get an identity token. Build and publish in separate jobs instead.
- **Outgoing connections.** It doesn't limit them.
- **The runner's own program files.** The job's user can write to them, so code written for this can change the runner itself and reach its memory.
- **Code that gets root back.** Hosted images leave folders such as `/usr/share` and `/opt` writable by everyone, and some tools give root back. The Nix installer does so unless `trust-runner-user` is `false`. Root can still reach memory, for example by turning core dumps on again.

So it stops common attacks, such as scripts that search the runner's memory for secrets. It does not stop code written to get around it. For that, keep the secret in a separate job.

### What stops working

Steps after it can't use `sudo`, Docker, `gdb`, `strace` or core dumps. Do that work before it, or in another job.

Jobs with `services:` still pass, but the runner logs warnings because it can't remove the containers at the end. The action does not support jobs with `container:`.

### Remove it

Delete the step or revert the commit that added it. Each GitHub-hosted job gets a new machine, so nothing carries over.

# Services and sockets in `lockdown-runner`

This page lists the root services and sockets that the action closes and keeps. How to use the action, and everything else it does, is in the [main README](../../README.md#lockdown-runner).

## What stops

The runner images start root services that a job doesn't need. The action stops the ones below that are present, and masks them until the machine restarts, so that nothing can start them again. It also masks any preinstalled D-Bus system service target outside the allowed list, and removes the files of stopped sockets.

| Purpose | Units |
|---|---|
| Containers (stopped, not masked) | `docker`, `containerd`, `podman` |
| Scheduled work | `cron`, `unattended-upgrades`, `apport-autoreport.path`, all active system timers, and any non-allowed service a loaded timer started (stopped, not masked) |
| Logins | `ssh`, `sshd-unix-local.socket`, `sshd-vsock.socket`, `getty@*` and its other name `autovt@*`, `serial-getty@*`, `accounts-daemon` |
| Permissions | `polkit`, `polkit-agent-helper.socket` |
| Packages and firmware | `snapd`, `lxd-installer.socket`, `packagekit`, `fwupd` |
| Hardware and disks | `ModemManager`, `multipathd`, `iscsid`, `udisks2`, `upower`, `acpid` and `acpid.path`, `irqbalance`, `haveged` |
| Virtual machine tools | `hv-*-daemon`, such as `hv-kvp-daemon`, `open-vm-tools`, `vgauth` |
| Network extras | `netavark-dhcp-proxy`, `networkd-dispatcher`, `avahi-daemon`, `rpcbind`, `wpa_supplicant` |
| systemd helpers | `systemd-ask-password.socket` and `systemd-ask-password@*`, `systemd-creds.socket` and `systemd-creds@*`, `systemd-factory-reset.socket` and `systemd-factory-reset@*`, `systemd-fsckd`, `systemd-importd`, `systemd-machined`, `systemd-mountfsd`, `systemd-nsresourced`, `systemd-timedated` |
| Other | `php*-fpm`, `rsyslog` and `syslog.socket`, `chrony`, `uuidd` |

Where a service also has a socket unit of the same name, that stops too. The system journal still works without `rsyslog`. Without `chrony`, nothing corrects the clock during the rest of the job, unless `systemd-timesyncd` runs.

## What stays

| Allowed root services | Why |
|---|---|
| `systemd-journald`, `systemd-logind`, `systemd-tmpfiles-clean`, `systemd-udevd`, `systemd-userdbd` | The system's log, logins, temporary files, devices and users |
| `systemd-hostnamed`, `systemd-networkd`, `systemd-resolved`, `systemd-timesyncd` | The machine's name, network and clock |
| `dbus`, `dbus-broker` | Messages between system services |
| `hosted-compute-agent`, `walinuxagent` | Connect the machine to GitHub and Azure |
| `egress-dns-resolver`, `egress-outbound-proxy` | GitHub's own network services, on some machines |

| Allowed sockets in `/run` | Owner |
|---|---|
| `/run/dbus/system_bus_socket` | D-Bus |
| `/run/dhcpcd/*.unpriv.sock` | `dhcpcd` (unprivileged status socket) |
| `/run/systemd/notify` | systemd |
| `/run/systemd/journal/dev-log`, `socket`, `stdout`, and `io.systemd.journal` | The system journal |
| `/run/systemd/io.systemd.{Hostname,Login,ManagedOOM,Manager,Network}` | systemd and its allowed services |
| `/run/systemd/{netif,resolve.hook}/io.systemd.Network` | `systemd-networkd` |
| `/run/systemd/resolve/io.systemd.Resolve` and `io.systemd.Resolve.Monitor` | `systemd-resolved` |
| `/run/systemd/userdb/io.systemd.{DropIn,DynamicUser,Multiplexer}` | `systemd-userdbd` and systemd |
| `/run/udev/io.systemd.Udev` | `systemd-udevd` |
| Those in `/run/user/<user ID>` that belong to the job's user | The user's own services |

Other `systemd-*` services, such as `systemd-machined`, aren't allowed.

## When it fails

After stopping the services, the action checks what is left. It fails the job and names each one it finds:

- **A root service that isn't allowed.** A service counts if it is set to run as root, or if one of its processes does. One that finished its work at boot doesn't count, unless it left a root process running.
- **A system timer that is still active.**
- **A socket in `/run` that isn't allowed and that the job's user can write to.** That covers access for everyone, through one of the user's groups, or through an ACL. A socket in a folder that the user can't enter doesn't count.

It also fails if it can't stop or mask a service, or can't list the services or sockets.

The check recognizes services by name and sockets by path. It can't tell whether an earlier step gave its own service an allowed name. For D-Bus, it masks `SystemdService=` targets in `/usr/share/dbus-1/system-services/`; it doesn't inspect D-Bus services that start directly through `Exec=` without a systemd unit. It doesn't look at sockets outside `/run`, sockets without a file, or network ports.

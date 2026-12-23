# Docs

Start with the [README](../README.md). These pages are the detail behind it.

| Page | What it answers |
| --- | --- |
| [Design decisions](design-decisions.md) | Why one settings file, two resolvers, one TLS port per app, a guard in front of Docker's ports, automatic updates. What each decision costs. |
| [Backups and restore](backups-and-restore.md) | What is backed up, how an archive is verified, what the weekly drill proves, where copies go, how to add a set, how to restore one set or a whole server. |
| [Monitoring and alerts](monitoring-and-alerts.md) | The layers, the one notifier and its rules, every category of the daily health check, the dead-man switch, how to add a check. |
| [Past failures](past-failures.md) | Eleven things that went wrong on a real home server, and the change each one led to. |
| [The operator charter](operator-charter.md) | The optional AI operator: what wakes it, its priorities, the lines it does not cross, how to stop it. |

Closer to the code:

- [`homelab.conf.example`](../homelab.conf.example): every setting, with a comment.
- [`_host/etc/homelab/backups.conf`](../_host/etc/homelab/backups.conf): the backup list, with every key explained in its header.
- [`_host/MANIFEST`](../_host/MANIFEST): every host file this repository owns.
- Each script in [`_host/usr/local/sbin/`](../_host/usr/local/sbin) starts with what it does, its options and its exit codes.
- Each stack's `docker-compose.yml` starts with what its first start needs and how it is updated.
- [`tests/`](../tests) and [`ci/`](../ci): the test suite, the static checks and the end-to-end steps.

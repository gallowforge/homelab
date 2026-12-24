# homelab

A home server kept as code: every service is backed up and verified each night, restored in a drill each week, and watched by alerts that fire once per problem.

[![CI](https://img.shields.io/github/actions/workflow/status/gallowforge/homelab/ci.yml?branch=main&style=flat&label=CI)](https://github.com/gallowforge/homelab/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/gallowforge/homelab?style=flat&label=release)](https://github.com/gallowforge/homelab/releases)
[![Licence](https://img.shields.io/github/license/gallowforge/homelab?style=flat&label=licence)](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/hero-dark.webp">
  <source media="(prefers-color-scheme: light)" srcset="docs/readme/hero-light.webp">
  <img src="docs/readme/hero-dark.webp" width="1280" alt="A terminal session: the drift check ends with RESULT: no drift, the backup writes and verifies seven sets, the restore drill passes all seven, and the health check reports all healthy.">
</picture>

[Quickstart](#quickstart) · [Make it yours](#make-it-yours) · [How it is tested](#how-it-is-tested) · [Backups and restore](docs/backups-and-restore.md) · [Monitoring and alerts](docs/monitoring-and-alerts.md) · [Design decisions](docs/design-decisions.md) · [Operator charter](docs/operator-charter.md)

The session above is real output on synthetic data. `make demo` runs it on your machine with no root, no Docker and no network.

## The problem

A home server collects jobs that nobody else in the house will do. It answers DNS for every device, holds the password vault and syncs the notes. Then it runs untouched for months, and the failures that matter are the quiet ones:

- the backup job that stopped, or that writes an archive nobody can restore
- the file fixed by hand on the server one night and forgotten
- the alert that fired two hundred times, was muted, and then stayed silent for the real outage

This repository is how one such server is run. It comes down to four rules, each enforced by a script and each covered by tests.

| Rule | What enforces it |
| --- | --- |
| A backup counts only after it is verified. | `homelab-backup` opens every archive it wrote and checks the members it must contain. Older archives are pruned only after that, and never the newest three. A set that fails keeps everything it had. |
| A backup counts only after it was restored. | `homelab-restore-drill` restores the newest archive of every set into RAM each week and proves the copy is usable: SQLite integrity, row counts next to the live count, key files identical to live, the repository bundle cloned. |
| One problem is one alert. | `homelab-notify` sends one push when a problem appears, stays quiet while it lasts, and sends one all-clear when it is gone. |
| The repository says what is installed. | `_host/install.sh` compares every host file with the repository and prints the difference. `--apply` installs only from committed files. |

Everything that differs from one house to the next is in one settings file, [`homelab.conf.example`](homelab.conf.example). No script, unit or compose file has an address, a name or an account baked in.

## See it work

A secret file becomes readable by everyone. The daily health check finds it and sends one alert. Run again, the problem is still listed but nothing more is sent. After the fix, one all-clear. The last command prints what the webhook endpoint received: two messages.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/alert-dark.webp">
  <source media="(prefers-color-scheme: light)" srcset="docs/readme/alert-light.webp">
  <img src="docs/readme/alert-dark.webp" width="1280" alt="A terminal session: a file mode is changed to 644, homelab-health reports the problem and sends one alert, a second run suppresses the repeat, the mode is fixed, the next run sends the all-clear, and the endpoint log holds exactly two messages.">
</picture>

A script is edited by hand on the server. The drift check shows the changed line. `--apply` refuses to install while the repository itself has uncommitted changes, then puts the committed file back and keeps the old one.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/drift-dark.webp">
  <source media="(prefers-color-scheme: light)" srcset="docs/readme/drift-light.webp">
  <img src="docs/readme/drift-dark.webp" width="1280" alt="A terminal session: a line is appended to an installed script, install.sh prints the diff and RESULT: DRIFT, install.sh --apply refuses while the repository has uncommitted changes, then installs the committed file and the next check ends with RESULT: no drift.">
</picture>

In these sessions `$ROOT` is a throwaway directory that stands in for `/`, and `$ALERTS` is the log of a stand-in webhook endpoint. The scripts are the ones in [`_host/`](_host), unchanged. [`scripts/readme-demo.sh`](scripts/readme-demo.sh) captures the sessions and [`scripts/readme-visuals.sh`](scripts/readme-visuals.sh) renders them.

## Where it runs

This is the public copy of the configuration of one home server: an x86-64 machine with 8 cores and 16 threads, 32 GB of memory and NVMe storage, on a rolling-release distribution. Its root file system is encrypted and unlocks from the TPM, so it boots unattended, and sleep is disabled on purpose.

The copy carries the part that is useful to anyone and leaves the rest out. Both columns were measured, not remembered.

| | On that server | In this copy |
| --- | --- | --- |
| Containers | 18 | 7, one per stack |
| Backup sets, verified nightly | 12 | 7 |
| Sets restored by the weekly drill | 12 of 12 | 7 of 7 |
| Timers | 22 | 9 |
| Alert conditions | 80 in 18 categories | 54 in 17 categories |

The seven stacks: [AdGuard Home](adguard) (the house's DNS), [Caddy](caddy) (the TLS front door), [Vaultwarden](vaultwarden) (passwords), [CouchDB](couchdb) (notes sync), [Uptime Kuma](uptime-kuma) (endpoint probes), [Watchtower](watchtower) (image updates) and, optionally, [Home Assistant](homeassistant).

## Why it is built this way

```mermaid
flowchart LR
  subgraph house[Home network]
    devices[Phones, laptops, TV]
    router[Router: second resolver]
  end
  subgraph server[The server]
    dns[AdGuard Home: first resolver]
    door[Caddy: one name, one TLS port per app]
    apps[Vaultwarden, CouchDB, Uptime Kuma, Home Assistant]
    backup[homelab-backup: nightly, verified]
    drill[homelab-restore-drill: weekly]
    health[homelab-health: daily, 17 categories]
    notify[homelab-notify: one alert, one all-clear]
  end
  outside[Outside dead-man switch]
  person[You]
  devices --> dns
  devices --> router
  router -->|asks the server first| dns
  devices --> door --> apps
  apps --> backup --> drill
  backup --> health
  drill --> health
  health --> notify --> person
  server -.->|heartbeat| outside -.-> person
```

- **One list of what is backed up.** [`backups.conf`](_host/etc/homelab/backups.conf) is read by the backup engine, the restore drill and the health check. A set you add there is written, verified, drilled and watched without touching a script.
- **The failure paths are tested.** The suite breaks things on purpose: a database that cannot be read, an archive that lost a member, a notifier endpoint that is down, a settings file with a typo. See [How it is tested](#how-it-is-tested).
- **Two resolvers, so DNS survives the server.** DHCP hands out this server first and the router second. The router asks this server first and a public resolver only when the server is silent. A reboot of the server is not an outage for the house. [The reasoning](docs/design-decisions.md#two-resolvers).
- **Docker cannot open a port behind the firewall's back.** Docker publishes ports past the usual host firewall rules. `homelab-docker-guard` fills the one chain Docker reserves for the administrator, so published ports answer the home network and the tailnet and nothing else. [The reasoning](docs/design-decisions.md#the-docker-port-guard).
- **Updates are automatic and come after the backup.** Images update at 05:30, after the verified 05:00 backup, and only once a release is three days old. [The reasoning](docs/design-decisions.md#updates).
- **Optional parts are optional.** The tailnet, push notifications, the dead-man switch, the off-server mirror, Home Assistant and the AI operator are each one setting. With any of them off, the rest installs, checks and reports healthy. A test proves that for each one.
- **Nothing depends on the machine.** No board, distribution, package manager, account name or home path is assumed. The scripts need bash, systemd, Docker with the compose plugin, and a few common tools that `homelab doctor` checks for. Nothing is compiled, so the scripts do not care about the architecture; the temperature and throttling checks switch on only where the kernel or the board offers them. What is proven on which platform is under [Limits](#limits).
- **An AI operator on call, under a written charter.** Optional and off by default. When it is on, an agent session is woken by alerts and once a day, and works inside a [charter](docs/operator-charter.md) that says what wakes it, what it does first, which lines a blanket yes does not move, and the one command that stops it. Every change it makes is a commit with a reason.

## Quickstart

### 1. Try it without a server

Needs bash, git, sqlite3, jq, tar, openssl and python3. Nothing is installed and nothing outside a temporary directory is touched.

```console
$ git clone https://github.com/gallowforge/homelab && cd homelab
$ make demo
```

`make demo` builds a throwaway server in a temporary directory and runs the real scripts in it: the sessions shown above, ending with

```console
RESULT: 6 sessions on synthetic data, nothing outside /tmp touched
```

`make verify` runs the static checks and the whole test suite the same way.

### 2. On a server

Needs a Linux server with systemd, Docker with the compose plugin, git, sqlite3, jq, curl and rsync. This path starts three stacks and ends with a verified backup and a passing restore drill of both data services. It is the path the CI job `e2e` walks on a fresh machine for every commit ([`ci/e2e/`](ci/e2e)).

**Clone it** where it will live, owned by the account that will operate it:

```console
$ sudo install -d -o "$USER" -g "$(id -gn)" /srv/homelab
$ git clone https://github.com/gallowforge/homelab /srv/homelab && cd /srv/homelab
```

**Write the one settings file.** Start from the example and change what is yours:

```console
$ sudo install -D -m 0640 -g "$(id -gn)" homelab.conf.example /etc/homelab/homelab.conf
$ sudoedit /etc/homelab/homelab.conf
```

For a first run without a tailnet or a notification service, these lines are enough (use your own account, name and addresses):

```ini
HOMELAB_OPERATOR=alex
HOMELAB_STACKS="caddy vaultwarden couchdb"
HOMELAB_DOMAIN=homelab.example.com
HOMELAB_TLS=internal
HOMELAB_LAN_IP=192.0.2.10
HOMELAB_LAN_SUBNET=192.0.2.0/24
HOMELAB_DNS_FALLBACK=
HOMELAB_TAILNET=off
HOMELAB_TAILNET_IP=
HOMELAB_NOTIFY=off
HOMELAB_NOTIFY_URL=
HOMELAB_HEARTBEAT_URL=
HOMELAB_MIRRORS=
```

**Install the host files.** The first command creates the state directories and the Docker network, the second installs every script and unit and enables the timers:

```console
$ sudo ./_host/install.sh --bootstrap | tail -n 1
RESULT: bootstrap complete
$ sudo ./_host/install.sh --apply | grep ENABLED
ENABLED homelab-backup.timer (and started)
ENABLED homelab-restore-drill.timer (and started)
ENABLED homelab-health.timer (and started)
ENABLED homelab-netprobe.timer (and started)
ENABLED homelab-docker-guard.service (and started)
$ sudo ./_host/install.sh | tail -n 1
RESULT: no drift
$ homelab doctor
WARN  HOMELAB_NOTIFY=off: alerts reach the journal only
WARN  HOMELAB_HEARTBEAT_URL is empty: nothing outside notices if this server dies
WARN  HOMELAB_MIRRORS is empty: no copy of the backups leaves this server by itself
host  x86_64, Example Linux 1, 4 CPU threads, 31 GB memory
stack caddy vaultwarden couchdb
parts tls: internal | tailnet: off | notify: off | heartbeat: off | mirrors: off | guard: on | agent: off
RESULT: settings OK, 3 warning(s)
```

The warnings name the optional parts that are off. The `host` line describes your machine; this one is the test suite's stand-in.

**Give each stack its secrets**, then start them:

```console
$ (umask 077; printf 'COUCHDB_USER=admin\nCOUCHDB_PASSWORD=%s\n' "$(openssl rand -hex 16)" > couchdb/.env)
$ (umask 077; printf 'DOMAIN=https://homelab.example.com:8452\n' > vaultwarden/.env)
$ homelab up
== caddy
== vaultwarden
== couchdb
```

`homelab up` needs an account that may talk to Docker. Run it with `sudo` if yours may not.

**Take the first backup and restore it:**

```console
$ sudo homelab-backup
homelab-backup 20300101_050000: 4 sets -> /var/backups/homelab
ok   couchdb: couchdb_20300101_050000.tar.gz 4.0K, 6 members, pruned 0
ok   vaultwarden: vaultwarden_20300101_050000.tar.gz 12K, 2 members, users=2, quick_check ok, pruned 0
ok   platform: platform_20300101_050000.tar.gz 128K, 50 members from 9 paths, pruned 0
ok   secrets: secrets_20300101_050000.tar.gz 4.0K, 5 members from 5 paths, pruned 0
backup run OK: 4 sets in 0s
$ sudo homelab-restore-drill
PASS couchdb (0h old): 3 files restored, required members present
PASS vaultwarden (0h old): integrity_check ok, users=2 (live now 2), rsa_key.pem identical to live
PASS platform (0h old): 36 files identical to live, git bundle clones at 57f6145 (57 files, 0 commits behind live)
PASS secrets (0h old): 4 files identical to live
restore drill: 4 passed, 0 failed in 1s (restored copies deleted)
```

This output is from the same steps on the synthetic data the test suite uses. Your sizes, counts and times will differ. The shape will not: four `ok` lines and four `PASS` lines. The timers run the same two programs through their units, nightly and weekly.

**See the whole picture** without sending anything:

```console
$ sudo homelab-health --dry-run
  mirror: off (HOMELAB_MIRRORS is empty and nothing pulls): the archives exist on this disk only
all healthy (17 categories checked)
```

From here: add the other stacks to `HOMELAB_STACKS` and run `homelab up` again, switch on alerts (`HOMELAB_NOTIFY`), and give the backups a second home (`HOMELAB_MIRRORS`). Each stack's compose file starts with what its first start needs. Restoring for real is a runbook: [docs/backups-and-restore.md](docs/backups-and-restore.md#restoring).

## Make it yours

Adding a service is four small steps, and none of them edits a script. The example adds a wiki that keeps its pages in `wiki/data`.

1. **The stack.** Create `wiki/docker-compose.yml` with a `container_name`. Put it on the `proxy` network without a host port, and add `wiki` to `HOMELAB_STACKS`. From then on the health check expects its container to exist, run and stay healthy.
2. **The front door.** In [`caddy/Caddyfile`](caddy/Caddyfile) add a line `# site 8460 wiki` and a site block for that port, and publish the port in [`caddy/docker-compose.yml`](caddy/docker-compose.yml). The health check then tests the certificate on that port as well.
3. **The backup set.** Add a section to [`backups.conf`](_host/etc/homelab/backups.conf):

   ```ini
   [wiki]
   type = dir
   stack = wiki
   keep = 14
   root = {repo}/wiki
   include = data
   require = ^data/
   expect = data/home.md:^# Home
   ```

   Commit, then `sudo ./_host/install.sh --apply`. The nightly run writes and verifies the set, the weekly drill restores it and looks for the `expect` line, and the health check alerts when it has not been verified for 48 hours.
4. **The probe and the alert.** Add a monitor for `https://<your name>:8460` in Uptime Kuma; its database is itself a backup set. For anything a probe cannot see, add a file to [`checks/`](_host/usr/local/lib/homelab/checks) that calls `problem <category> <priority> <text>`, and list it in [`_host/MANIFEST`](_host/MANIFEST).

Both guides have the details: [Adding a set](docs/backups-and-restore.md#adding-a-set) and [Adding a check](docs/monitoring-and-alerts.md#adding-a-check).

## How it is tested

One command runs everything that can run without a server: `make verify`.

| Suite | Count | Command |
| --- | --- | --- |
| Settings file: parsing, validation, missing and unknown keys | 43 checks | `tests/run.sh settings` |
| Backup engine: write, verify, a final name only after the check, prune never the newest three, every refusal by its own sentence | 465 checks | `tests/run.sh backup` |
| Restore drill: the pass path, and every `FAIL` line for every set type | 135 checks | `tests/run.sh restore-drill` |
| Notifier: ntfy and webhook, de-duplication, retries, all-clear rules | 74 checks | `tests/run.sh notify` |
| Health check: aggregation, one push per category, state | 59 checks | `tests/run.sh health` |
| Health check: services, certificates, resolvers, guards | 40 checks | `tests/run.sh health-services` |
| Optional parts: each one off, the rest installs and reports healthy | 44 checks | `tests/run.sh optional-parts` |
| Install and drift: every state, `--apply` refusing uncommitted files | 110 checks | `tests/run.sh install` |
| Watchdogs: unit failure alerts, heartbeat, mirror push, certificate renewal, port guard, operator wake-up | 144 checks | `tests/run.sh watchdogs` |
| End to end against stand-ins: the eight CI steps from settings to drift | 36 checks | `tests/run.sh e2e` |
| Static checks: shellcheck on 63 scripts, 7 compose files, 20 units, YAML, the workflow, the Caddyfile, a secret scan of the history | 9 groups | `make lint` |

```console
$ make verify
...
RESULT: static checks passed
...
RESULT: 1150 checks in 10 files, all passed
```

Every refusal of the backup engine and of the restore drill has a test that makes that one step fail and expects that step's own sentence, so a check that is switched off or turned around fails a test.

The suite never touches the machine it runs on. Every script is started against a temporary directory that stands in for `/`, with a `PATH` that holds only stand-ins for `docker`, `curl`, `systemctl` and the other commands that would reach outside. The stand-in `systemctl` really runs the installed unit files, so the chain from a failed unit to its one alert is exercised as systemd would run it.

What stand-ins cannot prove, CI adds on a fresh hosted machine for every commit ([`.github/workflows/ci.yml`](.github/workflows/ci.yml), job `e2e`): install from scratch, start real Caddy, Vaultwarden and CouchDB containers, back them up through the real units, pass the drill, then remove the vault's signing key and require exactly one alert at a local endpoint, and exactly one all-clear after the repair.

## Limits

- **Proven on x86-64 Linux, and nowhere else yet.** The test suite and the static checks pass on x86-64 with bash 5. The CI run installs this copy from scratch on Ubuntu 24.04, x86-64, with Docker Engine and the compose plugin. No run on arm64, on a real install of another distribution, with Podman or with rootless Docker backs any claim here. A host without systemd is not supported. The package list in the `platform` set knows dpkg, pacman, rpm and apk; the check for waiting updates knows apt, pacman's `checkupdates` and dnf, and is silent elsewhere.
- **It is one server.** No clustering, no high availability. The second resolver covers DNS while the server is down; everything else waits for it.
- **Backups stay on the server until you say where they go.** `HOMELAB_MIRRORS` pushes them to machines you name over SSH. There is no cloud or off-site target built in, and the `secrets` set never travels by itself.
- **The port guard writes IPv4 rules with `iptables`** into Docker's `DOCKER-USER` chain. It does not cover IPv6, and it does not apply to a Docker that is set up without that chain.
- **The CI run uses three stacks.** AdGuard Home, Uptime Kuma, Watchtower and Home Assistant are parsed and linted, and their checks are tested against stand-ins, but no real container of theirs is started in CI.
- **The restore drill proves an archive is usable, not that an application starts from it.** It restores into RAM and inspects the copy. Starting a second instance of each app is not attempted.
- **Uptime Kuma's monitors are set up in its own interface.** This copy ships no monitor list; the monitors you create are backed up with its database.
- **Images follow `latest`.** That is a decision, with a backup before each update and a delay of three days. It still means an upstream release can break a service overnight.
- **The AI operator is a design and a set of hooks**, not a product. It works with an agent program you choose and trust with your server, and it is off by default.

## What this copy leaves out

The server this comes from runs more than this copy shows. Left out: its media and personal-app stacks, the household's own Home Assistant configuration (the one here is a small example with invented entities), every site value, and the private operations history. Every address, name and URL in this repository is invented.

## Security, changelog, licence

- [SECURITY.md](SECURITY.md): what is exposed, how secrets are kept out of git and out of travelling backups, and how to report a problem.
- [CHANGELOG.md](CHANGELOG.md): what changed in each release, and what someone coming from 1.0.1 has to do.
- [CONTRIBUTING.md](CONTRIBUTING.md): what is welcome, how to work on the scripts without touching a server, and what a change needs before it is merged.
- [MIT](LICENSE).

Made by [Ali Husain](https://gallowforge.dev).

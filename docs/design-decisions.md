# Design decisions

Each section says what was decided, why, and what it costs. Where a decision came out of something that went wrong, [past-failures.md](past-failures.md) has the story.

## One settings file

Everything that differs between two houses is in `/etc/homelab/homelab.conf`: the server's name, the operator account, the DNS name, the addresses, which stacks run, where alerts go. [`homelab.conf.example`](../homelab.conf.example) documents every key with invented values.

- **It is parsed, never executed.** `KEY=value`, one per line. A typo cannot run a command, and a key nothing reads is reported by `homelab doctor`.
- **It is also Docker's env file.** `homelab compose <stack> ...` is `docker compose --env-file /etc/homelab/homelab.conf`. A compose file started without it stops with a sentence that names the settings file, because every site value in it is written as `${HOMELAB_TZ:?...}`.
- **Nothing tracked holds a site value.** Unit files carry two tokens, `@@OPERATOR@@` and `@@REPO@@`, that the installer fills in. The backup list uses `{repo}`, `{backup_dir}`, `{operator}` and `{operator_home}`. A static check in CI fails the build if a private address, a home path or a real tailnet name appears in any tracked file.
- **A missing setting is a sentence, not a stack trace.** Every script loads the file through one library and names the keys it needs. A missing or wrong one ends the script with exit code 78 and a line such as `HOMELAB_NOTIFY has an unexpected value 'pigeon' in /etc/homelab/homelab.conf (see homelab.conf.example)`.

Each stack's own passwords are not in this file. They stay in a `.env` next to the compose file, mode 600, never tracked.

**Cost:** one more file to keep safe. It holds the notifier endpoint, so it is mode 640 and it is part of the `secrets` backup set.

## Two resolvers

A server that is the house's only DNS resolver turns every reboot into "the internet is down". The obvious fix, handing out a public resolver as the second DNS server, breaks something else: many devices ask all their resolvers at once, the public one says a private name does not exist, and that answer often wins. Local names then fail at random.

The arrangement here avoids both:

1. DHCP hands out two resolvers: **this server first, the router second**.
2. The router's own forwarder is set to **ask this server first** and a public resolver only when this server does not answer.

While the server is up, both paths end at the same resolver, so filtering and local names are the same whichever one a device asks. While the server is down, the router still answers from the public resolver: no filtering and no local names, but the house is online.

`HOMELAB_DNS_FALLBACK` is the router's address. The health check asks both resolvers for the server's own name every day and alerts when the second one is silent or when the two disagree, which is what a router that lost its forwarder setting looks like. Leave the setting empty if this server is your only resolver; the checks for the second one then switch off.

**Cost:** during an outage of the server, devices see unfiltered DNS. The router must be able to forward to a chosen resolver first, which most can.

## One name, one TLS port per app

The front door is Caddy. Every app is reached as `https://<HOMELAB_DOMAIN>:<port>`, one port per app, and nothing else is published for it.

- **One name** means one certificate, from one of three sources (`HOMELAB_TLS`): `tailscale` (issued for the machine's tailnet name and renewed weekly by a timer), `files` (you supply the pair), or `internal` (Caddy's own local authority, for a setup with no tailnet and no public name).
- **Ports instead of subdomains** because a tailnet gives a machine exactly one name, and because a port needs no DNS work at all.
- **Apps have no host port.** Vaultwarden, CouchDB and Uptime Kuma sit on a Docker network that only the front door shares. A published port would offer them in cleartext to the whole network, next to the TLS one.
- **The Caddyfile is also the list the health check reads.** Each site is introduced by a line `# site <port> <stack>`. The daily check tests the certificate on that port while the stack is switched on, and a static check fails when the Caddyfile and the published ports disagree.

A renewed certificate is not served until Caddy loads it, and Caddy ignores a reload when its configuration text did not change. `homelab-cert-renew` therefore forces the reload, and the health check compares the certificate on disk with the one actually served.

**Cost:** links carry a port number. Password managers and bookmarks do not mind; people reading a link aloud do.

## The Docker port guard

Docker publishes a port by rewriting the packet's destination before the host firewall's usual input rules see it. A firewall set to "allow only the home network" does not apply to a published port. This surprises nearly everyone once.

Docker reserves one chain for the administrator, `DOCKER-USER`, which it consults first and never empties. `homelab-docker-guard` writes four rules at the top of it:

```
replies to connections already open                         pass
anything that did not arrive on the LAN interface
  (other containers, the tailnet, loopback)                 pass
new connections from the home network                       pass
any other new connection on the LAN interface               DROP
```

It works with any firewall front end, because it does not go through one. It removes only rules it tagged itself. A service starts it after Docker, and the daily health check alerts if the rules are gone. `homelab-docker-guard plan` prints the rules without touching anything.

**Cost:** IPv4 only, and it relies on the `DOCKER-USER` chain. Set `HOMELAB_DOCKER_GUARD=off` if you handle this another way.

## Remote access through a tailnet, not port forwarding

Optional (`HOMELAB_TAILNET`). The server joins a private overlay network and phones and laptops reach it there. Nothing is forwarded on the router and no service gets a public name.

- A forwarded port is reachable by the whole internet and has to be defended against it. A tailnet address is reachable by your own devices.
- It works behind carrier-grade NAT, where port forwarding cannot.
- The certificate for the machine's tailnet name comes from the same client.

With the tailnet off, nothing in this repository needs it: use `HOMELAB_TLS=internal` or `files`, and the tailnet checks switch off.

**Cost:** a dependency on the tailnet's coordination service for new connections and for certificate renewal. The health check watches the client's state and the expiry of the machine's key.

## Backups are verified before anything is pruned

The dangerous moment in a backup job is the cleanup. A job that deletes old archives after writing a new one will, on the day the new one is empty, delete the good ones.

So the engine never trusts its own exit code:

- After writing an archive it reads the archive back and requires the members the set must contain (`require`), and none it must not (`forbid`).
- A SQLite database is copied with the online backup interface and then checked. If a table that had rows last time has none now, the set fails.
- An archive has a temporary name while it is written and checked. Its final name is the statement that it passed, so the drill, the mirror push and a person restoring by hand never pick up one that did not.
- Only then is anything pruned, and the newest three archives of a set are never pruned, whatever their age.
- A set that fails writes nothing, prunes nothing and keeps every older archive. The other sets still run.

The weekly drill then restores what was written. Details: [backups-and-restore.md](backups-and-restore.md).

**Cost:** each run reads every archive it writes, so a run takes about twice as long as an unverified one.

## The repository says what is installed

Host files are easy to edit in place and forget. Here every script, unit and config file the server needs is in [`_host/`](../_host), at the path it has on the server, and listed in [`_host/MANIFEST`](../_host/MANIFEST) with its mode and owner.

- `_host/install.sh` compares each entry with the live file and prints the difference. Its last line is `RESULT: no drift` or `RESULT: DRIFT (see above)`.
- `--apply` installs repository to server, and refuses while `_host/` has uncommitted changes, so what is installed is always something a commit describes. The replaced file is saved.
- `--pull` goes the other way, for a file a tool rewrote on the server.
- Files are copied, never symlinked: root must not run files that live in a directory a user can write to.
- A homelab file on the server that the MANIFEST does not list is reported as `UNTRACKED`, an installed unit that is not enabled as `DISABLED`, a file whose optional part was switched off as `STALE`.
- The installer never restarts a service. It prints the follow-up for a person to run.

The daily health check runs the comparison and alerts on drift, and on uncommitted changes in the checkout.

**Cost:** a change is two steps, commit then apply. That is the point.

## Updates

Images follow their `latest` tag and update automatically. The policy has three parts:

1. **After the backup.** The updater runs at 05:30. The verified backup ran at 05:00. An update that damages data is one restore away.
2. **Not on release day.** An image is applied only once it is three days old, which lets a broken release be withdrawn upstream first.
3. **A warning before a major version.** The health check asks the upstream project for the vault's latest release and alerts on the first morning a new major version exists, before the delay lets it through. To hold a version, pin the image tag in the compose file.

The alternative, pinning every version and updating by hand, is safer on any single day and worse over a year: a home server that waits for attention runs old software.

**Cost:** an upstream release can still break a service overnight. The resolver's update is a DNS gap of a few seconds for the house, covered by the second resolver.

## Optional parts are switched off, not removed

Six parts are optional: the tailnet, push notifications, the dead-man switch, the off-server mirror, Home Assistant and the AI operator. Each is one setting.

Switching a part off does three things, and the tests check all three for every part:

- its units are not installed (the MANIFEST marks them, and the installer prints `SKIP`),
- its health checks do not run,
- nothing else fails or warns because it is missing. The one exception is deliberate: `homelab doctor` says that no copy of the backups leaves the server.

## One switch for planned work

`sudo homelab maintenance on` creates a flag in `/run`. While it exists, the heartbeat does not hold back its ping because the prober is restarting, the network probe records nothing, and alerts do not wake the operator. The flag disappears at the next boot, and the health check alerts when it has been left on for more than twelve hours.

Alerts to a person are not silenced by it. Planned work that breaks something should still say so.

## What is deliberately not here

- **No orchestrator.** One server, compose files, systemd timers. The moving parts are the ones already on every Linux server.
- **No metrics stack.** The questions this setup needs answered are yes-or-no questions: did the backup verify, does the copy restore, is the certificate fresh. A daily check answers them with less to maintain than a dashboard.
- **No cloud backup target.** Copies go to machines you name. Adding one of your own is a line in the settings file and an SSH key.
- **No hardware tuning.** Kernel settings, swap, fan curves and firmware are the business of the machine, not of this repository. Checks that depend on hardware, such as temperature and throttling, read what the kernel offers and stay quiet where it offers nothing.

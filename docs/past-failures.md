# Past failures and what changed

Each of these cost an outage, data, or a morning of diagnosis on a real home server. Each ended in a change to the configuration, a new check, or a written rule. They are told here as general lessons, because the same mistakes are available to everyone.

## 1. Public names for private services

- **What happened.** The first setup published most of its services under a public domain, behind a tunnel, so they could be reached from outside. A self-hosted VPN ran next to it and never worked reliably. Old port forwards stayed open on the router long after their services were gone.
- **Why.** Each public name put an admin page on the internet for the benefit of one or two people. Nobody audits a home router's forwards.
- **What changed.** Remote access goes through a private overlay network, or not at all. Nothing is forwarded. The rule is written down: what is reachable from outside does not grow without the owner saying so in words. See [Remote access through a tailnet](design-decisions.md#remote-access-through-a-tailnet-not-port-forwarding).

## 2. A public resolver as the second DNS server

- **What happened.** To survive the server being down, DHCP handed out a public resolver as the second DNS server. Local names then stopped working at random on some devices, and every bookmark to the server broke.
- **Why.** Many devices ask all their resolvers at once and take the first answer. The public resolver said the private name did not exist, and that answer often won.
- **What changed.** The second resolver is the router, and the router asks the server first. Both paths give the same answer while the server is up. The health check compares the two every day. See [Two resolvers](design-decisions.md#two-resolvers).

## 3. A hardware watchdog on slow storage

- **What happened.** Minutes after a short hardware watchdog was armed, the machine reset itself during a routine backup. The file system check at the next boot truncated a boot file to zero bytes, and the newest objects in the git repository came back empty.
- **Why.** The init system was most likely blocked for longer than the watchdog's limit on writes to slow flash storage, and the storage lost its recent writes in the abrupt reset.
- **What changed.** No watchdog is armed by this repository. Work that can stop a machine from booting is done only with someone present. The health check reports kernel messages about disks, file systems and power since its last run. A reset is a finding, never a repair.

## 4. A memory leak that looked like a slow internet

- **What happened.** "The internet is very slow." The internet was fine. The server had almost no free memory and a full swap, and every DNS lookup in the house waited on it.
- **Why.** A small helper opened a new connection every second to a daemon that leaks memory per connection. A systemd memory limit would have capped it, but the kernel on that machine booted with the memory controller disabled, so the limit silently did nothing.
- **What changed.** The health check alerts on low available memory. The runbook order for "the internet is slow" is the server first, then the provider, and `homelab-netprobe` keeps the evidence that tells them apart. A limit is trusted only after it was seen to work.

## 5. An updater that was healthy and could not update

- **What happened.** Two scheduled update runs failed with "cannot connect to the Docker daemon". The container's own health check stayed green and nothing alerted.
- **Why.** Restarting the Docker daemon recreates its socket. A container that mounted the old socket keeps a file that no longer leads anywhere.
- **What changed.** The health check does not trust the updater's own word. It asks upstream which release of the vault is current and alerts when one is still not applied after a week. The general rule: check the outcome, not the process.

## 6. A partial upstream fault became a whole-house DNS outage

- **What happened.** The house's DNS nearly stopped answering for about half an hour. The network probe reported it as heavy packet loss on long-distance routes, which was wrong.
- **Why.** Plain DNS to the public resolvers was timing out upstream while other traffic still worked. A filtering feature in the resolver made every query, cached ones included, wait on a lookup at a remote server, and thousands of waiting connections turned a partial fault into a total one. The probe resolved its targets by name, so it could not tell a DNS failure from packet loss.
- **What changed.** That feature is off. The probe gives a lookup five seconds, then tests the last known address, and records a failed lookup as its own kind of row. No automatic restart of the resolver was added: a restart would not have helped, and the house's DNS is not restarted without evidence that it fixes something.

## 7. A restore drill that failed a good backup

- **What happened.** The weekly drill failed the secrets set: one restored file differed from the live one.
- **Why.** Home Assistant runs its own nightly backup at a drifting time, sometimes after the server's, and rewrites part of the file that holds its backup key. The key, which is why the file is backed up, was identical.
- **What changed.** A set can name `volatile` members, which the drill checks for presence only. A file changed after the archive was written is noted in the PASS line and not failed. A file that differs and was not changed later still fails. A drill that cries wolf teaches people to ignore it, so the drill was fixed and not just run again.

## 8. A backup that succeeded with nothing in it

- **What happened.** A database copy failed inside the backup script, and the script still produced a normal-looking archive and exited 0. The archive had no database in it.
- **Why.** In shell, `set -e` is switched off inside a command on the left of `||`, so the failed copy did not stop anything. A related trap was found while fixing it: checking an archive with `tar -t | grep -q` under `pipefail` fails at random, because grep exits at the first match and tar is killed by the closed pipe.
- **What changed.** Every critical command in the engine ends in an explicit failure branch. An archive is checked by reading its member list into a variable and matching each required member, never by a pipeline whose exit code depends on timing. And pruning happens only after that check. This is the failure the test suite reproduces first.

## 9. Two alerts for one failure

- **What happened.** A failing job alerted twice each night, once from the script and once from the unit's failure hook. Watchdogs that ran every few minutes pushed every few minutes for as long as a problem lasted.
- **Why.** Several things knew how to send a push, and none of them knew what had already been sent. Public notification services also limit messages per day, so a long outage could use the allowance up and silence every other alert.
- **What changed.** One program sends, and it keeps state: one push per incident, a repeat at most every few hours, one all-clear. Scripts report failure by their exit code and leave the alerting to the unit. See [One notifier](monitoring-and-alerts.md#one-notifier).

## 10. A timer that was installed and never enabled

- **What happened.** A new timer's files were copied to the server, and the job never ran.
- **Why.** Enabling it was a manual step in a note.
- **What changed.** A known manual step is a bug in the tool. `install.sh --apply` enables every installed unit, the drift check reports an installed unit that is not enabled, and the health check alerts on a timer that is not active.

## 11. A test suite that was not as isolated as it looked

- **What happened.** A test run typed a row of made-up alert lines into the live operator session.
- **Why.** The commands were stubbed, but the script under test called the real wake-up script by its absolute path, which no stub on the `PATH` could catch. A stubbed suite is only as stubbed as its least obvious call.
- **What changed.** The suite now starts every script with a temporary directory standing in for `/`, so an absolute path leads into the test's own files, and with a `PATH` that contains only stand-ins and a short list of plain tools. A command that is not on the list does not exist for the script under test, so a forgotten stub is an error and not a side effect.

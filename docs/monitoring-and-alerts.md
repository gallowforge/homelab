# Monitoring and alerts

The goal is a phone that stays quiet when things are fine, says one thing when something breaks, and says one more thing when it is fixed. Everything here follows from that.

## Layers

Each layer watches what the one before it cannot see.

| Layer | Runs | Catches |
| --- | --- | --- |
| Uptime Kuma, the prober | all the time | an endpoint that stopped answering |
| `homelab-health` | daily, 07:30 | what a prober cannot see: an unverified backup, no copy off the server, a crash-looping container, a stale certificate, resolvers that disagree, a file edited by hand |
| `homelab-failure@.service` | when a unit fails | a backup, drill, push or renewal that exited with an error |
| `homelab-heartbeat` | every 5 minutes | the server itself being down, or its own watchers being broken. An outside service alerts when the pings stop |
| `homelab-netprobe` | every 2 minutes | nothing by itself. It keeps the evidence for "is it the server, the home network or the provider?" |

All of them reach a person through one program.

## One notifier

`homelab-notify` is the only place that knows where alerts go. `HOMELAB_NOTIFY` chooses:

- `ntfy`: a POST to the topic URL in `HOMELAB_NOTIFY_URL`, on ntfy.sh or your own server, with title, priority and tags as headers.
- `webhook`: a POST of one JSON object to `HOMELAB_NOTIFY_URL`. Anything that accepts a webhook can receive it: a chat service, an automation tool, your own script.

  ```json
  {"title": "homelab: backups", "message": "Backup set 'vaultwarden': last verified run 51h ago (limit 48h)",
   "priority": "high", "key": "health-backups", "host": "homelab", "resolved": false}
  ```

  `priority` is one of `min`, `low`, `default`, `high`, `urgent`. `key` identifies the incident, and the all-clear for it arrives with the same `key` and `"resolved": true`.
- `off`: nothing is sent. Every alert is still a line in the journal (`journalctl -t homelab-notify`).

The rules, each covered by tests:

- **One incident, one push.** An alert carries a key. The same key is sent again only after its repeat interval, as a reminder that the problem is still there.
- **One all-clear, and only if you heard about the problem.** Healthy runs call `--resolve` every time. It sends something only when an alert for that key actually reached the endpoint. Silence means healthy.
- **A failed send is retried, not hammered.** If the endpoint was down, the next call after 30 minutes tries again.
- **It never breaks its caller.** A notifier that fails must not turn a successful backup into a failed one, so it always exits 0, also with a missing settings file.
- **The endpoint never appears in a log or a process list.** It reaches curl on standard input.

Why so strict: public notification services limit messages per day. A watchdog that pushes every ten minutes through a long outage uses the allowance up and silences every other alert. And a phone that buzzes all night gets muted.

## The daily health check

`homelab-health` runs the files in `/usr/local/lib/homelab/checks` in name order. Problems are grouped into categories, and each category is one push with all its findings.

| Category | Alerts when |
| --- | --- |
| `backups` | a set was never verified, not verified within its limit, or its newest archive is gone; the nightly timer is not active |
| `mirror` | mirrors are configured and no copy left the server within the limit |
| `containers` | Docker does not answer; a container of a switched-on stack is missing, stopped, unhealthy, or was restarted by a crash |
| `memory` | less than 5% of memory, or less than 200 MB, is available |
| `storage` | the root or backup file system is nearly full, out of inodes or read-only; the kernel logged disk or file system errors |
| `thermal` | the hottest sensor is at 85 C or more; a board that reports throttling or under-voltage did so |
| `units` | a unit is in the failed state; an installed timer is not active; the maintenance flag was left on |
| `reboot` | a reboot has been pending for a week |
| `tls` | the front door serves no certificate, one that expires within 14 days, or an older one than the file on disk |
| `tailnet` | the tailnet client is not running or not online, or the machine's key expires within 14 days |
| `dns` | this server's resolver does not answer; the second resolver does not answer; the two disagree |
| `homeassistant` | it does not answer through the front door, stopped trusting the proxy, or banned an address |
| `updates` | system updates waited a week; a new major version of the vault exists; a release is still not applied after a week |
| `reminders` | a dated entry in `reminders.conf` is due within 14 days, or past |
| `guards` | the settings file, the backup directory or a stack's `.env` became readable by others; the Docker port guard's rules are gone |
| `config-drift` | a host file differs from the repository; the checkout has uncommitted changes |
| `netprobe` | the network probe stopped writing samples |

Categories that belong to an optional part run only while that part is on. Checks that depend on hardware read what the kernel offers: the temperature check uses whatever thermal zones exist, and the throttling check runs only where the board's own tool is installed.

```console
$ sudo homelab-health --dry-run    # check, print what would be sent, send nothing, write no state
$ homelab-health --list            # the categories and the file each lives in
```

A dry run on a healthy server:

```console
$ sudo homelab-health --dry-run
  mirror: newest copy went to 'desktop.example.com' 0h ago
all healthy (17 categories checked)
```

Lines that start with two spaces are notes: facts for the log, never alerts.

The exit code is 0 whenever the check ran, whatever it found, because findings are reported by push. A non-zero exit means the checker itself broke, and the failure unit reports that.

### Reminders

Some things expire and nothing watches them: a domain, a machine key, a paid plan. `/etc/homelab/reminders.conf` takes lines of `YYYY-MM-DD | what | what to do`. The health check alerts from 14 days before the date, and with high priority in the last three days and after it.

## Unit failures: one template

Every homelab unit has `OnFailure=homelab-failure@%n.service`. When a unit fails, that template starts `homelab-failure-notify`, which sends one alert that quotes the failed run's own `FAILED`, `FAIL` and `ERROR` lines, with anything that looks like a credential removed.

The same unit sends its own all-clear: its `ExecStartPost` resolves the incident on the next successful run. A failing backup is therefore one alert on the first failed night, a reminder at most every 20 hours while it keeps failing, and one "OK again".

The scripts themselves never alert on their own failure. Two paths for one event is how double alerts happen.

## Dead-man switch

Nothing running on a server can report that server's death. `homelab-heartbeat` pings a URL at an outside service every five minutes (`HOMELAB_HEARTBEAT_URL`; healthchecks.io or anything compatible), and that service alerts you when the pings stop.

The ping is also withheld on purpose in two cases, which turns two silent failures into the same outside alert:

1. **The prober is not healthy.** It is what alerts for every endpoint. A hung prober would otherwise go unnoticed until the next daily check.
2. **The health check has not completed a real run for more than 29 hours.** A dead timer is exactly the kind of thing the health check would have reported.

Set the outside service's grace period to about fifteen minutes, so one missed ping is not an alert.

## Is it the provider?

When "the internet is slow", the server, the home network and the provider's long-distance routes all look the same from the sofa. `homelab-netprobe` opens a few TCP connections every two minutes to the router, to near targets and to far ones, and keeps a week of results in RAM. Nothing is sent anywhere.

```console
$ homelab-netprobe summary        # one line
$ homelab-netprobe report 24      # loss and connect time per hour, last 24 hours
```

How to read it: the router bad means the home network or this server. Near targets bad too means the provider as a whole. Only far targets bad means the provider's long-distance routes. A failed name lookup is recorded as its own kind of row and never counted as packet loss, so a resolver outage cannot pass as a network fault.

## Planned work

`sudo homelab maintenance on` before work that takes services down on purpose, `sudo homelab maintenance off` after. See [One switch for planned work](design-decisions.md#one-switch-for-planned-work). Alerts to a person are not silenced by it.

## Adding a check

A check is a file of shell in `_host/usr/local/lib/homelab/checks/`, named `NN-something.sh`, sourced by `homelab-health`. It declares its categories and reports what it finds:

```bash
# shellcheck shell=bash
# wiki: the wiki's search index is rebuilt every night.
category wiki

case " $HOMELAB_STACKS " in *" wiki "*) ;; *) return 0 ;; esac    # the stack is off: nothing to check

index=$REPO/wiki/data/search.idx
if [ ! -e "$index" ]; then
  problem wiki high "The wiki has no search index ($index)"
elif [ $(( NOW - $(stat -c %Y "$index") )) -gt 172800 ]; then
  problem wiki default "The wiki's search index is more than two days old"
fi
```

What a check can use:

| | |
| --- | --- |
| `category <name> [hours]` | declare an alert topic; `hours` is how often it repeats while the problem lasts (default 20) |
| `problem <category> <priority> <text>` | report a finding; the highest priority in a category wins |
| `note <text>` | a line for the log |
| `save_state <name> <text>`, `read_state <name>` | remember something between runs (not written in a dry run) |
| `first_seen <name>`, `clear_seen <name>` | when a condition began, for "has lasted N days" checks |
| `$NOW`, `$REPO`, every `HOMELAB_*` setting | the time of the run, the checkout, the settings |

Then list the file in `_host/MANIFEST`, commit, and `sudo ./_host/install.sh --apply`. Try it with `sudo homelab-health --dry-run`. The all-clear needs no code: when a category has no finding on a later run, the incident is resolved.

A good check names the thing, says what is wrong in the reader's words, and ends with the command that fixes or shows it. Look at the existing ones before writing yours.

## How this is tested

`tests/04-notify.sh` drives the notifier through sends, failures, retries and all-clears against a stand-in endpoint. `tests/05-health.sh` and `tests/06-health-services.sh` put the synthetic server into each broken state and check the finding, the push and the all-clear. `tests/09-watchdogs.sh` runs the installed units through a stand-in `systemctl`, so a failed unit really starts its failure unit. In CI the same chain runs under real systemd against a local webhook endpoint that counts what it receives ([`ci/fake-notifier.py`](../ci/fake-notifier.py)).

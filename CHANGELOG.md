# Changelog

## Unreleased

### Added

- **[CONTRIBUTING.md](CONTRIBUTING.md):** what is welcome and what is not, how to work on the scripts without touching a server, what CI runs, and what a change needs before it is merged.

## 2.0.1

A release of tests and of two corrections they led to. Every refusal of the backup engine and of the restore drill now has a test of its own, an archive gets its final name only after it was checked, and no picture shows the day it was made. Nothing has to be changed on a server that runs 2.0.0: pull, then `sudo ./_host/install.sh --apply`.

### Fixed

- **An archive gets its final name only after its member list passed.** 2.0.0 renamed the archive first and then held its members against `require` and `forbid`. An archive with a missing or a forbidden member carried a trusted name for a moment, and kept it if the run was killed right then. The list is now read from `<archive>.partial`, and the final name is the statement that it passed. `docs/backups-and-restore.md` described an order the code never had, and now describes the real one.
- **`homelab-backup-push` leaves at home what is not a verified archive**: a file still named `*.partial`, and a link that is still being made.
- **The image list in the `platform` set fails when Docker does not answer.** The old check looked for a tab in the list, and the headings of the list contain tabs, so it could not fail. A server with no container yet still passes.
- **The suite runs every script with the broken-pipe signal ignored**, as systemd runs a service and as most CI runners do. A test helper that stopped reading a listing after one line failed that way, and reads all of it now.
- **Static checks on older tools.** The throwaway root gets the machine's stock targets, which older systemd needs to verify a unit, and the directives for functions called by a trap also name the code older shellcheck uses.

### Added

- **A test for every refusal.** One fault at a time was planted in the backup engine and the restore drill, 105 in all: a check removed, a failed step ignored, a condition turned around. The suite of 2.0.0 noticed 30 of them. Among the 75 it missed was the nightly `quick_check` switched off. This suite notices all 105. It is now 1150 checks in 10 files: 465 for the backup, 135 for the drill.
- **`HOMELAB_STAMP_TIME`**, for captures and tests: seconds since the epoch, used for the stamp in an archive's name and in the name of the folder that keeps replaced host files. It is read only together with `HOMELAB_ROOT`, so a real server always uses the real clock, and it changes nothing else: ages, pruning and status files still come from the real clock.

### Changed

- **The README images carry no real date.** `scripts/readme-demo.sh` captures its sessions with the stamp fixed at `20300101_050000`, and stops if a capture shows the day it was made. Every image and every quoted session was made again that way.

## 2.0.0

The repository now describes the server it runs on today, an x86-64 machine instead of a single-board computer, and it can be installed on any Linux server with systemd and Docker. Every site value moved into one settings file, the scripts were renamed and rewritten around it, and the whole thing is covered by a test suite and an end-to-end CI job.

This is a breaking release. Nothing from 1.0.1 keeps working without the steps below. The changes made after 1.0.1 that were never released (a second image style and a more generic Home Assistant example) are replaced by this release.

### Coming from 1.0.1

1. **Settings.** `/etc/homelab/secrets.env` is gone. Copy `homelab.conf.example` to `/etc/homelab/homelab.conf` (mode 640) and fill it in. `NTFY_TOPIC` becomes `HOMELAB_NOTIFY=ntfy` with the full topic URL in `HOMELAB_NOTIFY_URL`. `HC_PING_URL` becomes `HOMELAB_HEARTBEAT_URL`. Addresses, the DNS name, the operator account and the list of stacks, which used to be written into scripts, units and compose files, are settings now.
2. **Paths.** The checkout no longer has to be `~/docker` of a fixed account: `HOMELAB_REPO` says where it is. Archives move from `~/backups` to `HOMELAB_BACKUP_DIR` (default `/var/backups/homelab`); move the set folders there, the names inside are unchanged. Scripts moved from `/usr/local/bin` to `/usr/local/sbin`.
3. **Old units.** Disable and delete the units from 1.0.1 that this release does not ship before installing: every unit that is not in `_host/etc/systemd/system` of this release is gone, or was renamed as the table below shows. Then `sudo ./_host/install.sh --bootstrap` and `sudo ./_host/install.sh --apply`. The drift check lists any homelab file it does not know as `UNTRACKED`.
4. **Compose.** Start stacks with `homelab compose <stack> up -d` or `homelab up`. A plain `docker compose up` now stops with a sentence that names the settings file.
5. **Firewall.** The ufw rule files are no longer shipped. Keep your own host firewall; `homelab-docker-guard` closes Docker-published ports to everything outside the home network and the tailnet, with any firewall front end.
6. **DNS.** The design changed from "this server is the only resolver" to two resolvers, the router second and forwarding to this server first. Set `HOMELAB_DNS_FALLBACK` to the router, or leave it empty to keep a single resolver.

### Renamed

| 1.0.1 | 2.0.0 |
| --- | --- |
| `homelab-notify.sh` | `homelab-notify` |
| `homelab-health.sh` | `homelab-health` |
| `_host/backup-restore-test.sh`, `homelab-restore-test.{service,timer}` | `homelab-restore-drill`, `homelab-restore-drill.{service,timer}` |
| `homelab-backup-push-mac` and its units | `homelab-backup-push` and its units |
| `renew-tailscale-cert.sh`, `tailscale-cert-renew.{service,timer}` | `homelab-cert-renew`, `homelab-cert-renew.{service,timer}` |
| the operator's wake-up script and its daily timer | `homelab-operator-wake`, `homelab-operator-tick.{service,timer}` |
| the operator's session script and its units | `homelab-operator-session`, `homelab-operator-session.{service,timer}` |
| `homelab-heartbeat-gate` | part of `homelab-heartbeat` |
| `docs/ai-operator.md` | `docs/operator-charter.md` |
| `.github/workflows/validate.yml` | `.github/workflows/ci.yml` |
| backup set type `ha-link` | `link`, for any app that makes its own backups |

### Added

- **`homelab.conf`**, the one settings file, parsed and never executed. `homelab doctor` validates it and says which optional parts are on. A script that needs a missing setting stops with one sentence and exit code 78.
- **`homelab`**, a front end: `doctor`, `compose`, `up`, `maintenance on|off`, `settings`.
- **A generic webhook** as a notification target next to ntfy, and `off`. The all-clear carries the same key as its alert.
- **`homelab-docker-guard`**: four tagged rules in Docker's `DOCKER-USER` chain, with `apply`, `check`, `plan` and `clear`.
- **Optional parts.** The tailnet, notifications, the dead-man switch, the mirror, Home Assistant and the AI operator are each one setting. `_host/MANIFEST` marks the files of a part, and the installer skips them while the part is off.
- **A health check made of files.** `/usr/local/lib/homelab/checks/` holds one file per area, 54 alert conditions in 17 categories. A new check is a new file. The `guards` category now also covers the port guard and the mode of the settings file, `netprobe` is new, and `power` became `thermal`, which runs on any machine that has a temperature sensor.
- **Restore drill keys in `backups.conf`**: `identical`, `expect` and `volatile` say what the drill must prove for a set, so a set you add is drilled without touching the script. A set can be tied to a stack with `stack`.
- **`homelab-backup-push --stamp`**, for a machine that pulls the archives.
- **A test suite**: 696 checks in 10 files, run against a synthetic server with stand-ins for every command that reaches outside. `make verify` runs it with the static checks.
- **Static checks** (`ci/lint.sh`): shellcheck at every severity, compose files parsed, units verified with `systemd-analyze`, YAML, the workflow, the Caddyfile in both certificate modes, a scan for private addresses and names, and gitleaks over the history.
- **An end-to-end CI job**: install on a fresh machine, three real stacks, a backup, a restore drill, an injected failure that must produce exactly one alert and one all-clear at a local endpoint.
- **A quickstart** in the README, from `git clone` to a passing restore drill, and `make demo`, which runs the README's sessions on your machine without root or Docker.
- `.editorconfig`, `Makefile`.

### Changed

- **The drift tool** fills `@@OPERATOR@@` and `@@REPO@@` in tracked files from the settings, enables every installed unit and not only timers, and knows the states `DISABLED`, `STALE` and `SKIP`. For a stale file it prints the command that removes it.
- **The backup engine** takes paths with `{repo}`, `{backup_dir}`, `{operator}` and `{operator_home}` placeholders, so the list carries no site value. The `platform` set no longer collects boot firmware files, and it fails if the settings file would end up inside it.
- **The restore drill** names an archive by its age in a PASS line and by its file name in a FAIL line.
- **The notifier** retries a failed all-clear every 30 minutes and no longer on every call. Its endpoint is passed to curl on standard input.
- **The health check** reads the TLS ports from `# site <port> <stack>` lines in the Caddyfile. A mirror that is switched off is a note in the log, not a daily alert. Temperature and throttling checks run only where the machine offers them.
- **The network probe** takes its router from the settings or the default route.
- **The operator session** runs the agent program named in `HOMELAB_AGENT_CMD` in a tmux session, instead of one fixed program. The charter is a general document that the wake-up line points to.
- **The stacks**: Uptime Kuma follows its version 2 image. Home Assistant's Bluetooth mounts and capabilities are commented out as an option. Every stack reads its time zone and names from the settings.
- **The README and its images.** The README has a quickstart, a "make it yours" path, a table of what is tested and a list of limits. The images are flat captures of real terminal sessions in a dark and a light version. The frosted-glass scenes, their renderer and their textures are removed.
- **The docs** were rewritten for the new layout: design decisions, backups and restore, monitoring and alerts, past failures as general lessons, the operator charter.

### Removed

- **Everything tied to one board**: the boot firmware backup, the zram swap unit, the CPU governor and network ring units, the journald and sysctl tuning, the Docker daemon settings.
- **Host firewall and intrusion configuration**: the ufw rule files and the fail2ban jail. They belong to the machine, not to this repository.
- **Stacks**: Dockge and Syncthing, and with them the `dockge` and `syncthing` backup sets.
- **The room and television automation**: the ambient lighting helper and its guard, the picture-mode script, the lighting scenes, and `docs/tv-ambient-lighting.md`. Home Assistant stays as an optional stack with a small example configuration.
- **`adguard/pin-update.sh`** and its timer, and the prober wake-up units.
- **`_host/watchdog-tests.sh`**: its cases are part of the new suite.

## 1.0.1

### Visual identity

- The README images were redrawn as panels of one control-room mimic board: navy enamel,
  engraved ivory, signal lamps (Saira and Martian Mono). Each feature gets its own
  instrument: panel meters, a locked-out breaker, an event printer, a synchroscope, an
  annunciator, discrepancy switches and standing orders. The content is unchanged: the
  same captured demo output, ports and timers. See `docs/readme/IDENTITY.md`.
- `scripts/readme-visuals.sh` now also renders the social preview, `docs/readme/social.png`.

### README and visuals

- The README was rebuilt around designed images in `docs/readme/`: a hero diagram, the
  numbers, a status board, the backup engine, the restore drill, the alert path, the drift
  check and the operator's charter.
- The terminal images show real output. `scripts/readme-demo.sh` runs the backup engine,
  the restore drill, `install.sh`, the failure notifier and the operator wake-up in a
  bubblewrap sandbox on synthetic data; `scripts/readme-visuals.sh` renders the images.
- The design decisions and the past failures moved to `docs/design-decisions.md` and
  `docs/past-failures.md`, unchanged in substance.
- The account name in paths and units is now the placeholder `pi`.

## 1.0.0: initial public release

A sanitized copy of the private repository of a home server, at that time a single-board computer.

**Included**
- Docker Compose stacks for AdGuard Home, Caddy, Vaultwarden, CouchDB, Home Assistant,
  Syncthing, Uptime Kuma, Dockge and Watchtower, with `.env.example` files listing the
  variable names.
- Host configuration under `_host/` at its live paths: systemd units and timers, ufw and
  `DOCKER-USER` rules, fail2ban, journald, sysctl, tmpfiles and Docker daemon settings,
  with a `MANIFEST` and `install.sh` to diff, apply, pull and bootstrap them.
- The backup engine and its list of sets, the weekly restore drill, the daily health check,
  the deduplicating notifier, the heartbeat gate, the network probe, and the scripts that
  keep the AI operator session running and wake it on alerts.
- The TV ambient lighting chain and the Home Assistant configuration around it.
- The pre-commit hook that refuses secrets, and a stubbed test suite (43 checks).
- Docs: architecture and design decisions, past failures, backups and restore, monitoring
  and alerts, the AI operator, TV ambient lighting, and a security policy.
- CI that runs syntax checks, shellcheck, a YAML parse, the backup config check, the
  stubbed tests and gitleaks on every push.

**Left out**
- A few services, their public endpoint, and their watchdogs and timers.
- Scripts that reach into other personal machines or data.
- The private runbooks, the operator's charter and its journal. The files in `docs/` are
  condensed public versions.

**Changed from the live repo**
- LAN addresses use `192.168.1.x`, tailnet addresses `100.64.0.x`, and the tailnet is
  `example-tailnet.ts.net`. Device IDs, MAC addresses and a session ID are placeholders.

# Contributing

homelab is the configuration of one home server kept as code: seven stacks, and the scripts that back them up, restore them in a weekly drill, watch them and install all of it from this repository.

## What is welcome, and what is not

Welcome:

- **A fix with a test.** A refusal that does not fire, a check that reports the wrong thing, an alert that is sent twice or not at all.
- **A failure path the suite does not cover.** Break one step on purpose and expect that step's own sentence, the way [`tests/02-backup.sh`](tests/02-backup.sh) and [`tests/03-restore-drill.sh`](tests/03-restore-drill.sh) do.
- **Something under [Limits](README.md#limits) made untrue,** with the proof: a run on arm64 or on another distribution, another package manager for the check for waiting updates. Say what was run and what it printed.
- **A correction to the docs,** where a page says something the scripts do not do.

Not taken:

- **A value that belongs to one site.** No address, home path, account or tailnet name goes into a script, a unit or a compose file. What differs from one house to the next is a setting in [`homelab.conf.example`](homelab.conf.example), and the `site` check refuses the rest.
- **An orchestrator, a metrics stack, a cloud backup target or hardware tuning.** They are [left out on purpose](docs/design-decisions.md#what-is-deliberately-not-here).
- **Pinned image versions.** Following `latest`, after the verified backup and a delay of three days, is [a decision](docs/design-decisions.md#updates).
- **A part the rest cannot do without.** An optional part is one setting, and with it off everything else still installs, checks and reports healthy. [`tests/07-optional-parts.sh`](tests/07-optional-parts.sh) proves that for each one.
- **Anything real.** No `.env`, settings file, database or key, and no real name or address in a test. The `.gitignore` is a whitelist and the pre-commit hook is the second line; both are described in [SECURITY.md](SECURITY.md).

## What you need

- **A Linux machine with bash 5**, and git, sqlite3, jq, tar, openssl, python3 and make. That is everything the test suite and the demo use. CI runs them on Ubuntu 24.04 with sqlite 3.45 and jq 1.7; they pass the same with bash 5.3, sqlite 3.54 and jq 1.8.
- **For the static checks, whichever of these you have:** shellcheck, yamllint, actionlint, gitleaks, caddy, `systemd-analyze`, and `docker compose`, which is only asked to parse the compose files and talks to no daemon. A check whose tool is missing is skipped and named. CI installs all of them and pins yamllint 1.37.1, actionlint 1.7.12, gitleaks 8.30.1 and caddy 2.11.9.

No root, no running Docker, no network and no server.

## Working on it without touching a server

The scripts in [`_host/`](_host) exist to change a server. Started bare, `_host/install.sh` asks for root through `sudo` and compares its files with the machine it is on, `--apply` installs them, and `homelab-backup` and `homelab-restore-drill` read and write under `/var`. The steps in [`ci/e2e/`](ci/e2e) install units, create a Docker network and start containers. **Do not start any of them by hand on a machine you care about.** Three things let you work on all of it without doing so.

1. **A directory that stands in for `/`.** Every script reads `HOMELAB_ROOT`, as a build reads `DESTDIR`: settings come from `$HOMELAB_ROOT/etc/homelab`, state goes to `$HOMELAB_ROOT/var/lib/homelab`, and an absolute path leads into that directory. With `HOMELAB_UNPRIVILEGED=1` a script does not insist on root and changes no owner. The test suite sets both for every script it starts, and builds the directory fresh each time: a settings file, a checkout of this repository at `/srv/homelab`, and invented data for every stack ([`tests/lib.sh`](tests/lib.sh), `estate_new`).
2. **Stand-ins for every command that reaches outside.** [`tests/fakes/`](tests/fakes) holds `docker`, `curl`, `systemctl`, `journalctl`, `sudo`, `ssh`, `rsync`, `iptables`, `tailscale`, `dig` and the rest. Each one records how it was called and answers from files the test wrote. The `PATH` of a script under test holds those stand-ins and a short list of plain tools, and nothing else, so a command nobody thought of does not exist for it: a forgotten stand-in is an error, not a side effect on your machine. The stand-in `systemctl` really runs the installed unit files, so the chain from a failed unit to its one alert is exercised too.
3. **A machine that is thrown away.** What stand-ins cannot prove (real containers, real systemd, a real HTTP endpoint) runs in the CI job `e2e`, on a hosted runner that exists for that one run. The same eight steps run on your machine against the stand-ins as `tests/run.sh e2e`. To run them for real, use a machine of your own that you can delete afterwards; the header of [`ci/e2e/run.sh`](ci/e2e/run.sh) has the two commands.

`make test`, `make lint`, `make verify` and `make demo` stay inside these limits. They write under a temporary directory and remove it when they end.

## Your first change

There is nothing to build.

```console
$ git clone https://github.com/gallowforge/homelab && cd homelab
$ install -m 755 _host/git-hooks/pre-commit .git/hooks/pre-commit
$ make test
$ make demo
```

`make test` ends with a line that starts with `RESULT:` and says `all passed`. `make demo` runs the README's terminal sessions on synthetic data, with the real scripts: a backup, a restore drill, an alert and its all-clear, a drift and its repair.

Now change something. Each program in [`_host/usr/local/sbin/`](_host/usr/local/sbin) starts with what it does, its options and its exit codes. Find the test file that covers it, add the check first, and run that file alone until it passes:

```console
$ tests/run.sh backup
$ VERBOSE=1 tests/run.sh backup notify
```

## Where things are

```
adguard/ caddy/ couchdb/ homeassistant/ uptime-kuma/ vaultwarden/ watchtower/
                    one stack each: docker-compose.yml and .env.example
homelab.conf.example  every setting, with a comment
_host/              what is installed on the server, laid out as it is there
  install.sh          drift check, --apply, --bootstrap
  MANIFEST            every host file this repository owns, with mode and owner
  usr/local/sbin/     the programs: homelab, homelab-backup, homelab-restore-drill,
                      homelab-health, homelab-notify and the watchdogs
  usr/local/lib/homelab/   common.sh (settings and helpers) and checks/, one file
                      for each group of health checks
  etc/                systemd units and timers, backups.conf, the other host files
  git-hooks/          the pre-commit hook
tests/              run.sh, lib.sh, fakes/, and one file for each subject (01 to 10)
ci/                 lint.sh (static checks), e2e/ (the end-to-end steps),
                    fake-notifier.py (the endpoint that counts alerts)
scripts/            readme-demo.sh and readme-visuals.sh, behind make demo and make shots
docs/               the reasoning, the runbooks, and the README pictures
```

## Tests

| What | Command | Needs |
| --- | --- | --- |
| Everything below, static checks first | `make verify` | Nothing beyond the tools above |
| The test suite | `make test` | No root, no Docker, no network |
| Some of its files | `tests/run.sh backup notify` | The same |
| The static checks | `make lint` | The same; a missing tool is a skip |
| The static checks as CI runs them | `STRICT=1 make lint` | Every tool listed above |
| The end-to-end steps against stand-ins | `tests/run.sh e2e` | No root, no Docker, no network |
| The end-to-end steps for real | the CI job `e2e` | Root, Docker and a machine to throw away |

- **The suite** is ten files in [`tests/`](tests), `01-settings.sh` to `10-e2e.sh`. `tests/run.sh` runs each in its own shell, side by side, and takes words to pick files by name. `VERBOSE=1` prints every check and not only the failures, `JOBS=1` runs one file at a time, and `KEEP=1` keeps the temporary directory and prints where it is.
- **A test** names itself with `t "..."`, starts a real script with `run`, and compares with `eq`, `has`, `hasnt`, `like`, `works` and `refuses`. `estate_new` gives it a fresh stand-in server and `estate_healthy` one where every check passes. `fakebin`, `container` and `setting` change one thing about it, and `fake_calls` lists what the script tried to reach. All of them are in [`tests/lib.sh`](tests/lib.sh).
- **The static checks** are one script, [`ci/lint.sh`](ci/lint.sh): `bash -n` and shellcheck on every shell script, `py_compile`, `docker compose config` for every stack, `systemd-analyze verify` on the units, yamllint, actionlint, `caddy adapt` in both certificate modes, a search for values that belong to one site, and gitleaks over the whole history.

## What CI runs

[`ci.yml`](.github/workflows/ci.yml) has two jobs, on every push and pull request, both on Ubuntu 24.04.

1. **`verify`** installs the tools, the downloaded ones at a pinned version and checksum, then runs `STRICT=1 make lint` and `make test`. With `STRICT=1` a missing tool is a failure.
2. **`e2e`** is a real install on the runner: it starts `ci/fake-notifier.py` as the endpoint that counts alerts, then runs the eight scripts in `ci/e2e/` in order. They write the settings file, install from scratch, bring up Caddy, Vaultwarden and CouchDB, take a backup through the real unit, pass the restore drill, run the health check, remove the vault's signing key and require exactly one alert and one all-clear, and end with no drift.

## Before a change is merged

- **A test that fails without it.** For a refusal, the test makes that one step fail and expects its sentence.
- **`make verify` passes,** and CI is green, both jobs.
- **The files that list things still list everything.** A new host file goes into [`_host/MANIFEST`](_host/MANIFEST), a new setting into [`homelab.conf.example`](homelab.conf.example) with a comment; a test fails for either one that is missing.
- **Words kept true.** A script's header, the page in [`docs/`](docs) that describes what you changed, and the README. The README states how many checks each test file holds: update the table and the total when they move.
- **A line in [CHANGELOG.md](CHANGELOG.md)** under `Unreleased`, in `Added`, `Fixed` or `Changed`, and what someone who runs a server has to do, when it is anything more than pull and `--apply`.
- **Nothing real.** Addresses from the documentation ranges, names under `example.com`, invented data.

## Bugs and security

Open an [issue](https://github.com/gallowforge/homelab/issues) for a bug: the command, what it printed, what you expected, the distribution and the versions of bash, systemd and Docker. Take addresses, names and anything secret out of the output first.

A committed secret, or a default that would be unsafe on someone else's server, goes through [SECURITY.md](SECURITY.md), not a public issue.

## Licence

homelab is under the [MIT licence](LICENSE). A contribution is made under the same licence.

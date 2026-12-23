# Security

This repository is the public copy of the configuration of a home server. It publishes no running service. The useful reports are about what is in the files: a secret that slipped through, or a published default that would be unsafe for someone who uses it.

## Threat model

**What is exposed.** Nothing, by default. No port is forwarded and no service has a public name. Remote access, if you switch it on, goes through a private overlay network (`HOMELAB_TAILNET`).

**Who can reach what.**
- *Devices on the home network:* DNS on port 53, and each app through the TLS front door on its own port. Home Assistant, if used, also listens on the host network.
- *Devices on the tailnet:* the same TLS ports.
- *Anything else:* nothing. `homelab-docker-guard` keeps Docker-published ports closed to every source except the home network, the tailnet and other containers, because Docker publishes ports past the usual host firewall rules ([the reasoning](docs/design-decisions.md#the-docker-port-guard)). The daily health check alerts if its rules are gone.
- *Containers:* the vault, the notes database and the prober have no host port at all. They are reachable only through the front door's Docker network.

**What is defended against.** A curious or compromised device on the home network, a secret committed to the repository, a secret travelling inside a backup, an alert that leaks a credential, and an unsafe default carried into someone else's server.

**Accepted risks, written down.**
- The updater holds the Docker socket, which is root on the host. It has no network listener.
- Images follow `latest`. A compromised upstream release would be applied after its three-day delay ([Updates](docs/design-decisions.md#updates)).
- The optional AI operator runs with the operator account's rights, bound by a [written charter](docs/operator-charter.md) and stoppable with one command. The charter is a set of rules, not a sandbox.
- The port guard covers IPv4 only.
- Physical access to the server is not defended against by anything in this repository.

## How secrets are handled

- **Never in git.** Site values are in `/etc/homelab/homelab.conf` (mode 640), which is not in the repository. Each stack's passwords are in a `.env` next to its compose file, mode 600, never tracked. The `.env.example` beside it lists the variable names with empty values.
- **The `.gitignore` is a whitelist.** Everything is ignored unless listed, so a new data directory, database or key file cannot be committed by accident.
- **A pre-commit hook is the second line.** [`_host/git-hooks/pre-commit`](_host/git-hooks/pre-commit) refuses secret-bearing file types (`.env`, the settings file, databases, keys) and added lines that match known secret shapes. It prints only `file:line` and the rule name, never the matched text.
- **CI is the third.** gitleaks scans the full history on every push, and a static check fails the build if a private address, a home path or a real tailnet name appears in a tracked file ([`ci/lint.sh`](ci/lint.sh)). The one gitleaks allowlist entry, in [`.gitleaks.toml`](.gitleaks.toml), is a reviewed false positive: archive names of the backup set that is called `secrets`.
- **Backups do not carry secrets where they should not go.** The `secrets` set never leaves the server through `homelab-backup-push`, which refuses to run rather than send it. The `platform` set, which does travel, has `forbid` rules in [`backups.conf`](_host/etc/homelab/backups.conf): an archive that would contain a `.env`, the settings file, a private key or saved network credentials fails instead of being written.
- **Alerts and logs do not carry them either.** The notifier passes its endpoint to curl on standard input, so it is never in a process list or a log line. The failure notifier removes anything that looks like a credential from the log lines it quotes. The restore drill compares secret files and never prints them. The health check alerts when the settings file, the backup directory or a `.env` becomes readable by other accounts.
- **Every value in this repository is invented.** Addresses come from the documentation ranges (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`), names end in `example.com` or `example-tailnet.ts.net`.

## Reporting

**In scope**
- A secret, token, private key or real address committed anywhere in the history.
- An unsafe default in a published config or script: a port bound wider than documented, a missing authentication step, a guard rule that does not do what its comment says, a script that could leak a secret into logs or notifications.
- A gap in the pre-commit hook, the static checks or the backup `forbid` rules that would let a secret through.

**Out of scope**
- Problems in your own deployment caused by changing these files.
- Attacks that need physical access to the hardware, or root on a device that is already inside the home network.
- Vulnerabilities in the upstream projects (AdGuard Home, Vaultwarden, Caddy and others). Report those to the project.
- Findings from automated scanners without a concrete path to harm.

**How.** Email `ali@gallowforge.dev` with what you found and where (file and commit). Please do not open a public issue for a committed secret; the secret has to be rotated first, then the history dealt with.

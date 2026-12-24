# Backups and restore

Three programs, one list. [`backups.conf`](../_host/etc/homelab/backups.conf) says what is backed up. `homelab-backup` writes and verifies the archives every night, `homelab-restore-drill` restores them every week, and `homelab-health` alerts when a set has not been verified recently. A set you add to the list gets all three without a change to any script.

## What is backed up

| Set | Type | What it holds | Kept |
| --- | --- | --- | --- |
| `adguard` | dir | AdGuard Home's settings, filters, rewrites | 14 days |
| `couchdb` | dir | every database, and the local configuration | 14 days |
| `kuma` | sqlite | Uptime Kuma's monitors, settings and history | 7 days |
| `vaultwarden` | sqlite | the vault database, the signing key `rsa_key.pem`, attachments | 14 days |
| `homeassistant` | link | the encrypted backups Home Assistant makes itself | 7 days |
| `platform` | files | this repository as a git bundle, the installed host files, the package list, the image digests in use | 30 days |
| `secrets` | files | the settings file, every stack's `.env`, the TLS key, saved network credentials | 14 days |

A set tied to a stack (`stack = ...`) exists only while that stack is in `HOMELAB_STACKS`. `platform` and `secrets` always exist.

Archives are `<backup dir>/<set>/<set>_YYYYmmdd_HHMMSS.tar.gz`, owned by root, mode 600, in a directory of mode 700. "Kept" is an upper bound on age with one exception that always wins: the newest three archives of a set are never deleted.

The four types:

- **sqlite** copies a live database with SQLite's online backup, so the app keeps running, then runs `PRAGMA quick_check` on the copy. A `count` table has its rows counted and recorded.
- **dir** archives chosen folders under one root.
- **link** is for an app that makes its own backups and rotates them away. Every finished one is hardlinked into the set, so it outlives the app's rotation without using more disk.
- **files** collects named paths from anywhere on the server, plus generated members: the repository bundle, the crontabs, the package list, the image digests, a system summary.

## How a set is verified

A set counts as backed up only when all of this held, in this order:

1. For a sqlite set, the content is checked before anything is packed. The database is copied with SQLite's online backup, `quick_check` of the copy said `ok`, a `count` table that had rows at the last verified run still has rows, and a `same` question got the answer the live database gives. A set that fails here writes no archive at all.
2. The archive was written to a temporary name, `<archive>.partial`, and is not empty.
3. Its member list was read back from that file and every `require` pattern matched a member.
4. No member matched a `forbid` pattern. This is what keeps a `.env` or a private key out of a set that is allowed to leave the server.
5. Only now is the archive given its final name. Then anything older than `keep` is pruned, except the newest three, and the set's status file is written.

So a final name always means "verified", and everything that comes later relies on that. The restore drill takes the newest archive of a set. The mirror push sends whole folders and leaves behind anything still named `.partial`. Pruning protects the newest three by name. A person restoring in a hurry picks by name too. An archive that fails step 3 or 4 never had a final name, not for a moment, and a run that is killed halfway leaves a `.partial` that the next runs ignore and later delete.

A link set has no archive of its own. Each finished backup the app made is listed and held against `require`, and only then linked into the set.

If any step fails, the set logs one `FAILED <set>: <why>` line, its new archive is removed, nothing of that set is pruned, its status file keeps the time of the last verified run, and the run goes on with the next set. The run then exits 1, which makes systemd start the failure unit, which sends one alert that quotes the `FAILED` line.

```console
$ sudo homelab-backup --check-config     # parse and validate the list
$ sudo homelab-backup --only vaultwarden # one set now
$ sudo homelab-backup --list-sets        # name, type, keep, max age
```

## The weekly restore drill

`homelab-restore-drill` restores the newest archive of every set into RAM, so the disk takes no writes, and proves the copy is usable.

| Type | What a PASS proves |
| --- | --- |
| sqlite | `PRAGMA integrity_check` is `ok`. The `count` table can be counted, and is not empty while the live one has rows. Every `identical` file equals the live file byte for byte. For the vault that is the signing key. |
| dir | The archive extracts. Every `require` member is there and no `forbid` member. Every `expect` member contains its expected line. |
| link | The newest linked backup opens as a tar and lists its members. |
| files | The git bundle clones, and its HEAD is the live HEAD or an ancestor of it. Every restored file equals the live file, or is listed as `volatile`, or was changed after the archive was written, which is noted and not failed. |

A PASS line names the archive by its age and says what was proven:

```console
$ sudo homelab-restore-drill
PASS adguard (0h old): 1 file restored, required members present, AdGuardHome.yaml has the expected content
PASS couchdb (0h old): 3 files restored, required members present
PASS kuma (0h old): integrity_check ok, monitor=4 (live now 4)
PASS vaultwarden (0h old): integrity_check ok, users=2 (live now 2), rsa_key.pem identical to live
PASS homeassistant (0h old): Automatic_backup_two.tar opens, 2 members, link count 2, mode 600
PASS platform (0h old): 40 files identical to live, git bundle clones at 1f64755 (57 files, 0 commits behind live)
PASS secrets (0h old): 6 files identical to live
restore drill: 7 passed, 0 failed in 0s (restored copies deleted)
```

Secret files are compared, never printed. Everything restored is deleted at the end, also when the drill is interrupted. A failing set fails the unit, and one alert quotes its `FAIL` line.

The drill does not start a second copy of an application from the restored data. It proves the archive is complete and readable; [Restoring](#restoring) is the procedure for using one.

## Where the copies live

An archive on the same disk as the data is protection against a bad update, not against a dead disk.

**Push.** `HOMELAB_MIRRORS` lists rsync destinations. `homelab-backup-push` runs every twenty minutes and sends the verified archives to every destination that is reachable right now. An archive that still has its temporary name stays on the server. A laptop that is asleep is not an error. Directories arrive as mode 700 and files as 600, nothing is ever deleted at the destination, and a changed host key stops the push.

**Pull.** A machine that cannot be reached from the server can fetch the archives itself, and end its job by telling the server that it did:

```console
$ rsync -rt --chmod=D700,F600 --rsync-path='sudo rsync' --exclude secrets --exclude adhoc --exclude '*.partial' \
    alex@homelab.example.com:/var/backups/homelab/ /srv/backups/homelab/
$ ssh alex@homelab.example.com sudo homelab-backup-push --stamp desktop.example.com
```

Either way the server records when a copy last left and where it went. The health check alerts when none left for `HOMELAB_MIRROR_MAX_H` hours (default 36). With no mirror configured and nothing pulling, that is not an alert; it is a line in the daily log and a warning from `homelab doctor`, because it is a decision and not a fault.

**The `secrets` set stays home.** It holds plaintext credentials. `HOMELAB_MIRROR_EXCLUDE` names the sets that never travel, `secrets` by default, and the push refuses to run rather than send one. Copy that set by hand to one encrypted disk you control. Without it a rebuild still works, with new passwords and a new signing key.

## Adding a set

1. Add a section to `_host/etc/homelab/backups.conf`. The header of that file documents every key. A folder of files is usually this much:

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

   `require` is what turns "an archive was written" into "the archive has what matters". `expect` gives the drill one line to look for in a restored file. For a SQLite database use `type = sqlite` with `db` and a `count` table.
2. Commit it, install it and try it. The installer only installs committed files:

   ```console
   $ git commit -am "Back up the wiki"
   $ sudo ./_host/install.sh --apply etc/homelab/backups.conf
   $ sudo homelab-backup --check-config
   $ sudo homelab-backup --only wiki
   $ sudo homelab-restore-drill wiki
   ```

3. Nothing else. The nightly run, the weekly drill and the freshness alert now include the set. If it holds secrets, add its name to `HOMELAB_MIRROR_EXCLUDE`.

## Hand-made snapshots

Before risky work, copy what you are about to touch into `<backup dir>/adhoc/<date>-<reason>/`. Every full backup run deletes top-level entries there that are older than `adhoc_days` (30). Something to keep for good goes in `<backup dir>/archive`, which nothing prunes. Neither folder is ever pushed to a mirror.

## Restoring

### One set, on a running server

1. `sudo homelab maintenance on`, then stop the stack: `homelab compose <stack> stop`.
2. Move the current data aside into `<backup dir>/adhoc/<date>-restore-<set>/`. Never delete first.
3. Extract the archive you want with `sudo tar -xzf`, into the place the set's entry in `backups.conf` names.
4. Check it (for a database, count a table), start the stack, test it from a client, then `sudo homelab maintenance off`.

Rules for every SQLite restore, each learned the hard way:

- The container is stopped, or not created yet, while its database is replaced.
- Delete stale `-wal` and `-shm` files next to the database first. An old write-ahead log replayed onto a restored database corrupts it.
- Always `sudo tar`. The archives are root-only, a tar without root fails with an error that is easy to miss, and SQLite then creates an empty database and calls it `ok`.
- Count a table before the app starts. Zero, or "no such table", means the extract did not happen.
- Restore the vault's database and its `rsa_key.pem` from the same archive. Without the key every client has to sign in again.

**Rolling back an image.** The updater deletes replaced images, but the `platform` set records every container's image digest in `generated/docker-images.txt`. Pin `image: <name>@sha256:<digest>` in the compose file, and restore the data set from before the update if the new version changed the database.

### A whole server, from nothing

Every step can be repeated. What is lost is whatever changed since the newest archive that left the old server.

1. **Keep the house online.** If this server was the first resolver, the second one is already answering ([Two resolvers](design-decisions.md#two-resolvers)). Nothing to do.
2. **A new system.** Any Linux with systemd, Docker with the compose plugin, git, sqlite3, jq, curl and rsync. Create the operator account and give the server its old address.
3. **The repository.** Take the newest `platform` archive from a mirror. Its `generated/repo.bundle` is this repository with your own commits: `git clone repo.bundle /srv/homelab`.
4. **The settings.** Extract the `secrets` archive: it restores `/etc/homelab/homelab.conf`, every stack's `.env` and the TLS key. Without that archive, write the settings file again from the example and choose new passwords.
5. **The host files.** `sudo ./_host/install.sh --bootstrap`, then `sudo ./_host/install.sh --apply`. The next `sudo ./_host/install.sh` must end with `RESULT: no drift`, and `homelab doctor` with `RESULT: settings OK`.
6. **The data, before the first start of each stack.** Extract each set's newest archive into the place `backups.conf` names, following the SQLite rules above. Order: the resolver first, then the vault, then the rest, and the prober last, because it alerts about everything that is not up yet from its first minute.
7. **Start.** `homelab up`. Home Assistant restores from its own encrypted backup on its first screen, with the key from the `secrets` set.
8. **Prove it.** `sudo homelab-backup`, then `sudo homelab-restore-drill`, then `sudo homelab-health --dry-run` must say `all healthy`.
9. **Check like a user**, not like an administrator: a device on the network resolves a name and loads a page, every HTTPS link opens with a valid certificate, a password client syncs without a new sign-in, a note edited on one device appears on another.
10. **Clean up.** Delete the extracted copy of the `secrets` archive.

The CI job `e2e` rehearses the first half of this on every commit: a fresh machine, the settings file, bootstrap, apply, three stacks, a backup and a drill. Restoring real data onto a new machine is the part only you can rehearse. Do it once before you need it, on a spare machine, with every port bound to `127.0.0.1` and the prober on a network with no way out.

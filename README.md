# 🚀 Sort-Mirrors

An interactive Bash script that finds, tests, and applies the fastest package mirrors for **Arch Linux**, **Ubuntu**, **Debian**, and **CachyOS**.

It fetches the official mirror lists, checks which mirrors are working and up to date, measures their real download speed, and safely applies the fastest ones to your system.

## ✨ Features

- **Reliable results:** A mirror must answer with valid files for your release and for every architecture you use (including multiarch, such as i386). Dead, incomplete, outdated, and expired mirrors are rejected, and so are block or login pages.
- **Real speed test:** Mirrors are first tested in parallel for latency, then the best ones are compared by download speed. Your current mirror is tested too, so cloud mirrors such as `*.ec2.archive.ubuntu.com` are only replaced by faster ones.
- **Keeps your configuration:** On Ubuntu and Debian only the mirror address is changed. Your components, suites, options, comments, security updates, and third-party repositories stay as they are. If you use HTTPS, only HTTPS mirrors are considered.
- **Both APT formats:** Supports `sources.list` and DEB822 (`.sources`) files.
- **CachyOS CPU levels:** Writes the correct paths for the `x86_64`, `x86_64_v3`, and `x86_64_v4` mirrorlists.
- **Safe:** Shows the changes and asks before applying them, backs up the files every time it changes them, and can restore any backup.

## 📦 Supported Distributions

| Distribution   | Mirror Source                          | Changed Files                                                   |
| :------------- | :------------------------------------- | :-------------------------------------------------------------- |
| **Arch Linux** | `archlinux.org/mirrorlist/`            | `/etc/pacman.d/mirrorlist`                                      |
| **CachyOS**    | `packages.cachyos.org/mirrors`         | `/etc/pacman.d/cachyos*-mirrorlist`, `/etc/pacman.d/mirrorlist` |
| **Ubuntu**     | `launchpad.net/ubuntu/+archivemirrors` | Ubuntu entries in `/etc/apt/sources.list` and `sources.list.d/` |
| **Debian**     | `debian.org/mirror/list-full`          | Debian entries in `/etc/apt/sources.list` and `sources.list.d/` |

**Derivatives:**

- Linux Mint, LMDE, MX Linux, elementary OS, KDE neon, Pop!\_OS, Zorin OS, and other systems with `ubuntu` or `debian` in `ID_LIKE`: only entries that point to the Ubuntu or Debian archive are changed. The distribution's own repositories are not touched. If there is no such entry, nothing is changed. This can be the case on Pop!\_OS, which may use its own copy of the Ubuntu archive.
- EndeavourOS, Garuda, and ArcoLinux: the Arch Linux mirrorlist is updated.
- Manjaro, Kali, Artix, and others with their own repositories are **not supported**. The script stops without changing anything.

The Arch Linux and CachyOS mirrors only support `x86_64`. Ubuntu and Debian work on every architecture their mirrors carry.

## 📥 Installation & Usage

```bash
git clone https://github.com/amirmwhdi/sort-mirrors.git
cd sort-mirrors
./sort-mirrors.sh
```

Run it as your normal user. It uses `sudo` only to write the files.

| Option           | Description                                        |
| :--------------- | :------------------------------------------------- |
| `-n, --dry-run`  | Show what would change, without changing anything  |
| `-y, --yes`      | Do not ask for confirmation                        |
| `--target NAME`  | CachyOS only: `cachyos`, `arch`, or `both`. Without it, a menu asks. |
| `--list-backups` | List the available backups                         |
| `--restore [ID]` | Restore a backup (default: the newest one)         |
| `-h, --help`     | Show the help                                      |

Options can also be written as `--target=both`, and short ones combined, as in `-ny`. The exit status is `0` on success and `1` on failure.

### Requirements

- Bash 4.4 or newer and `curl`
- GNU coreutils (`date -d`, `chmod --reference`, `od`, `cksum`), `awk`, `sed`, `grep`, and findutils (`find`, `xargs`), which every supported distribution has
- `dpkg` on Ubuntu and Debian
- `sudo`, unless you run it as root

Minimal installations may not have `curl` or `sudo`.

## 🛠️ How It Works

1. **Identify:** Reads `/etc/os-release`. On Ubuntu and Debian the release is taken from your APT sources.
2. **Fetch:** Downloads the official mirror list, with a fallback if it is not available.
3. **Test:** Requests a small file from every mirror and from your current one in parallel, checks its contents, and sorts them by response time.
4. **Verify:** Checks that the best mirrors have all the repositories and architectures you use, and compares their age with the official mirror. A mirror is outdated if it lacks a change that has been out for a day or is more than two days behind. APT files whose `Valid-Until` date has passed are rejected too.
5. **Measure:** Downloads up to 4 MB from each of them, one at a time.
6. **Apply:** Shows the changes, asks for confirmation, makes a backup, and replaces the files. APT gets the fastest mirror, pacman gets the five fastest.

Testing hundreds of mirrors can take a few minutes on a slow connection.

## ♻️ Backups

Every time the script changes files, it first saves them to a new directory in `/var/backups/sort-mirrors/`. Nothing is saved if you decline or use `--dry-run`. Backups are small and are never deleted automatically; remove old ones with `sudo rm -r /var/backups/sort-mirrors/ID`.

```bash
./sort-mirrors.sh --list-backups
./sort-mirrors.sh --restore                    # the newest backup
./sort-mirrors.sh --restore 20260102-150405    # a specific one
```

The current files are backed up before a restore, so running `--restore` twice undoes it.

## 🧩 Project Layout

```text
sort-mirrors.sh        options, distribution detection, loading of the modules
lib/
  ui.sh                messages, confirmation, sudo
  mirrors.sh           mirror lists, testing and ranking (select_mirrors)
  files.sh             preview, backups, atomic writes, restore (apply_changes)
  apt.sh               replacing the mirror in APT sources (apt_update_mirrors)
  apt-sources.awk      parser for sources.list and DEB822 files
  pacman.sh            pacman mirrorlist helpers
distros/
  ubuntu.sh debian.sh arch.sh cachyos.sh
tests/
  run.sh               test runner
  lib.sh               fake system root, fake web, checks
  test-*.sh            tests per area
  bin/curl             fake curl that serves files from the fake web
```

Modules receive their input as arguments and return results on standard output. The only shared settings are the command-line options, set once in `sort-mirrors.sh` and listed at the top of each file that reads them.

### Adding a distribution

1. Create `distros/NAME.sh` with a `NAME_main` function. It fetches the candidate mirrors and passes them to `select_mirrors` (or `apt_update_mirrors` for APT systems), then writes the result with `apply_changes`.
2. Map the `ID` from `/etc/os-release` to `NAME` in `detect_distro` in `sort-mirrors.sh`. Only that module is loaded.
3. Add tests in `tests/test-*.sh`.

## 🧪 Tests

The tests use a temporary directory and a fake `curl`, so they need no network or root access:

```bash
bash tests/run.sh                      # all tests
bash tests/run.sh tests/test-apt.sh    # one area
```

## 🔮 Roadmap

- [ ] **Manjaro Linux:** Dedicated support for `pacman-mirrors`.
- [ ] **Linux Mint:** Native Linux Mint mirror list integration.
- [ ] **Pop!\_OS:** Dedicated Pop!\_OS repository mirroring.
- [ ] **Kali Linux:** Native Kali rolling repository mirrors.

## ⚠️ Disclaimer

This script modifies critical system files. Although it makes a backup first, please use it with caution. Try `--dry-run` to see the changes in advance.

## 📜 License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## 🤝 Contributing

Contributions, issues, and feature requests are welcome! Feel free to check the issues page if you want to contribute.

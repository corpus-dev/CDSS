# CDSS

CDSS is a Bash utility for installing, updating, and managing the Cyber Corps Linux toolset. It detects the distribution, architecture, and init system, installs required base packages, creates service files, keeps configuration in one file, and exposes an interactive menu.

> Use CDSS only on systems you own or in environments where you have explicit authorization to run the related network actions.

#### [Українська версія](/README.md)

## Installation

Recommended method:

```bash
curl -fsSLo install.sh https://raw.githubusercontent.com/corpus-dev/CDSS/main/install.sh
# Review install.sh before running it
sudo bash install.sh
```

Fast method:

```bash
curl -sL https://raw.githubusercontent.com/corpus-dev/CDSS/main/install.sh | sudo bash -s
```

> **Note:** CDSS can run as `root` without installed `sudo`. If you are root — `sudo` is not required. For non-root users, `sudo` is required.

After installation:

- working directory: `/opt/cybercorps`
- command symlink: `/usr/local/bin/cdss`
- main configuration: `/opt/cybercorps/services/EnvironmentFile`
- main log for `mhddos` and `distress`: `/var/log/cdss.log`
- X100 log: `/opt/cybercorps/x100-for-docker/put-your-ovpn-files-here/x100-log-short.txt`

The installer installs the base packages `dialog`, `git`, `curl`, `sudo`, checks/installs the distribution-specific cron package, and clones the repository into `/opt/cybercorps`.

## Commands

```bash
cdss
```

Starts the interactive menu, checks for updates, applies the configuration patch, and automatically rotates `/var/log/cdss.log` (above 300 MB).

```bash
cdss --lang en
```

Starts the menu in English.

```bash
cdss --auto-install
```

Automatically installs protection, the firewall backend, DISTRESS, and on supported non-ARM32 systems also MHDDOS; starts MHDDOS, enables its autostart, applies the TCP port-range extension, and shows status.

```bash
cdss --restore
```

Stops active services, backs up `EnvironmentFile` (installer SHA256 is logged), safely removes the current installation, downloads the current `install.sh`, reinstalls CDSS, and restores the configuration.

```bash
cdss config
```

Prints the current `services/EnvironmentFile`.

```bash
cdss --uninstall
```

Stops `mhddos`, `distress`, and `x100`, disables autostart, removes all CDSS cron entries, removes systemd service files, removes `/usr/local/bin/cdss`, and deletes the installation directory after safe-path checks.

```bash
cdss --repair-runtime
```

Checks runtime-file permissions, canonical `ReadWritePaths`, and service files for all modules, recreates systemd symlinks, and restarts only active services whose unit file changed or that are in a `failed` state.

```bash
cdss --update-only
```

Runs only the update check, runtime-file reload, and runtime-environment repair. It is used by the `cdss_update_only` cron job (`*/5 * * * *`), so clients update automatically even without opening the menu.

## Main Menu

CDSS has four main sections:

- `Attack status` - shows the active service and recent log lines.
- `Port extension` - creates `/etc/sysctl.d/99-cdss-port-range.conf` with `net.ipv4.ip_local_port_range=16384 65535` and applies `sysctl --system`.
- `DDOS` - installs and manages `MHDDOS`, `DISTRESS`, and `X100`.
- `Security settings` - installs and manages the firewall backend and Fail2ban.

## Tools

| Tool | Support | What CDSS does |
|---|---|---|
| MHDDOS | `amd64`, `arm64`; does not support `386`, `arm32`, Void/runit | Downloads `mhddos_proxy_linux`, generates `mhddos.service`, manages start/stop/status, autostart, and cron schedules. |
| DISTRESS | `amd64`, `arm64`, `arm32`; systemd/openrc/runit; does not support `386` | Downloads `distress`, generates `distress.service`, manages start/stop/status, autostart, and cron schedules. |
| X100 | Docker + systemd + `amd64`/`arm64` | Installs/checks Docker, downloads `x100-for-docker.tar.gz`, configures `x100-config.txt`, creates `x100.service`, manages start/stop/status, autostart, and cron schedules. |

When one tool is started, CDSS stops the other active tools so multiple services are not running at the same time.

## Configuration

Main configuration file:

```text
/opt/cybercorps/services/EnvironmentFile
```

It contains these sections:

- `[mhddos]` - `user-id` (Corpus ID), `lang`, `copies`, `threads`, `proxies`, `ifaces`, `use-my-ip`, `extra-key`, `source`, `cron-to-run`, `cron-to-stop`.
- `[distress]` - `user-id` (Corpus ID), `use-my-ip`, `use-tor`, `concurrency`, `interface`, flood-related options, `proxies-path`, `source`, `cron-to-run`, `cron-to-stop`.
- `[x100]` - `itArmyUserId` (Corpus ID), `initialDistressScale`, `ignoreBundledFreeVpn`, `cron-to-run`, `cron-to-stop`.

The settings menu updates this file and regenerates the related service-file `ExecStart`.

### Getting a Corpus ID

Use the Telegram bot to obtain a Corpus ID: [Corpus Statistics Bot](https://t.me/corps_statistics_bot)

## Autostart And Scheduling

CDSS supports:

- systemd/openrc autostart for `mhddos`, `distress`, and `x100` when the platform supports it;
- root/system cron-based start and stop schedules for each tool;
- cron markers in the `# CDSS:<job_id>` format.

Void Linux with runit is partially supported: service enable/disable is not available and some flows need manual checks.

## System Security

Systemd services run as the dedicated `cdss` system user with `NoNewPrivileges=true`, `ProtectSystem=strict`, and explicit writable paths for logs, temporary files, and the X100 runtime directory.

The security section installs and configures:

- firewall backend from `platform_matrix.sh`: `ufw` for Debian/Arch/Void/Gentoo/Alpine families and `firewalld` for RHEL family;
- Fail2ban with `/etc/fail2ban/jail.d/cdss-ssh.conf`;
- firewall rules with deny incoming, allow outgoing, and SSH port `22` allowed.

## Platform Support

| Distribution | Family | Init | Status | Notes |
|---|---|---|---|---|
| Ubuntu | debian | systemd | Fully supported | |
| Debian | debian | systemd | Fully supported | |
| Fedora | rhel | systemd | Fully supported | |
| Rocky Linux | rhel | systemd | Fully supported | |
| AlmaLinux | rhel | systemd | Fully supported | |
| Oracle Linux (`ol`) | rhel | systemd | Fully supported | |
| Kali Linux | debian | systemd | Fully supported | |
| Parrot Security OS | debian | systemd | Fully supported | |
| Arch Linux | arch | systemd | Fully supported | |
| Manjaro | arch | systemd | Fully supported | |
| CentOS | rhel | systemd | Partial support | CentOS Stream is detected as full; other CentOS variants are partial. |
| Void Linux | void | runit | Partial support | Service and autostart limitations. |
| Alpine Linux | alpine | OpenRC | Partial support | `cronie`, `sudo`, and `ufw` come from the community repository. |
| Gentoo | gentoo | varies | Unsupported | Installation stops. |

Architecture normalization: `x86_64 -> amd64`, `i386/i686 -> 386`, `aarch64 -> arm64`, `armv6*/armv7*/armv8*` (including `armv6l`/`armv7l`/`armv8l`) / `armhf` / `arm32 -> arm32`.

## Updates

CDSS checks GitHub `version.txt` and stores the last-check timestamp in `/etc/environment` as `CDSS_DEPLOYMENT_VERSION`. If more than 5 minutes have passed and the version differs from the local one, a controlled force-sync runs: `git fetch` from the canonical upstream plus `git reset --hard FETCH_HEAD` (no `git clean`, so untracked runtime files and the X100 directory are preserved). `services/EnvironmentFile` is backed up first, user values for the `mhddos`/`distress`/`x100` sections are merged back afterwards, and runtime files are reloaded. On network or `fetch` errors the current working version is left untouched. Updates also run via the `cdss --update-only` cron job every 5 minutes.

## Release Check

The repository includes:

```bash
bash release_checklist.sh
```

It checks the platform matrix, `privileges.sh` presence, absence of a hardcoded package manager, README support tables, service security hardening, and Bash syntax for key files.

```bash
bash scripts/check.sh
```

Checks syntax (`bash -n`) of all shell files and helper function coverage.

## Troubleshooting

### `sudo: command not found`
If you run CDSS as non-root and `sudo` is not installed — the script will print an error and exit. Install `sudo` or run as `root`.

### No permissions on `/opt/cybercorps`
If root created the directory and subsequent non-root updates lack permissions — make sure `cdss` is run from the same user consistently.

### Service manager denies service management
On Void Linux with runit, support is partial: service enable/disable is unavailable. On Gentoo — full unsupported.

### Cron unavailable
If the cron package is not installed, automatic jobs will not work. Install the cron package manually: `apt-get install cron`, `dnf install cronie`, `apk add cronie cronie-openrc`, `emerge cronie`, etc.

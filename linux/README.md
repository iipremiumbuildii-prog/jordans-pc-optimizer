# Jordans Linux Optimizer

A small command-line tool for Linux. It changes GNOME privacy and desktop settings and turns off
systemd reporting services, keeps the old values, and can put them back. It is separate from the
Windows app and the macOS tool in this repository.

It downloads nothing and sends nothing. It removes no packages. The temp-file setting lets GNOME
delete old temporary files; the script deletes nothing itself.

## Requirements

- Linux with systemd, for the service groups
- A GNOME session, for the desktop groups (GNOME, Ubuntu, Fedora Workstation, Pop!_OS, Budgie)
- A normal user account; the script asks for `sudo` only when it changes a service
- `gsettings` from the GNOME desktop

On KDE, Xfce or another desktop, the GNOME groups are skipped. The service groups still run.
On a distribution without those services, the service group is skipped.

## Run

Download the script and start the menu:

```sh
curl -fsSL https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/refs/heads/main/linux/optimize-linux.sh -o optimize-linux.sh
bash optimize-linux.sh
```

The menu has four choices:

1. Apply all tweaks
2. Undo all tweaks
3. Show status
4. Quit

For a script or a terminal without a menu:

```sh
bash optimize-linux.sh --status
bash optimize-linux.sh --apply --yes
bash optimize-linux.sh --undo --yes
```

`--apply` asks for a yes before it changes anything. `--yes` skips that question. Use `--yes` only
when you have read the list below.

## What it changes

| Group | Settings after apply |
|---|---|
| GNOME usage reports | Technical problem reports off. Software usage statistics off. |
| GNOME recent files | Recent files are not remembered. Existing recent-file data is not deleted. |
| GNOME search providers | External search providers are off. Local search still works. |
| GNOME lock screen notifications | Notification text is hidden on the lock screen. |
| GNOME animations and hot corner | Desktop animations off. The top-left hot corner off. |
| GNOME clock and battery | Seconds, the date and the weekday are shown in the clock. The battery percentage is shown. |
| GNOME sound effects | Event sounds and input feedback sounds off. |
| GNOME file manager | Hidden files shown. Folders sort first. |
| GNOME touchpad and mouse | Tap to click on. Natural scroll off. Middle-click emulation on. |
| GNOME window behaviour | Resize windows with the right mouse button. |
| GNOME lock screen security | The lock screen stays on. |
| GNOME temp file cleanup | GNOME removes old temporary files. |
| Crash reporting services | `apport`, `whoopsie` and ABRT are stopped and disabled when they are installed and can be disabled. |
| Login news | The Ubuntu `motd-news` timer is stopped and disabled. |

The script applies only the groups that exist on the system. A skipped group prints the reason.

## Undo

Before the first change, the script saves the old value in `~/.jordans-linux-optimizer/backup.tsv`:
one line for each `gsettings` key and one line for each systemd unit. Undo sets each key back and
returns each unit to its earlier enabled and active state.

The saved file stays after Undo. Run Apply again and it keeps the first saved values. Remove
`~/.jordans-linux-optimizer` only if you no longer want the undo history.

## Safety

- The script refuses to run as root. Run it as your normal user. It calls `sudo` only for
  `systemctl`.
- It removes no packages and deletes no files itself. The temp-file setting enables GNOME's normal
  cleanup of old temporary files. It changes no browser settings.
- It uses no network. The `curl` line above is a download that you start. The script itself does
  not download anything.
- GNOME settings apply to the user who runs the script.
- A distribution update can turn a service back on, or reset a setting. Run
  `bash optimize-linux.sh --status` after an update.
- A unit that cannot be disabled (for example a static unit) is skipped. The script does not mask
  units or edit unit files.

## Not covered

These are left to the desktop or the distribution: KDE Plasma, Xfce and Cinnamon settings, package
manager telemetry, browser telemetry, firewall rules, app removal, and deeper file cleanup. They
need a different tool for each desktop or distribution.

## Checks

The script passes `bash -n`. Its logic was run on a non-Linux host with simulated `gsettings` and
`systemctl` commands: apply, status, a second apply, Undo, a KDE session that skips only the GNOME
groups, and restore of a unit that was enabled but not running. That run covers all 22 GNOME
settings. It has not yet been run on a real Linux desktop. If a group shows `failed`, send the
output, your distribution and your desktop.

# Jordans Mac Optimizer

A small command-line tool for macOS. It turns off six groups of privacy and cleanup settings and
can put the old values back. It is separate from the Windows app in the repository root.

It downloads nothing and sends nothing. It changes only the settings listed below.

## Requirements

- macOS 11 (Big Sur) or later
- Terminal
- An administrator account (the script asks for your password once)

## Run

Download the script and start the menu:

```sh
curl -fsSL https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/refs/heads/main/mac/optimize-mac.sh -o optimize-mac.sh
bash optimize-mac.sh
```

The menu has four choices:

1. Apply all tweaks
2. Undo all tweaks
3. Show status
4. Quit

For a script or a terminal without a menu:

```sh
bash optimize-mac.sh --status
bash optimize-mac.sh --apply --yes
bash optimize-mac.sh --undo --yes
```

`--apply` asks for a yes before it changes anything. `--yes` skips that question. Use `--yes` only
when you have read the list below.

## What it changes

| Group | Settings after apply |
|---|---|
| Apple personalized ads | Personalized ads off. Advertising identifier off. |
| Safari search and download privacy | Search suggestions off. Safari Suggestions off. Search engine suggestions off. Top hit not preloaded. Do Not Track header on. Downloaded files do not open by themselves. |
| Recent apps in the Dock | Recent applications are not shown in the Dock. |
| Crash Reporter dialogs | The "application quit unexpectedly" dialog is hidden. Crash logs are still written. |
| Mac analytics and app developer sharing | Automatic analytics submission off. Sharing with app developers off. |
| DS_Store files | No `.DS_Store` files on network volumes and USB drives. Existing files are not deleted. |

Safari must be quit and opened again before its changes show. The script restarts the Dock and
Finder for you.

## Undo

Before the first change to a setting, the script saves its old value and type in
`~/.jordans-mac-optimizer/backup.tsv`. Undo puts each old value back. If the setting did not exist
before, Undo deletes the key again.

The script does not save a whole preferences file. It saves one key at a time, so a later change to
another setting in the same app is not overwritten.

The saved file stays after Undo. Run Apply again and it keeps the first saved values. Remove
`~/.jordans-mac-optimizer` only if you no longer want the undo history.

## Safety

- The script refuses to run as root. Run it as your normal user. It calls `sudo` only for the two
  analytics settings.
- It changes no files outside the settings above. It does not remove apps, delete files, change
  Siri, change Spotlight indexing, turn off Gatekeeper or change System Integrity Protection.
- It uses no network. The `curl` line above is a download that you start. The script itself does
  not download anything.
- A macOS update can reset a privacy setting. Run `bash optimize-mac.sh --status` after an update.

## Not covered

Some Mac settings have no stable command-line key, or a script cannot change them safely. These are
left to System Settings: Siri, Spotlight indexing, Gatekeeper, FileVault, System Integrity
Protection, notification permissions, and app removal.

## Checks

The script passes `bash -n`. Its logic was run on a non-Mac host with a simulated `defaults`
command: apply, status, a second apply, Undo, and restore of values that existed before the first
apply. It has not yet been run on a real Mac. If a group shows `failed`, send the output and the
macOS version.

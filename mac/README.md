# Jordans Mac Optimizer

A small command-line tool for macOS. It changes 12 groups of privacy, Finder, Dock and system
settings and can put the old values back. It is separate from the Windows app in the repository
root.

It downloads nothing and sends nothing. It changes only the settings listed below.

## Requirements

- macOS 11 (Big Sur) or later
- Terminal
- An administrator account (the script asks for your password once)
- Full Disk Access for your terminal, for the Safari group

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

### Safari

Quit Safari before you run Apply. To change Safari settings, macOS also needs Full Disk Access for
your terminal:

1. Open System Settings > Privacy & Security > Full Disk Access.
2. Add Terminal (or the terminal app you use) and turn it on.
3. Quit Safari, then run the script.

If Safari is open or the terminal has no Full Disk Access, the tool skips the Safari group and says
why. The other groups still run.

## What it changes

| Group | Settings after apply |
|---|---|
| Apple personalized ads | Personalized ads off. |
| Safari search and download privacy | Search suggestions off. Safari Suggestions off. Search engine suggestions off. Top hit not preloaded. Downloaded files do not open by themselves. The full website address is shown in the search field. |
| Dock behaviour | Recent apps hidden. The Dock hides itself, with no delay. No launch animation. Minimize into the app icon. Scale minimize effect. Spaces do not reorder by use. |
| Finder | Hidden files, the path bar and the status bar are shown. Folders sort first. Recent tags are hidden. |
| Text, keyboard and save dialogs | Auto-capitalization, dash, period and quote substitution, and spelling correction are off. File extensions are shown. Save and print dialogs open expanded. |
| Window and Quick Look motion | Window animations are off. Window resize and Quick Look happen at once. |
| Screenshots and Look Up | Screenshot shadow off. The capture thumbnail is hidden. Look Up suggestions are off. |
| Crash Reporter dialogs | The "application quit unexpectedly" dialog is hidden. Crash logs are still written. |
| Mac analytics and app developer sharing | Automatic analytics submission off. Sharing with app developers off. |
| DS_Store files | No new `.DS_Store` files on network volumes and USB drives. Existing files are not deleted. |
| Time Machine prompts | New disks do not prompt to become a backup disk. |
| Guest user | The guest login is off. |

Quit Safari before you run Apply. If Safari is open, or your terminal has no Full Disk Access, the
script skips the Safari group and says why. Reopen Safari after the change. The script restarts the
Dock and Finder for you. Some text and window changes show in apps that you open again.

## Undo

Before the first change to a setting, the script saves its old value and type in
`~/.jordans-mac-optimizer/backup.tsv`. Undo puts each old value back. If the setting did not exist
before, Undo deletes the key again.

The script does not save a whole preferences file. It saves one key at a time, so a later change to
another setting in the same app is not overwritten.

Undo also skips Safari while it is open. Quit Safari first if you want its old values back.

The saved file stays after Undo. Run Apply again and it keeps the first saved values. Remove
`~/.jordans-mac-optimizer` only if you no longer want the undo history.

## Safety

- The script refuses to run as root. Run it as your normal user. It calls `sudo` only for the
  system settings: analytics and the guest user.
- It changes only the preference files above. After the system writes it makes those files
  readable, so status can show the true value. It does not remove apps, delete files, change Siri,
  change Spotlight indexing, turn off Gatekeeper or change System Integrity Protection.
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
apply. That run covers all 43 settings. The simulated run also checked that a missing Safari file
skips only the Safari group. It has not yet been run on a real Mac. If a group shows `failed`, send
the output and the macOS version.

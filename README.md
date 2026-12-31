# Jordan's PC Optimizer

A Windows tweak, app installer, GPU tuning and network panel in one PowerShell file. A neutral
dark or light surface with one blue accent. The 195 Windows changes are dense rows: a title and a
one-line effect, with a caution mark when a change can misbehave on some PCs. State and selection
are separate: a change that is already on shows a green **Active** label, and only pending changes
carry a checkbox.

## Why this app

- **It saves your old value.** Before it writes a registry value or a service, it stores what was
  there. **More > Put back my values** returns it. Restore Windows defaults only sets the Windows
  default back, and most tweak scripts offer no return path at all.
- **It says when Windows has no switch back.** The Apply panel names every change in the batch that
  cannot be undone before you press Apply.
- **It has tools a tweak script does not.** The Ping lab, per-game profiles and the NVIDIA curves
  live beside the Windows changes, in the same window.
- **It explains every row.** All 195 changes have a one-line effect, a risk label and a note when a
  PC can misbehave.
- **It runs no remote script.** One PowerShell file, winget only for the apps you pick.

For a Mac, use the separate [macOS tool](#macos). The Windows app does not run on macOS.
For Linux, use the separate [Linux tool](#linux). The Windows app does not run on Linux.

## Which shell

The Windows commands below run in **PowerShell**. The macOS and Linux commands run in **Terminal**
or **bash**, not PowerShell. PowerShell's `curl` is a different command and rejects `-fsSL`.

## No installer or bundled downloads

The app is one PowerShell file. It downloads nothing by itself: no updates, no cover art, no
dependencies. The WinUI-style interface uses the WPF engine that ships with Windows, so it needs no
Windows App SDK package and no extra runtime. Cover art comes from the Steam cache on your PC and
from the game's own icon.

The app makes no network call by itself. It uses the network only when you start an action: ping,
DNS query, trace route, MTU check, DNS set, IP renew, network reset, or **Install selected** on the
Apps tab. The Apps tab runs `winget`, and winget downloads the apps you pick. The app itself
downloads no installer. The Tuning tab reads the NVIDIA driver with `nvidia-smi`; it does not
install anything.

The app and the local installer download nothing. Only the web install line further down downloads,
and only when you type it.

Run it from a folder with no install and no network:

```
powershell -ExecutionPolicy Bypass -File .\PcOptimizer.ps1
```

To add the `jpo` command from a copy of this folder, put `PcOptimizer.ps1` and `install.ps1` in
one folder and run:

```
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

From that folder, the installer copies the local files. Run from the web, it downloads the app
and the README once. To remove the command and the copy, run the same `install.ps1 -Uninstall`
from that folder.

### Give it to someone else

Send this one line. They need Windows 10 or 11 and an internet connection. The line downloads the
app, installs it for the current user, adds the `jpo` command, and opens the app.

```
powershell -ExecutionPolicy Bypass -NoProfile -Command "irm https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/main/install.ps1 | iex"
```

It writes only to `%LOCALAPPDATA%`. It asks for administrator rights only when the app changes a
Windows setting that needs them.

To remove it later, run this line on that PC:

```
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\JordansPCOptimizer\install.ps1" -Uninstall
```

## macOS

The Windows app does not run on macOS. This repository also has a separate command-line tool for
macOS: `mac/optimize-mac.sh`. It changes 12 groups (43 settings) of privacy, Finder, Dock and
system settings, keeps the old values, and can put them back. It downloads nothing and sends
nothing.

It needs macOS 11 or later, Terminal, and an administrator account. The Safari settings also need
Full Disk Access for your terminal, and Safari must be closed. Without both, the tool skips the
Safari group and says why. The tool has not been run on a real Mac yet; its code and undo logic were
checked on a simulated Mac.

Use Terminal (bash) for these lines. Do not paste this into PowerShell.

Download the script and run it:

```sh
curl -fsSL https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/refs/heads/main/mac/optimize-mac.sh -o optimize-mac.sh
bash optimize-mac.sh
```

The menu applies all tweaks, undoes all tweaks, or shows the status. For a script:

```sh
bash optimize-mac.sh --status
bash optimize-mac.sh --apply --yes
bash optimize-mac.sh --undo --yes
```

The script asks for your password once for the system settings: analytics and the guest user. It
stores the old values in `~/.jordans-mac-optimizer/backup.tsv`. The full list, the undo rules and
the safety notes are in [mac/README.md](mac/README.md).

## Linux

The Windows app does not run on Linux. This repository also has a separate command-line tool for
Linux: `linux/optimize-linux.sh`. It changes 22 GNOME privacy and desktop settings in 14 groups and
turns off systemd reporting services. It keeps the old values and can put them back. It downloads
nothing and sends nothing.

It uses a GNOME session for the desktop settings and systemd for the service settings. It skips a
part that is missing. On KDE, Xfce or another desktop, the GNOME groups are skipped and the service
groups still run. It has not been run on a real Linux desktop yet; its code and undo logic were
checked with simulated commands.

Use Terminal (bash) for these lines. Do not paste this into PowerShell.

Download the script and run it:

```sh
curl -fsSL https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/refs/heads/main/linux/optimize-linux.sh -o optimize-linux.sh
bash optimize-linux.sh
```

The menu applies all tweaks, undoes all tweaks, or shows the status. For a script:

```sh
bash optimize-linux.sh --status
bash optimize-linux.sh --apply --yes
bash optimize-linux.sh --undo --yes
```

It stores the old values in `~/.jordans-linux-optimizer/backup.tsv`. The full list, the supported
desktops and the safety notes are in [linux/README.md](linux/README.md).

## One command

The command below fetches the app text when you run it and runs it in memory. It installs
nothing and adds no command. The administrator prompt uses one temporary copy, and the app
deletes that copy when the window closes.

In PowerShell on Windows 10 or 11. Make sure the tab is PowerShell, not Command Prompt. Paste it
as one line:

```powershell
$j=irm https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/main/PcOptimizer.ps1;iex $j
```

Windows asks for administrator rights. The app opens, and your terminal comes back. If you
already opened PowerShell as administrator, the terminal stays busy until you close the window.
To load a newer version, close the app first. If the app is already open, the line brings that
window to the front.

The saved state (theme, window position, selections and the game list) goes to
`%LOCALAPPDATA%\JordansPCOptimizer`, so the next run remembers it. Remove that folder to forget
everything. The app also keeps `backup.json` there when it saves old values, `applied.json` with the
changes you have run, and a plain text log.

The command runs plain text. Read it in the repository before you run it. The app changes Windows
settings. It comes with no warranty. Use it at your own risk.

## Start it

Double-click **Start Jordans PC Optimizer.cmd**. Windows asks for administrator rights. Service and
system changes need them.

From a terminal:

```
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1
```

The app remembers its window size, position and last tab in `settings.json` next to the script.
With the one command, the same file is in `%LOCALAPPDATA%\JordansPCOptimizer`.

### The short command

This part is for a copy of the project folder. Install it once from PowerShell, then type one
command in any terminal:

```
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

The installer opens the app when it finishes. After that, `jpo` opens it again from any terminal.
Both return your terminal at once. Windows shows the administrator prompt, then the app window. The
window opens first and fills the list in place over a few seconds, so you can use it while the
rows fill in. `jpo -NoElevate` opens it without the prompt, for looking only.

If Windows Script Host is turned off on a managed PC, run `Start Jordans PC Optimizer.cmd` in the
installed folder instead.

The installer copies the app to `%LOCALAPPDATA%\Programs\JordansPCOptimizer` and puts a small
`jpo.vbs` in `%LOCALAPPDATA%\Microsoft\WindowsApps`, a per-user folder that is already on PATH. The
script starts the app with no console window and releases the terminal at once. Your saved settings
are copied on the first install. Run the installer again to update. If the app is already open, it
comes to the front; a new version waits until you close the window and type `jpo`. Close the app
window, then remove the command and the copy with:

```
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall
```

## Using it

1. The app reads the PC and marks each change **Active** when it is already on. The first open
   creates `applied.json` next to `settings.json`, and the app reads it on every run. Each change
   you apply or run is added to it. A one-time action you ran before shows a green **Done** tag and
   a **Run again** button, and it appears under the **Active** chip.
2. Select what you want, or press **Select safe**. That button selects every change without an
   experimental tag. Game options stay off. **Clear selection** turns every selection off again
   without touching changes that are already applied.
3. Press **Apply N changes**. The panel lists them once. **Restore point** is on by default, so
   Windows tries to save a rollback point first. The status bar says if none was made.
4. Open **More** > **Put back my values** to return the values from before this app changed them.
   **Restore Windows defaults** sets the Windows default instead. The section below says what each
   one covers.

Search filters the change lists; Ctrl+K moves to the search field. The chips above the list show
**All**, **Active**, **Selected** or **Off**. Ctrl+Enter applies. F5 rescans. Esc clears the search
or closes a layer. The Activity drawer stays closed until you apply something; **Activity** in the
status bar opens it, and it has Copy and Open file. The Apps and Tuning tabs have their own
buttons; the Windows Apply bar is hidden there.

## Tabs

| Tab | What is in it |
|---|---|
| All changes | every Windows change, grouped, with a count per group |
| System | power plan, Game DVR, Game Mode, hiberfil, Fast Startup, MMCSS game task, mouse acceleration, GPU scheduling, AutoPlay and AutoRun, Remote Assistance, Store updates, Windows Insider and compatibility services |
| Privacy | telemetry, ad ID, Start suggestions, location, Copilot, Recall, lock screen ads, Defender samples, reporting tasks, clipboard history and sync, app diagnostics |
| Debloat | remove installed Store apps, 62 settings from Win11Debloat and WinUtil: ads, AI, taskbar, Explorer, appearance, updates, Edge, Brave, Razer and Logitech, one-way removals |
| Apps | 148 common apps in ten groups, including an AI section. Select apps, then **Install selected**; winget downloads them. |
| Network | Cloudflare, Google or Quad9 DNS, Cloudflare DoH, QoS reserve, TCP tuning, LLMNR, Teredo, low-latency NIC, IP renew, full reset |
| Games | one page per installed game, with real cover art, a speed slider and 9 Windows options |
| Ping lab | six targets, ten pings, jitter and loss, sparkline per target, DNS race, MTU find and apply, trace route, plus four related network and CPU changes |
| Visual | instant right-click menus and previews, animations off, file lists, extensions, classic menu, key repeat, clock seconds, Meet Now, Ink Workspace, touch keyboard, lock screen camera and slide show, start-up sound, accent colour on title bars and taskbar, small taskbar icons |
| Registry | shutdown wait, app timeouts, NTFS last access and 8.3 names, long paths, icon cache, MPO, timer requests, balloon tips, CD burning, thumbnail cache, page file at shutdown |
| Maintenance | flush DNS, temp files, recycle bin, standby purge, shader caches, dumps, SSD trim, restore point, SFC scan, drive scan, Delivery Optimization cache, error report queue |
| Tuning | NVIDIA clock lock, a temperature/clock curve, automatic Quiet, Balanced and Performance curves, and a power limit when the driver reports it. |

195 Windows changes, including the four on the Ping lab tab. The Debloat tab also lists every installed app from the Win11Debloat and WinUtil removal lists. The Apps tab adds 148 app choices; they are not Windows changes.

## Games

Games come from Steam libraries, Epic manifests, Roblox, Ubisoft and the Windows app list. The list
is cached in `games.json` next to the script, or in `%LOCALAPPDATA%\JordansPCOptimizer` for the
one command. At each launch the app checks the game folders and
the Windows app list, and adds a game you installed since the last launch, so you do not need to
press anything. **Rescan games** does a full scan of every source, for a game installed somewhere
else or after you remove one. Each game shows its Steam cover from the library cache. When only a wide header or a small icon exists, the
card fits it without stretching it. When there is no art, the card shows the first letter.

The **speed level** slider selects options as it moves. Labels: off, light, balanced, fast, max. The
nine options, lightest first:

1. Ignore display scaling (25)
2. Fullscreen optimizations off (40)
3. High performance GPU (55)
4. Antivirus exclusion (65)
5. QoS priority tag (70)
6. High CPU priority (80)
7. High disk priority (88)
8. Keep in memory (92)
9. Run as administrator (100)

These are Windows settings. The graphics options inside a game are not touched.

## Apps

The Apps tab has 148 common apps in ten groups. Search by name or group, press **Select essentials**
for a common set, **Select group** for one group, or **Select shown** for every search result.
**Hide installed** takes apps Windows already has off the list. Select the apps you want and press
**Install selected**. The app asks once, then runs `winget install` for each package. Winget downloads the app from its
normal source. Some apps take several minutes, and a few may ask for a restart. The app does not
bundle, mirror or download installers itself, and it does not uninstall anything.

AI apps install the app only. Some need an account, a model file or an API key before they work.
Use the search box above the list to filter by app, group or package ID. Your selection stays when you filter.

`winget` is part of App Installer on Windows 10 and 11. If it is missing, the tab says so. Install
App Installer from Microsoft Store, then reopen the tab. The app does not install winget for you.
The tab shows an **Installed** tag when winget already lists an app.

The list:

- AI: ChatGPT, Claude, Microsoft Copilot, Perplexity Comet, Ollama, LM Studio, GPT4All, Jan, Chatbox, Cherry Studio, Msty, Cursor, ComfyUI, Pinokio, llama.cpp, Open WebUI, Khoj, NVIDIA Personal AI Router.
- Browsers: Chrome, Firefox, Brave, Opera, Vivaldi, Tor Browser, LibreWolf, DuckDuckGo.
- Development: Visual Studio Code, Git, Python 3.12, Node.js LTS, PowerShell 7, Windows Terminal, GitHub Desktop, Docker Desktop, Postman, Insomnia, JetBrains Toolbox, Android Studio, Unity Hub, Sublime Text 4, Neovim, WinMerge, Temurin JDK 21, Go, Rustup, .NET SDK 8.
- Utilities: 7-Zip, Notepad++, PowerToys, ShareX, Rufus, Bitwarden, WireGuard, qBittorrent, Everything, TreeSize Free, Revo Uninstaller, CrystalDiskInfo, HWiNFO, CPU-Z, FanControl, Ventoy, balenaEtcher, Sysinternals Suite, QuickLook, Flow Launcher, AutoHotkey, WinDirStat.
- Media: VLC, OBS Studio, GIMP, LibreOffice, Spotify, Krita, Audacity, HandBrake, Blender, Paint.NET, IrfanView, MPC-HC, foobar2000, Jellyfin Media Player, Plex, Shotcut.
- Look: TranslucentTB, Win11 Toggle Rounded Corners, Lively Wallpaper, Rainmeter, Windhawk, Nilesoft Shell, ModernFlyouts.
- Productivity: Notion, Obsidian, Todoist, calibre, Zotero, PDF24 Creator.
- Communication: Discord, Zoom, Slack, Microsoft Teams, Telegram, Signal, Element, Thunderbird.
- Games: Steam, Epic Games Launcher, EA app, Battle.net, GOG Galaxy, Playnite.
- Security: KeePassXC, 1Password, Tailscale, Proton VPN, Malwarebytes.

## Tuning

The Tuning tab controls the GPU only when an NVIDIA card and `nvidia-smi` are present. It shows the
card, driver, temperature, current clock, maximum clock and power limit. The controls are:

- Power limit slider when the driver reports a settable limit. Some cards report `N/A`; the tab
  then says so and disables that control. It does not fake a power control.
- Clock lock: lock the GPU at one clock, or leave it free. Reset clears the lock.
- Custom curve: two temperature thresholds. The bands are 65 C or less, 66 to 75 C, and over 75 C.
  Each band sets a maximum GPU clock. Start the curve; the app reads the temperature every 5
  seconds and applies the matching cap.
- Automatic curves: Quiet, Balanced and Performance fill the three bands and start the curve.

Every change is reversible. **Stop and reset** clears the clock lock and puts the original power
limit back if the app changed it. Closing the app also stops the curve and resets the clock and
power limit. If Windows force-closes the app, open Tuning on the next run and press **Stop and
reset**. The app has no service and does nothing after the window closes. While the window is
open, the curve keeps running if the window is minimized.

It does not change voltage, fan speed or CPU clocks. Those need the GPU vendor's app or the BIOS.
CPU overclocking is firmware-only; the tab shows the CPU name and speed and says so. AMD and Intel
GPUs are not controlled by this tab; use their vendor software. Overclocking can crash the PC or
damage hardware. Use small steps and watch the temperature. The app asks before the first change.

## Debloat

One panel lists every app that is installed on this PC and appears in the Win11Debloat or WinUtil
removal lists, plus four extra IDs (Edge, two PC Manager aliases and one device entry), 165 in total. Select apps and press **Remove**. The app asks once, then
removes each app for your user and for new users. Removal is permanent and cannot be undone
offline. **Select safe apps** selects the ones both tools mark as safe. The Store can install an app
again, but that needs a download.

The rest of the tab is 62 grouped settings taken from both tools:

- Ads and suggestions: notifications, Microsoft 365 promo, Start Recommended, All Apps, the phone
  panel, the Settings home page, desktop Spotlight, Find My Device, promoted app installs, lock
  screen tips.
- AI: Copilot in Edge, Gemini in Chrome, Paint and Notepad AI, the AI Fabric service, and a
  one-way removal of the Windows AI apps and Recall.
- Start and taskbar: left align, hide search, never combine, End Task, last active click, the older
  Start layout, the Start web content flag, browser tabs in Alt+Tab, combining on other taskbars,
  the battery percentage.
- Gaming: the controller Game Bar shortcut and the Game Bar popup links.
- Explorer: hidden files, Home, Gallery, OneDrive, 3D Objects and Music entries, duplicate drives,
  the library and sharing menu entries, drive letters, snap layouts, Storage Sense, network in
  Modern Standby.
- Appearance: dark mode, always show scrollbars.
- Updates and system: update ASAP, device companion apps, firmware apps at boot, reserved storage,
  svchost splitting, automatic BitLocker, IPv4 preference, UTC clock, unsigned RDP warning, blue
  screen details, detailed startup, Num Lock, Offline Files and Internet Sharing.
- Vendor apps: Edge debloat, Brave debloat, the Razer block, the Logitech Download Assistant block.
- Big removals: Edge and OneDrive, one-way, with a note about what stops working.

Most changes detect and restore like every other setting. The one-way changes say **Run now**, ask
before they run, and cannot be undone offline.

### Coverage audit

Checked on 11 December 2026 against Win11Debloat 2026.12.09 (105 features, 160 app IDs) and the
WinUtil configuration (69 tweaks, 33 features, 34 app entries). The two tables below name every
source item that is not a Debloat change.

**Covered by another tab.** These source items are in the app but not on the Debloat tab:

| Win11Debloat or WinUtil item | Where it is |
|---|---|
| Telemetry, ad ID, location, activity history, delivery uploads | Privacy: telemetry, ad-id, location-off, activity-history, delivery-opt |
| Suggestions, Bing web results, Copilot, Recall, ClickToDo (deprecated) | Privacy: suggestions, web-search, copilot-off, recall-off |
| Hibernation | System: hibernate-off |
| Lock screen tips, skip the lock screen | Debloat: lockscreen-tips; Visual: no-lock-screen |
| Display performance preset | System: visual-fx |
| DVR, fast startup, startup delay, search indexing, background apps, task view | System: game-dvr, fast-startup-off, startup-delay, search-index-off, background-apps-off, taskview-off |
| Widgets button and widget packages | System: widgets-off removes the button; the app panel on this tab removes the packages |
| File extensions, animations, transparency, classic menu, chat | Visual: file-extensions, min-animate-off, transparency-off, classic-menu, chat-off |
| Mouse acceleration, sticky keys, game mode | System: mouse-accel-off, sticky-keys-off, game-mode-on |
| Driver updates, update restarts, long paths, MPO | Registry: update-no-drivers, update-no-reboot, long-paths, mpo-off |
| IPv6, Teredo, DNS, ultimate performance plan | Network and System |
| Temp files, disk cleanup, restore point | Maintenance |
| App removal, including HP and gaming apps; the custom `-Apps` file | The app panel on this tab (it shows the apps that are installed) |

**Not added, and why.**

| Source item | Why not |
|---|---|
| Search box, search icon, search icon and label; combine always and when full; multi-monitor combine always and when full; multi-monitor taskbar modes; Start All Apps category, grid and list; Explorer start at Home, Downloads or OneDrive; drive letter order; 3, 5 or 20 Alt+Tab tabs; desktop Spotlight on; all folders under This PC | These are the other value of one registry switch that an existing change already owns. A second checkbox would fight the first. Restore Windows defaults returns the Windows default. The debloat direction of each set is on the tab: hide search, never combine, hide the All Apps list, start at This PC, hide drive letters, hide browser tabs, Spotlight off. |
| Clear Start, Clear Start for all users | Deletes your pinned Start layout. That is personal data loss, not a debloat. |
| Replace Start, Replace Start for all users | Needs a Start layout XML file that you choose. The app has no file picker. |
| Store search suggestions (both tools) | Both tools edit the Store database or lock its files with ACLs. A Store update can break it, and it is app data, not a Windows setting. |
| Sandbox, WSL, .NET, Hyper-V, NFS, legacy media, legacy recovery, SSH server, PowerShell profile, autologin | Installs an optional Windows feature or tool. These need Windows Update or a download, and a restart. |
| Windows Update fix, network reset, DISM repair, winget fix, NTP pool, registry backup | Repairs or scheduled maintenance, not debloat settings. Network reset and DISM cleanup are on other tabs. |
| BitLocker off | Decrypts the whole drive and can take hours. The tab keeps the safe part: stop automatic encryption. |
| S3 sleep | Needs bcdedit and a reboot, and can stop sleep from working on some laptops. |
| Explorer auto-discovery reset | Deletes every saved folder view. A repair, not a debloat. |
| New Outlook on, login blur on | Turns a feature on. The Debloat tab only turns things off. |
| OOSU10 button, Adobe hosts block | Downloads a file. The app downloads nothing. |
| Legacy control panels, install feature button | Shortcuts to Windows tools, not settings. |
| WinUtil install list, winget and Chocolatey entries | The Apps tab has 148 curated winget choices, not WinUtil's full list, and uses no Chocolatey. It is not a Debloat change. |

These tables name every source item that is not a Debloat change. No source feature is missing
without a reason above.

## Ping lab

- **Run ping test**: ten pings to `1.1.1.1`, `8.8.8.8`, `9.9.9.9`, OpenDNS, Google and Steam, with
  average, min, max, jitter, loss and a bar per ping. The rows update after every round, the progress
  bar moves, and the best average so far shows as the large readout.
- **Time four resolvers** measures DNS query time with fresh random names, then offers **Use fastest**.
- **Set DNS** writes Cloudflare, Google, Quad9 or OpenDNS to every connected adapter, IPv4 and IPv6,
  and **Automatic** returns DNS to DHCP.
- **Read adapter** shows card, link speed, IP, gateway, DNS and Wi-Fi signal.
- **Check MTU** finds the largest packet that passes whole; **Apply MTU** writes it to the adapter.
- **Trace route** shows the first 12 hops to Cloudflare, in the background.

## Two themes

**Dark** (the saved name is Panel) is the default: neutral gray surfaces and a blue accent.
**Light** (the saved name is Paper) uses the same shapes on a light surface. Use **More** >
**Switch to light theme**. The app reopens to redraw every color; your selections and window
position stay.

## Design notes

- Type: Segoe UI Variable for headings and text, with Segoe UI as the fallback on Windows 10.
  Cascadia Mono or Consolas for numbers, paths and the log.
- Palette: neutral gray surfaces, one blue accent for Apply and focus. Green means Active, yellow
  means caution, red means high risk. Nothing is encoded by color alone; each mark has a word.
- Depth: 1px dividers instead of a card around every row, and one shadow on the menu and dialog.
- Shape: 4px on buttons, inputs and checkboxes; 6px on dialogs and panels.
- Layout: compact text-only navigation with counts that are changes, one search field with a Ctrl K
  hint, state chips above the list, dense rows, and an Activity drawer that stays hidden until you
  apply something.
- Motion: only state changes. The app respects the **Reduce motion** setting and skips the toast
  delay when it is on.

## Put back my values

Before a batch writes, the app records the current data for each registry value and service it
touches in `backup.json` next to `settings.json`. **More > Put back my values** writes those values
back, then empties the file. The first saved value wins, so the value from your first batch is kept
until you put it back.

The backup covers registry values, service start types and delayed start. It does not cover app
removals, registry keys that a change deletes, folder access rules, DNS settings, scheduled tasks,
the network reset or power plan values. Those have their own undo where Windows offers one, or the
row says they are one-way.

## Safety

- Every setting has Apply and a restore step. **Put back my values** returns your earlier registry
  and service values. **Restore Windows defaults** sets the Windows default instead.
- The Debloat removals are one-way: removed apps, Edge, OneDrive and Windows AI cannot be put back offline. The app asks first and says so in the row.
- A restore point before a batch is on by default. If System Restore is off, the log says the point
  was skipped.
- Select safe skips every experimental item and every game option.
- Clear selection changes only the checkboxes. Applied changes stay on until you restore the defaults.
- Only named, harmless services are touched. Defender, audio, network and Xbox sign-in are not
  changed by any bulk button.
- GPU tuning is NVIDIA-only, asks first, and resets on Stop or when the app closes. It does not
  change voltage or fans. Overclocking is at your own risk.
- The Apps tab downloads only the apps you select, through winget. The app itself downloads nothing.
- No telemetry. The log is a plain text file in `logs`.

## What it does not do

No process killer, driver updater, general software updater, disk treemap, bcdedit timer edits,
MSI-mode edits or interrupt-affinity edits. Those need a benchmark per PC and a recovery plan.

No CPU overclock, voltage, fan curve or AMD/Intel GPU control. Those need the BIOS or the vendor
app. The Tuning tab is NVIDIA-only through `nvidia-smi`, and it resets when the app closes.

The Debloat tab does not install apps. The Apps tab has a small curated winget list; it is not
WinUtil's full list and does not use Chocolatey. It does not bundle or download installers itself.
The Debloat tab covers the removal lists and the debloat settings from both tools. WinUtil's Adobe
hosts-file block is left out because it downloads a hosts file. The app also does not edit the Store
database, decrypt BitLocker, reset your Start layout or install an optional Windows feature; the
coverage audit gives the reason for each.

## Developer checks

```
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -SelfTest                 # tweak table and XAML
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -SmokeTest               # builds every tab, the menu and the state filter
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -NoElevate -SliderTest   # moves a game slider and checks the boxes
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -NoElevate -SearchTest   # search narrows and empties correctly
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -FeatureTest             # app catalog and NVIDIA read
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -BackupTest              # saves and reloads a value and a service; writes nothing
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -RestoreTest             # puts a value back in a throwaway HKCU key, then removes it
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -ApplyTest               # applies, changes and puts back a test-only value; temp key only
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -NoElevate -StartTab Games
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -NoElevate -StartTab Apps
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -NoElevate -StartTab Tuning
powershell -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((Get-Content -Raw .\PcOptimizer.ps1))) -NoElevate -SmokeTest"
```

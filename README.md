# Jordans PC Optimizer

A Windows tweak and network panel in one PowerShell file. Warm graphite, safety amber, real
numbers. Every change is a checkbox with a consequence written next to it, and a tag when it can
misbehave on some PCs.

## No downloads

The app is one PowerShell file. It downloads nothing: no updates, no cover art, no dependencies.
Cover art comes from the Steam cache on your PC and from the game's own icon. The app uses the
network only when you start a network action: ping, DNS query, trace route, MTU check, DNS set,
IP renew or network reset.

Every file in this project downloads nothing by itself. The one command below fetches the app
text only when you type it, and runs it in memory.

Run it from a folder with no install and no network:

```
powershell -ExecutionPolicy Bypass -File .\PcOptimizer.ps1
```

To add the `jpo` command from a copy of this folder, put `PcOptimizer.ps1` and `install.ps1` in
one folder and run:

```
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

The installer copies the files in that folder. It downloads nothing. To remove the command and
the copy, run the same `install.ps1 -Uninstall` from that folder.

## One command

The command below fetches the app text when you run it and keeps it in memory. It installs
nothing and adds no command. The administrator prompt starts from one temporary copy, and the
app deletes that copy when the window closes.

In PowerShell on Windows 10 or 11:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/iipremiumbuildii-prog/jordans-pc-optimizer/refs/heads/main/PcOptimizer.ps1)))
```

Windows asks for administrator rights. The app opens, and your terminal comes back. If you
already opened PowerShell as administrator, the terminal stays busy until you close the window.
To load a newer version, close the app first. If the app is already open, the line brings that
window to the front.

The saved state (theme, window position, ticks and the game list) goes to
`%LOCALAPPDATA%\JordansPCOptimizer`, so the next run remembers it. Remove that folder to forget
everything. No other file is left behind.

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

This part is for a copy of the project folder. Install it once, then type one command in any terminal:

```
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

The installer opens the app when it finishes. After that, `jpo` opens it again from any terminal.
Both return your terminal at once. Windows shows the administrator prompt, then the app window. The
window opens first and fills the list in place over a few seconds, so you can use it while the
cards arrive. `jpo -NoElevate` opens it without the prompt, for looking only.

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

1. The app reads the PC and marks each change **Active** when it is already on.
2. Tick what you want, or press **Select safe**. That button ticks every change without an
   experimental tag. Game options stay off. **Clear ticks** turns every tick off again without
   touching changes that are already applied.
3. Press **Apply N changes**. A panel asks once. **Restore point before a batch** is on by default,
   so Windows saves a rollback point first.
4. Press **Undo** to put Windows defaults back. It restores defaults, not your old custom values.

Search filters the change lists. The Ping lab stays on its tab, and the Games tab shows the games.
Ctrl+K opens the command palette: type a few letters, arrow to a result, Enter to run it or jump to
it. Ctrl+Enter applies the ticked changes. F5 rescans. Esc clears the search or closes a layer.

## Tabs

| Tab | What is in it |
|---|---|
| All changes | every Windows change, grouped, with a count per group |
| System | power plan, Game DVR, Game Mode, hiberfil, Fast Startup, MMCSS game task, mouse acceleration, GPU scheduling |
| Privacy | telemetry, ad ID, Start suggestions, location, Copilot, Recall, lock screen ads, Defender samples, reporting tasks |
| Debloat | remove installed Store apps, 38 settings from Win11Debloat and WinUtil: ads, AI, taskbar, Explorer, updates, Edge and Brave, one-way removals |
| Network | Cloudflare DNS and DoH, QoS reserve, TCP tuning, LLMNR, Teredo, low-latency NIC, IP renew, full reset |
| Games | one page per installed game, with real cover art, a speed slider and 9 Windows options |
| Ping lab | six targets, ten pings, jitter and loss, sparkline per target, DNS race, MTU find and apply, trace route |
| Visual | instant right-click menus and previews, animations off, file lists, extensions, classic menu, key repeat |
| Registry | shutdown wait, app timeouts, NTFS last access and 8.3 names, long paths, icon cache, MPO, timer requests |
| Maintenance | flush DNS, temp files, recycle bin, standby purge, shader caches, dumps, SSD trim, restore point |

139 Windows changes. With 15 games found that is 274 tick boxes. The Debloat tab also lists every installed app from the Win11Debloat and WinUtil removal lists.

## Games

Games come from Steam libraries, Epic manifests, Roblox, Ubisoft and the Windows app list. The list
is cached in `games.json` next to the script, or in `%LOCALAPPDATA%\JordansPCOptimizer` for the
one command. At each launch the app checks the game folders and
the Windows app list, and adds a game you installed since the last launch, so you do not need to
press anything. **Rescan games** does a full scan of every source, for a game installed somewhere
else or after you remove one. Each game shows its Steam cover from the library cache. When only a wide header or a small icon exists, the
card fits it without stretching it. When there is no art, the card shows the first letter.

The **speed level** slider ticks options as it moves. Labels: off, light, balanced, fast, max. The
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

## Debloat

One panel lists every app that is installed on this PC and appears in the Win11Debloat or WinUtil
removal lists, 163 app IDs in total. Tick apps and press **Remove**. The app asks once, then
removes each app for your user and for new users. Removal is permanent and cannot be undone
offline. **Tick safe apps** selects the ones both tools mark as safe. The Store can install an app
again, but that needs a download.

The rest of the tab is grouped settings taken from both tools:

- Ads and suggestions: notifications, Microsoft 365 promo, Start Recommended, All Apps, the phone
  panel, the Settings home page, desktop Spotlight, Find My Device.
- AI: Copilot in Edge, Gemini in Chrome, Paint and Notepad AI, the AI Fabric service, and a
  one-way removal of the Windows AI apps and Recall.
- Start and taskbar: left align, hide search, never combine, End Task, last active click, the older
  Start layout.
- Explorer: hidden files, Home, Gallery and OneDrive entries, snap layouts, Storage Sense, network
  in Modern Standby.
- Updates and system: update ASAP, device companion apps, firmware apps at boot, reserved storage,
  svchost splitting, automatic BitLocker, IPv4 preference.
- Vendor apps: Edge debloat, Brave debloat.
- Big removals: Edge and OneDrive, one-way, with a note about what stops working.

Most cards detect and undo like every other setting. The one-way cards say **Run now** and cannot
be undone offline. WinUtil's install list, winget and Chocolatey entries and its Adobe hosts-file
download are not included, because this app downloads nothing.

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

**Panel** is the default: warm graphite, amber accent. **Paper** is a light theme designed for the
same palette, not an inversion. Use the switch at the bottom of the sidebar. The app reopens to
redraw every colour; your ticks and window position stay.

## Design notes

- Type: Bahnschrift for headings, Corbel for text, Cascadia Mono or Consolas for numbers, paths and
  the log. Body text is 13px. Numbers in the ping table and counters are monospaced.
- Palette: warm neutrals, one amber accent used only for the primary action, the active tab mark and
  the Active tag. Risk tags use amber for medium and clay for high. Nothing is encoded by colour
  alone; each tag has a word.
- Depth: 1px hairlines and surface steps. Shadows only on the palette and dialog layers.
- Shape: 4px corners on panels and buttons, 2px on checkboxes and tags. 4/8 spacing.
- Signature element: a three-tick calibration mark beside each section heading, reused in the
  header mark.
- Motion: only state changes. The app respects the **Reduce motion** setting and skips the toast
  delay when it is on.

## Safety

- Every setting has Apply and Undo. Undo restores Windows defaults.
- The Debloat removals are one-way: removed apps, Edge, OneDrive and Windows AI cannot be put back offline. The app asks first and says so in the card.
- A restore point before a batch is on by default. If System Restore is off, the log says the point
  was skipped.
- Select safe skips every experimental item and every game option.
- Clear ticks only clears ticks. Applied changes stay on until Undo.
- Only named, harmless services are touched. Defender, audio, network and Xbox sign-in are not
  changed by any bulk button.
- No telemetry. The log is a plain text file in `logs`.

## What it does not do

No process killer, driver updater, software updater, disk treemap, bcdedit timer edits, MSI-mode
edits or interrupt-affinity edits. Those need a benchmark per PC and a recovery plan.

The Debloat tab does not install apps or run WinUtil's install list, its winget or Chocolatey
entries, or anything that downloads a file. It covers the removal lists and the debloat settings
from both tools. WinUtil's Adobe hosts-file block is left out because it downloads a hosts file.

## Developer checks

```
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -SelfTest                 # tweak table and XAML
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -SmokeTest               # builds every tab plus the palette
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -NoElevate -SliderTest   # moves a game slider and checks the boxes
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -NoElevate -SearchTest   # search narrows and empties correctly
powershell -ExecutionPolicy Bypass -File PcOptimizer.ps1 -NoElevate -StartTab Games
powershell -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((Get-Content -Raw .\PcOptimizer.ps1))) -NoElevate -SmokeTest"
```

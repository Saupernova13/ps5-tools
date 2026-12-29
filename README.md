# ps5-tools

PowerShell module for a jailbroken PS5: FTP file access, folder sync, log reading,
payload loading (elfldr and pldmgr), autoload management, power/eject control,
console discovery, and boot/install/stream watchers. Raw sockets and built-in .NET
only - nothing to install. Works on any network the PC can reach the console on:
the LAN, a Tailscale tailnet, a VPN, a hostname.

## Desktop app

Download or clone this repo and **double-click `PS5Tools.cmd`**. Windows 10/11, no
setup: it finds the console on your network by itself and remembers it.

| Tab | Does |
|---|---|
| Files | Browse the console, upload files or folders, download files, new folder, rename/move, delete, unpack a compressed Switch game (`.nsz`), install a `.pkg` |
| Payloads | Send an `.elf`; list installed payloads and start one; see and stop running ones; reorder, add to and remove from the autoload list; link to Payload Manager's own page |
| Logs | Read a console log (filter, last N lines), save it to a file, watch the live kernel log |
| Saves | List and export save data, and the GTA VI PC save tools |
| Power | Eject disc (works on its own), status, reboot, shut down, rest mode (these need the SystemStateManager payload) |
| Advanced | The boot, install, late-load and Glint stream watchers |
| Settings | The console addresses to try, and *Find on my network* |

Every action prints the matching PowerShell command in the Output pane, so
whatever the app does can be scripted the same way. The app and the commands
share one settings file, so an address set in either works in both.

Needs on the console: the jailbreak with **ftpsrv** (port 2121) for files and
discovery, **pldmgr** (8084) and **elfldr** (9021) for payloads, plus the payload
named on a tab for saves and power.

## Install (scripts)

```powershell
Import-Module <path-to-this-repo>\PS5Tools
Get-PS5Item -Remote /data/homebrew       # every command is now available
```

Optional, so the commands auto-load in every new shell without `Import-Module`
(run it from the repo folder):

```powershell
[Environment]::SetEnvironmentVariable('PSModulePath',
    [Environment]::GetEnvironmentVariable('PSModulePath', 'User') + ";$PWD", 'User')
```

`Show-PS5Gui` opens the desktop app from a shell (`powershell -STA`).

## Addressing

Every command takes an optional `-ComputerName` used **exactly as given, never
probed**. When omitted, these addresses are probed in order and the first that
answers wins:

1. `PS5_HOST`, then `PS5_HOST_FALLBACK` (environment variables, optional)
2. the addresses in the settings file, `%APPDATA%\PS5Tools\config.json`

Any address works: a LAN IP, a hostname, a Tailscale MagicDNS name. With none set
at all, the first command scans the local network (port 2121) and saves what it
finds, so a fresh install needs no setup.

```powershell
Resolve-PS5Console                                   # the address in use now; rescans if none answers
Find-PS5Console -Save                                # scan the /24 and save what answers on 2121
Set-PS5Config -Hosts 192.168.1.50, my-ps5.example.ts.net   # or set them by hand, tried in order
Get-PS5Config                                        # saved hosts, environment hosts, file path
```

To reach the console away from home, run a VPN payload such as `tailscale.elf`
in the console's autoload and add its tailnet name as a second address. The same
commands then work wherever the console is. An offline console fails the probes,
so unreachable runs take a few extra seconds before the error. Hotel WiFi with a
captive portal can block the tailnet: use a phone hotspot. The tailscale node key
expires - re-auth `tailscale.elf` at the TV when it does.

## Commands

| Command | Does |
|---|---|
| `Find-PS5Console` | Probe the known hosts, then scan the local /24 for ports 2121/1337/21; `-Save` stores what answered on 2121 |
| `Resolve-PS5Console` | The first known address that answers on 2121, rescanning the LAN when none does |
| `Get-PS5Config` / `Set-PS5Config` | Read / write the console addresses in the shared settings file |
| `Show-PS5Gui` | Open the desktop app (what `PS5Tools.cmd` runs) |
| `Get-PS5ChildItem` | Raw LIST lines for a remote directory |
| `Get-PS5Item` | `@{ RemotePath; Type = Directory/File/Missing; Size }` for a path |
| `Send-PS5Item` / `Receive-PS5Item` | Stream a file up (progress bar with MB/s; `-Resume` continues a dropped upload with APPE; remote size checked after) / down; `-DisableSelfDecryption` for original SELF bytes |
| `Send-PS5Folder` | Upload a tree, skip unchanged by size, verify sizes (one listing per folder); `-VerifyOnly` checks only; reports progress (files, bytes, time left), shown as a bar in the GUI; returns a summary object with a Problems list |
| `New-PS5Directory` | mkdir -p on the console |
| `Remove-PS5Item` | DELE a file, or RMD with `-Directory` (empty directories only) |
| `Remove-PS5Folder` | Recursive delete of a directory tree: files first, then directories deepest first; returns Files/Directories/Problems; `-WhatIf` never connects |
| `Move-PS5Item` | RNFR/RNTO for files and directories - the atomic install step |
| `Get-PS5Log` | Catalogued log read with `-Pattern`/`-Context`/`-Tail`/`-SaveTo`; `-List`; `-Live` streams the kernel log from klogsrv :3232 (no file copy exists) |
| `Send-PS5Elf` | Validate the ELF magic and stream raw bytes to elfldr :9021 |
| `Invoke-PS5Payload` | Load a payload already on the console: file name, pldmgr 0.6 slot (`local/vi-patch`) or path; POST, throws unless pldmgr answers `OK` |
| `Get-PS5Payload` | Installed payloads from pldmgr (Name, DisplayName, Version, Description, Path, Slot) |
| `Get-PS5Autoload` / `Set-PS5Autoload` | Read / replace the boot chain (pldmgr 0.6: slots such as `local/kstuff`, `!3000` pauses 3 s); `-WaitMinutes` flashes in the crash window |
| `Get-PS5Process` / `Stop-PS5Process` | Running payloads as objects (Id, Name, MemoryMB, IsPayload; `-All` adds system processes, `-Raw` the JSON) / kill by pid |
| `Get-PS5Save` / `Receive-PS5Save` / `Dismount-PS5Save` | List save images, export one title's saves (mount through garlic-savemgr, download decrypted, verify every size), clear a stale mount |
| `Install-PS5Gta6Save` / `Test-PS5Gta6Save` | Install an exported GTA VI save set into a PC runner (ASAV v1 to v2, slot headers built as the game writes them; `-WhatIf` first), and list slots the load menu would hide |
| `Send-PS5Gta6Save` | The reverse: write PC GTA VI saves (v2 to v1) back into the PS5 save images through garlic-savemgr; backs up the raw images first, verifies by read-back; `-WhatIf` first, game closed on the PS5 |
| `Dismount-PS5Disc` | Eject the disc in software by sending a bundled payload; refuses while a title runs (`-Force` overrides); `-WhatIf` first |
| `Expand-PS5Nsz` | Unpack a compressed Switch game (`.nsz`) into an `.nsp` on the console itself, with a progress bar, and check the checksums; refuses while a title runs (`-Force` overrides); `-WhatIf` first |
| `Install-PS5Pkg` | Install `.pkg` files that are on the console (games, then updates, then DLC) and return once they are really installed; loads `pkg-receiver.elf` when needed (`-Force` even while a title runs); `-Reinstall` orders one again; `-WhatIf` first |
| `Invoke-PS5SsmCommand` | STATUS REBOOT SHUTDOWN RESTMODE EJECT QUIT on :9112 |
| `Watch-PS5Boot` | Verdict watcher for an experiment boot: STABLE / CRASHED / TIMEOUT |
| `Invoke-PS5LateLoad` | Wait for the chain to settle, inject a payload, measure the crash window |
| `Watch-PS5Install` | PKG Manager (:8844) install to COMPLETED / FAILED / STALLED |
| `Watch-PS5GlintStream` | PC-local watcher for Glint stream deaths; never touches :7231 |

Watcher commands print progress and **return a verdict object** (`$v = Watch-PS5Boot`;
`$v.Verdict`) instead of exit codes; a script wants `if ($v.Verdict -ne 'STABLE') { exit 2 }`.
`Send-PS5Folder` writes every problem as a warning and returns the full list.

## Layout

```
PS5Tools/
├── PS5Tools.psd1    manifest: version, exported commands
├── PS5Tools.psm1    loader: Private first, then Public; exports only Public
├── Public/          one command per file, named after the function inside
├── Gui/             MainWindow.xaml: the desktop app layout
├── Payloads/        our own payloads, each with its source (disc-eject/, nsz-unpack/)
└── Private/         the engine room
    ├── Config.ps1       the shared settings file (%APPDATA%\PS5Tools\config.json)
    ├── Hosts.ps1        candidate addresses, probing resolution, first-run discovery
    ├── Tcp.ps1          connect-with-timeout, port probes, deadline polling
    ├── FtpProtocol.ps1  pure reply/PASV/size parsing (unit-tested, no sockets)
    ├── FtpSession.ps1   [PS5FtpSession]: connected client, login factory, per-command op wrapper
    ├── Pldmgr.ps1       pldmgr :8084 client (autoload, loadpayload, processes)
    ├── ConsoleHttp.ps1  curl-backed HTTP to console services (proxy-proof)
    ├── Elfldr.ps1       ELF magic validation + the :9021 send
    ├── DiscEject.ps1    parser for the disc-eject payload's result line
    ├── NszUnpack.ps1    client for the nsz-unpack payload: start a job, parse and follow its status
    ├── PkgInstall.ps1   .pkg header parser, install order to pkg-receiver, wait until installed
    ├── RemoteText.ps1   read and write small text files on the console
    ├── LogText.ps1      pure log filtering (pattern/context/tail), the log catalogue
    └── Gui.ps1          desktop app: background runner, handlers, pure helpers
PS5Tools.cmd         double-click launcher for the desktop app
tests/               Pester: pure functions + a scripted fake ftpsrv on loopback
```

To add a command: create `PS5Tools/Public/<Verb>-PS5<Noun>.ps1` with one function
(comment-based help included), add its name to `FunctionsToExport` in
`PS5Tools.psd1`, reuse the Private layer instead of writing sockets, and add a
test. Approved verbs, `PS5` noun prefix, `-ComputerName` for the console address.

The save-data commands are `Private/SaveManager.ps1` (garlic-savemgr :8082
client: records, mount, download) plus `Get-PS5Save`, `Receive-PS5Save` and
`Dismount-PS5Save` in `Public/`.

## Disc eject

`Dismount-PS5Disc` ejects the disc for a console whose eject button is broken. It
sends the bundled payload to elfldr and reads the result the payload writes to
`/data/disc-eject.txt` (the last result stays there). It refuses while a title is
running, since a crashing payload would take the title down; `-Force` overrides.

The payload is a separate GPL-3.0-or-later program. Its source sits beside the
binary in `PS5Tools/Payloads/disc-eject/`; build it with `make` using the
ps5-payload-dev SDK v0.45. It derives from BD-EJ
(https://github.com/SeregonWar/BD-EJ). An errno 5 result means a drive fault
that no software eject fixes.

## Unpacking a Switch game (.nsz)

An `.nsz` is a compressed `.nsp`, and an emulator that only reads `.nsp` cannot use
it. `Expand-PS5Nsz` unpacks it on the console, so nothing goes to the PC and back:

```powershell
Expand-PS5Nsz -Remote '/data/games/My Game.nsz' -WhatIf
Expand-PS5Nsz -Remote '/data/games/My Game.nsz'      # makes /data/games/My Game.nsp
```

The `.nsz` stays, so the console needs room for both files. While it works the new
file is called `My Game.nsp.part`; it gets its real name once the checksum of every
content file inside is right, and it is deleted when one is wrong. A `.part` that a power cut leaves behind is
replaced by the next run. Stopping the command does not stop the console. One file
is unpacked at a time.

The command writes `/data/nsz-unpack.job` (an id, the source, the destination), sends
the bundled payload to elfldr and follows the status line in `/data/nsz-unpack.txt`.

The payload is a separate GPL-3.0-or-later program with its source in
`PS5Tools/Payloads/nsz-unpack/`. `make` builds it with the ps5-payload-dev SDK v0.45,
and `make check` runs its tests on Linux without the SDK. Both download zstd 1.5.7
(BSD, `LICENSE.zstd`), which is built in.

## Installing a .pkg

`Install-PS5Pkg` installs `.pkg` files that are already on the console and returns
only when each game, update or DLC is really there:

```powershell
Install-PS5Pkg -Remote /data/torrents/MyGame.pkg -WhatIf
Install-PS5Pkg /data/torrents/MyGame.pkg, /data/torrents/MyUpdate.pkg
```

Every header is read before anything is ordered. A package counts as installed only
when the installed copy has the same header, so a new version is never taken for the
old one. The order goes to the
`pkg-receiver.elf` payload (:12800), which has to be installed in Payload Manager
and is loaded when it is not running. A path may hold only letters, digits, `. _ -`
and `/`; rename anything else with `Move-PS5Item`. The console only shows on the TV
why it rejects a package. The `.pkg` stays, and stopping the command does not stop
the console.

## Save data export

A save on the console is a PFS-encrypted image (`sdimg_*`). FTP copies it as
ciphertext, and no PC tool can open it: it can only be read by the console. So
the export runs through **garlic-savemgr** (`:8082`), which mounts one image and
serves the files inside it:

```
GET /api/saves -> GET /api/mount?idx=N -> GET /api/file list -> GET /api/download_file?name=... -> GET /api/unmount
```

The mount index is the save's position in `/api/saves`; the module attaches it at
parse time, so nothing downstream counts entries by hand again.

```powershell
Invoke-PS5Payload -Name garlic-savemgr.elf              # once per boot, unless in autoload
Get-PS5Save -TitleId PPSA38500                          # what is there, with mount Index
Receive-PS5Save -TitleId PPSA38500 -Destination D:\PS5-Saves\GTA6
Dismount-PS5Save                                        # only if an export was interrupted
```

`Receive-PS5Save` writes one folder per image (`sdimg_SAVEDATASARC0000`, ...),
checks every file against the size the payload reported, and unmounts in a
`finally` block. Backups (`sdimg_sce_bu_*`) are skipped unless `-IncludeBackup`
is passed.

### GTA VI saves into a PC runner

`Install-PS5Gta6Save` turns that export into the save tree of the PC runners
(CNF-Larp Community, Victory, darner): every `SARC` slot plus the autosave
(`memory.dat` becomes `SARC0015`). It needs nothing extra. Close the game first.

```powershell
$saves = "$env:LOCALAPPDATA\CNF-Larp-Community\data\7952987A\saves\0009000000000001\00000000-0000-0000-0000-00007952987a"
Install-PS5Gta6Save -Path D:\PS5-Saves\GTA6 -Destination $saves -WhatIf   # what changes
Install-PS5Gta6Save -Path D:\PS5-Saves\GTA6 -Destination $saves           # backs up, then installs
Test-PS5Gta6Save -Path $saves                                              # slots the menu would hide
```

The game lists a slot only if its 296-byte header carries the right data hash
and checksum; a wrong one hides the slot with no error (`Listed = False`). The
commands write them as the game does and never touch `Player` or
`SettingsProfileSettings`. The format is documented in
`%USERPROFILE%\.ecosystem\ps5\gta-6-save-format.md`.

### GTA VI saves back to the PS5

Close the game on the PS5 (the savemgr payload must be loaded), then
`Send-PS5Gta6Save -Path $saves -WhatIf`, then again without it; `-Slot SARC0015,SARC0003`
limits it. Each slot is converted from ASAV v2 back to the console's v1 and written into
its image (`SARCnnnn` to `sdimg_SAVEDATASARCnnnn`, the autosave `SARC0015` to
`sdimg_sce_sdmemory\memory.dat`, zero-padded to the fixed file size). The raw images are
backed up over FTP first (`-BackupPath`, default `Documents\PS5-Saves\<TitleId>\console-backup-<date>`),
each write is read back and compared, and `Player` / `SettingsProfileSettings` are never sent.
A slot with no image on the console is `NoConsoleSlot`.

## Tests

```powershell
Invoke-Pester -Path tests        # Pester 5/6; runs offline against a fake ftpsrv
```

The fake reproduces every ftpsrv quirk the client depends on: login on USER,
the UINT64_MAX SIZE sentinel for missing paths, MKD 550 on existing directories,
and a PASV reply advertising a foreign host (the tailscale fix).

## Crash recovery (test-family kstuff)

If a kstuff build crash-loops the console's payload deployment (~20-40 s after the
jailbreak), do not hand-edit `autoload.txt` (pldmgr must rewrite it; stray `\r` or
commas break it). Flash a known-good list through the crash window instead:

```powershell
Set-PS5Autoload -AutoloadList @('local/kstuff','!3000','local/ftpsrv') -WaitMinutes 30
```

Arm it before the power-cycle: pldmgr answers within seconds of the jailbreak,
BEFORE the crash lands. The flashing cycle still crashes once (the old list is
already loading); the power-cycle after it boots the new list. Proven four times
on 2026-11-28 recovering a 12.40 console. Measure boots with `Watch-PS5Boot`,
late-load candidates with `Invoke-PS5LateLoad`.

## ShadowMount+ titles stop launching

The console shows a launch error (`0x80940033` in the kernel log) for every
ShadowMount+ title, while PS4 games still start. In the ShadowMount log, a
`runtime release awaiting sandbox removal: <ID>` line has no `runtime release start`
after it, and every launch after that logs `launch mount unavailable: <ID>
status=16 (Device busy)`:

```powershell
Get-PS5Log -Log shadowmount -Pattern 'runtime release|launch mount'
```

A payload left a mount inside a closed app's sandbox, so the console never removed
it and ShadowMount+ waits forever. Known cause: `PS5SXHelper.elf`, the PS5SX2
helper build with the `/data` mount, under ShadowMount+ 1.7-beta5fix1; autoload
`PS5SXHelper-no-data-mount.elf` instead. A full restart clears the stuck sandbox.

## Installing a folder-format title

ShadowMount+ registers titles from folders under `/data/homebrew/<TITLEID>`
holding the app0 contents directly. Stage outside the scan root, then move in
with one rename so the scanner never sees a half-written title:

```powershell
Send-PS5Folder -LocalRoot C:\dump\PPSA00000-app0 -RemoteRoot /data/_install/PPSA00000
Move-PS5Item -Remote /data/_install/PPSA00000 -To /data/homebrew/PPSA00000
```

Both paths are on `/data`, so the rename is atomic. The next scan (every 15 s)
installs and registers the title - `[REG] Installed NEW!` in the ShadowMount
debug log. Re-running `Send-PS5Folder` resumes an interrupted upload, since
matching sizes are skipped.

## Installing an image-format title

ShadowMount+ mounts `.ffpkg` (UFS, recommended), `.exfat` and `.ffpfs` images.
ShadowMount+ 1.7beta12 installs an image dropped in `/data/homebrew` within one
scan; stage it in `/data/_install` and `Move-PS5Item` it in. Only 1.7-beta5fix1
needed the full path in `/data/shadowmount/manual.lst`, which still works for an
image kept anywhere else:

```powershell
@('/data/homebrew/PPSA00000.ffpkg') | Set-Content .\manual.lst -Encoding ASCII
Send-PS5Item -Local .\manual.lst -Remote /data/shadowmount/manual.lst
```

## ftpsrv quirks

- Raw sockets, not `FtpWebRequest`: the .NET client mis-parses subpaths on ftpsrv.
- Login is on `USER` (230); `PASS` answers 502. This is normal.
- `MKD` on an existing directory is `550 File exists`, and `SIZE` on a directory
  is a block count, so directory checks go through `CWD`.
- `RMD` refuses a non-empty directory, so a tree has to be emptied depth first;
  that is what `Remove-PS5Folder` does.
- `SIZE` on a missing path is `213 18446744073709551615`, not 550; the client
  maps that sentinel to missing.
- PASV advertises the console's interface IP (`127.0.0.1` from ftpsrv 0.23),
  unreachable from the PC, so the data channel always dials the control-connection
  host (`--ftp-skip-pasv-ip`).
- `APPE` appends to a file, which is how `Send-PS5Item -Resume` continues.
- SELF files (`eboot.bin`, `.prx`) are decrypted on download; LIST/SIZE report
  decrypted sizes. Uploads are byte-exact. Use `Receive-PS5Item
  -DisableSelfDecryption` for the original bytes when verifying a hash.
- `Invoke-PS5SsmCommand -Command QUIT` stops the SystemStateManager server until
  its payload is relaunched.

## ShadowMount+ notes

- The scanner pauses while any title is running, so installs started during
  gameplay look stuck.
- It can crash on app exit: `debug.log` stops at
  `[GAME] process exited, awaiting same-app handoff`, the mount and
  `/system_ex/app/<TITLEID>` link stay behind, and scan lines stop. Installed
  titles survive; discovery and installs do not.
- Recover with a payload restart, not a reboot:

  ```powershell
  Invoke-PS5Payload -Name shadowmountplus.elf
  ```

  On startup it removes stale mounts/links, installs queued sources and logs
  `Found N games.`
- Watch the install path with
  `Get-PS5Log -Log shadowmount -Pattern 'Installing|REG|IMG' -Tail 20`;
  `-Log shadowmount-prev` is the previous run, which is what to read after a crash.

## Related tools

| Need | Project | Notes |
|---|---|---|
| Watch, record or screenshot the console screen | [Glint](https://github.com/MiladRTX/Glint) | Payload serves H.264 + audio on :7231; `Glint.exe` or a browser views it. 60 Hz only; per-boot on our 12.40 - a real stream death wedges the encoder until a console restart |
| Let an agent see the screen and press buttons | [ps5-agent-remote](https://github.com/Jeff-Kazzee/ps5-agent-remote) | Sony Remote Play, no payload. MCP server on 127.0.0.1:8765 |
| Copy any disc the drive reads (CD, DVD) | [Disc Dumper for PS5](https://github.com/Spolaryzowany/Disc-Dumper-PS5) | Folder-format title. ISO, ZIP or plain files to `/data/disc dumps` or USB; fetch the result with `Receive-PS5Item`. Does not decrypt; Blu-ray untested by its author. Serves :8045 without a password while open |
| Write your own payloads and home-screen apps | [ps5-homebrew-starter](https://github.com/MiladRTX/ps5-homebrew-starter) | Built in WSL/Linux. Deploy payloads with `Send-PS5Elf`, apps with the folder-format flow above |

## Dependencies

- Windows PowerShell 5.1 or later (PowerShell 7 on Windows also works).
- Built-in .NET classes for TCP, file and text I/O; `curl.exe` for console HTTP;
  the `NetTCPIP` module (ships with Windows) for `Find-PS5Console`; Pester 5+ for
  the tests. No administrator rights required.
- Console-side services: ftpsrv :2121, pldmgr :8084, elfldr :9021, pkg-receiver
  :12800 for `Install-PS5Pkg`, optionally
  klogsrv :3232 and SystemStateManager :9112.

## Safety

Uploading, deleting, ejecting, rebooting, shutting down or loading a payload
changes the console. State what you are about to run and confirm with the user
first. Never put two kstuff builds in one autoload list. Rest mode panicked the
kernel under the kstuff test builds; it is untried under kstuff NG, so use full
power-off until it has been tested.

The payload layout, ports, storage map and failure modes are documented in
`%USERPROFILE%\.ecosystem\ps5\index.md` and the pages it lists.

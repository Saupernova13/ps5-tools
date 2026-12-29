---
name: ps5-tools
description: Control a jailbroken PS5 from Windows with the PS5Tools PowerShell module - FTP upload and download, recursive sync, log reading, payload loading, autoload management, save-data export through garlic-savemgr, disc eject, unpacking a compressed Switch game (.nsz) on the console, installing a .pkg that is on it, reboot and shutdown, discovery and boot/install/stream watchers. Use when the user asks to install a game on the PS5, copy files to or from it, copy or back up its save data, check its logs, load a payload, unpack an .nsz, install a .pkg, manage the boot chain, or power-cycle or eject it.
---

# ps5-tools

A PowerShell module (`PS5Tools`) for a jailbroken PS5. Raw sockets and built-in
.NET only, so there is nothing to install. Import once per session:

```powershell
Import-Module $HOME\Documents\github\ps5-tools\PS5Tools
```

## Addressing

Every command takes an optional `-ComputerName`, used exactly as given, never
probed. When omitted, `PS5_HOST`, then `PS5_HOST_FALLBACK`, then the hosts in the
shared settings file (`%APPDATA%\PS5Tools\config.json`) are probed, and the first
address that answers wins - so the same commands work on the LAN or over a tailnet.
With nothing set, the first command scans the local network and saves what it finds.

```powershell
Resolve-PS5Console                         # the address in use now; rescans the LAN if none answers
Find-PS5Console -Save                      # known hosts + /24 scan, saves what answers on 2121
Set-PS5Config -Hosts <lan-ip>, <tailnet-name>   # tried in order; Get-PS5Config shows them
```

Do not hard-code an address in scripts, docs or commits. A person without an
agent can do all of this in the desktop app: `PS5Tools.cmd` in the repo root, or
`Show-PS5Gui` from `powershell -STA`.

## Commands

| Command | Example |
|---|---|
| `Resolve-PS5Console` | `$ps5 = Resolve-PS5Console` - the address that answers on 2121 now; rescans the LAN and saves the hit when none does; nothing (plus a warning) when the console is off |
| `Find-PS5Console` | `Find-PS5Console -Save` - known hosts, then a /24 scan; returns `host:port` strings, or a warning and nothing |
| `Get-PS5Config` / `Set-PS5Config` | `Get-PS5Config` (saved hosts, env hosts, file path); `Set-PS5Config -Hosts <addr1>, <addr2>` |
| `Show-PS5Gui` | Opens the desktop app for a person (needs `powershell -STA`); agents use the commands instead |
| `Get-PS5ChildItem` | `Get-PS5ChildItem -Remote /data/homebrew` |
| `Get-PS5Item` | `(Get-PS5Item -Remote /data/shadowmount/debug.log).Size` |
| `Send-PS5Item` / `Receive-PS5Item` | `Send-PS5Item -Local G:\Game.iso -Remote /data/games/Game.iso` (progress bar with MB/s; `-Resume` continues a dropped upload with APPE); `Receive-PS5Item -Remote /user/app/PPSA00000/eboot.bin -Local .\eboot.bin -DisableSelfDecryption` |
| `Send-PS5Folder` | `Send-PS5Folder -LocalRoot C:\dump\app0 -RemoteRoot /data/_install/PPSA00000` (skips unchanged; `-VerifyOnly`; Write-Progress with files, bytes and time left; returns an object with a Problems list; resumes when re-run) |
| `New-PS5Directory` / `Remove-PS5Item` / `Move-PS5Item` | `New-PS5Directory -Remote /data/ps5-lsfg`; `Move-PS5Item -Remote /data/_install/PPSA00000 -To /data/homebrew/PPSA00000` |
| `Remove-PS5Folder` | `Remove-PS5Folder -Remote /user/app/PPSA00000` (recursive: files first, then directories deepest first; `-WhatIf` never connects; returns Files/Directories/Problems) |
| `Get-PS5Log` | `Get-PS5Log -Log shadowmount -Pattern 'Installing|REG' -Tail 20`; `-List` shows the catalogue; `Get-PS5Log -Live -Seconds 60 -Pattern 'BGFT\|PlayGoCore'` streams the kernel log from klogsrv, the only way to read it (start it before the fault, one client at a time) |
| `Send-PS5Elf` | `Send-PS5Elf -File .\payloads\lpz_framegen.elf` (raw bytes to elfldr :9021) |
| `Invoke-PS5Payload` | `Invoke-PS5Payload -Name vi-patch.elf` (payload already on the console, via pldmgr; a file name, a slot such as `local/vi-patch`, or a path; throws unless pldmgr answers `OK`) |
| `Get-PS5Payload` | `Get-PS5Payload \| Format-Table Name, Slot` (installed payloads; Name is what Invoke-PS5Payload takes, Slot is what pldmgr 0.6 writes in the autoload list) |
| `Get-PS5Save` / `Receive-PS5Save` / `Dismount-PS5Save` | `Get-PS5Save -TitleId PPSA38500`; `Receive-PS5Save -TitleId PPSA38500 -Destination D:\PS5-Saves` (mounts the PFS image through garlic-savemgr :8082, downloads decrypted, verifies sizes, unmounts); `Dismount-PS5Save` clears a stale mount |
| `Install-PS5Gta6Save` / `Test-PS5Gta6Save` | `Install-PS5Gta6Save -Path D:\PS5-Saves\GTA6 -Destination $saves -WhatIf` converts an export and installs it into the PC game; `Test-PS5Gta6Save -Path $saves` lists slots the load menu would hide |
| `Send-PS5Gta6Save` | `Send-PS5Gta6Save -Path $saves -WhatIf` writes PC GTA VI saves back into the PS5 save images (backs up the raw images, verifies by read-back); `-Slot SARC0015,SARC0003` limits it |
| `Get-PS5Autoload` / `Set-PS5Autoload` | `Set-PS5Autoload -AutoloadList @('local/kstuff','!3000','local/ftpsrv')` (pldmgr 0.6: slots, `!<ms>` is a pause; bare file names still resolve); add `-WaitMinutes 30` to flash through a crash-loop window |
| `Get-PS5Process` / `Stop-PS5Process` | find a pid (objects: Id, Name, MemoryMB; `-All` adds system processes), kill a wedged payload or a port clash. Several payloads run as `payload.elf` |
| `Dismount-PS5Disc` | `Dismount-PS5Disc -WhatIf` then `Dismount-PS5Disc`: the way to eject the disc (needs no SystemStateManager; refuses while a title runs, `-Force` overrides) |
| `Expand-PS5Nsz` | `Expand-PS5Nsz -Remote '/data/games/My Game.nsz' -WhatIf`, then without it: makes the `.nsp` next to it, on the console (`-To` for another path; refuses while a title runs, `-Force` overrides) |
| `Install-PS5Pkg` | `Install-PS5Pkg -Remote /data/torrents/MyGame.pkg -WhatIf`, then without it: installs `.pkg` files that are on the console and returns when they are really installed (`-Reinstall` orders one again; `-Force` loads the receiver even while a title runs) |
| `Invoke-PS5SsmCommand` | `Invoke-PS5SsmCommand -Command STATUS` (STATUS REBOOT SHUTDOWN RESTMODE EJECT QUIT) |
| `Watch-PS5Boot` | verdict object for an experiment boot: STABLE / CRASHED / TIMEOUT |
| `Invoke-PS5LateLoad` | settle the chain, inject a payload late, measure the crash window |
| `Watch-PS5Install` | PKG Manager install to COMPLETED / FAILED / STALLED |
| `Watch-PS5GlintStream` | PC-local Glint stream-death watcher; never touches :7231 |

Watcher commands return verdict objects, not exit codes:
`$v = Watch-PS5Boot -StableSeconds 150; if ($v.Verdict -ne 'STABLE') { ... }`.

## Install a folder-format title

ShadowMount+ registers titles from directories under `/data/homebrew/<TITLEID>`
holding the app0 contents directly. Stage the upload outside that scan root, then
move it in with one rename so the scanner never sees a half-written title:

```powershell
Send-PS5Folder -LocalRoot 'C:\dump\PPSA00000-app0' -RemoteRoot /data/_install/PPSA00000
Move-PS5Item -Remote /data/_install/PPSA00000 -To /data/homebrew/PPSA00000
```

Both paths are on `/data`, so the rename is atomic. The next scan (every 15 s)
installs the title and logs `[REG] Installed NEW!` in the ShadowMount debug log.

## Install an image-format title

ShadowMount+ mounts `.ffpkg` (UFS, recommended), `.exfat` and `.ffpfs` images.
ShadowMount+ 1.7beta12 installs an image dropped in `/data/homebrew` within one
scan. Stage it in `/data/_install` and `Move-PS5Item` it in, as for folders. Only
1.7-beta5fix1 needed the full path in `/data/shadowmount/manual.lst`, which still
works for an image kept anywhere else:

```powershell
@('/data/homebrew/PPSA00000.ffpkg') | Set-Content .\manual.lst -Encoding ASCII
Send-PS5Item -Local .\manual.lst -Remote /data/shadowmount/manual.lst
```

## Unpack a Switch game (.nsz)

`Expand-PS5Nsz` unpacks on the console: never copy an `.nsz` to the PC and back for it.
It can take half an hour for a big game, and it needs room for both files. It returns an
object with `Files`, `Verified` (files whose checksum is right) and `Size`, and throws
when anything is wrong: a damaged file never gets the name `.nsp`. Stopping the command, or losing
the connection, does not stop the console: read the status with
`Receive-PS5Item -Remote /data/nsz-unpack.txt -Local .\nsz.txt` (`state=done` is
finished). The `.nsz` stays; delete it with `Remove-PS5Item` only after a yes.

## Install a .pkg

`Install-PS5Pkg` returns only when the console has finished, so it can run for a long
time (about 70 MB/s). Give a game, its update and its DLC in one call: every header is
read first, then they install in that order. `AlreadyInstalled` means this very package
is there, not another version of it. It returns one object per package with
`Kind`, `TitleId`, `InstalledPath` and `AlreadyInstalled`, and throws otherwise; the
console's own reason is only on the TV. Paths with spaces, `%` or brackets are
refused: rename with `Move-PS5Item` first. Stopping the command does not stop the
install; run it again to keep waiting. The `.pkg` stays; delete it with
`Remove-PS5Item` only after a yes.

## Copy a disc

No command here reads a disc. The console app Disc Dumper for PS5
(https://github.com/Spolaryzowany/Disc-Dumper-PS5, a folder-format title) copies any
disc the drive accepts to an ISO, a ZIP or plain files in `/data/disc dumps` or on
USB. It does not decrypt, and its author has not tested Blu-ray. Someone starts it on
the console; fetch the result with `Receive-PS5Item`, then `Dismount-PS5Disc`.

## Copy save data off the console

A save is a PFS-encrypted `sdimg_*` image: a plain FTP copy is ciphertext that no
PC tool can read. Load the save manager once per boot, then export - it mounts
each image, downloads the decrypted files, verifies every size and unmounts.

```powershell
Invoke-PS5Payload -Name garlic-savemgr.elf               # :8082, skip if it is in autoload
Get-PS5Save -TitleId PPSA38500                           # records carry the mount Index
Receive-PS5Save -TitleId PPSA38500 -Destination D:\PS5-Saves\GTA6
Dismount-PS5Save                                        # only if an export was interrupted
```

One image is one slot, so a ten-slot title yields ten folders. `-User` takes the
uid or the profile name; `-IncludeBackup` adds the console's `sce_bu_*` copies.
If the PC dies mid-export an image stays mounted at `/data/mount_sd` - run
`Dismount-PS5Save` before the next export.

### GTA VI saves into the PC game (CNF-Larp, Victory, darner)

Export as above, close the game, then `Install-PS5Gta6Save -Path <export> -Destination <saves dir> -WhatIf`,
then again without `-WhatIf` (it zips the PC saves into the export folder first). A slot
missing from the in-game load menu means a bad header checksum: run
`Test-PS5Gta6Save -Path <saves dir>` (`Listed = False` is hidden). Never hand-build or
copy the `v1/1` header blob, and never install the PS5 `Player` profile.

### GTA VI saves back to the PS5

Close the game on the PS5 (the savemgr payload must be loaded), then
`Send-PS5Gta6Save -Path $saves -WhatIf`, then again without it; `-Slot SARC0015,SARC0003`
limits it. Each slot is converted from ASAV v2 back to the console's v1 and written into
its image (`SARCnnnn` to `sdimg_SAVEDATASARCnnnn`, the autosave `SARC0015` to
`sdimg_sce_sdmemory\memory.dat`, zero-padded to the fixed file size). The raw images are
backed up over FTP first (`-BackupPath`, default `Documents\PS5-Saves\<TitleId>\console-backup-<date>`),
each write is read back and compared, and `Player` / `SettingsProfileSettings` are never sent.
A slot with no image on the console is `NoConsoleSlot`. After a console reset, first
recreate the images from a raw `sdimg_*` backup through garlic's own import (web UI on
:8082, Import), then send the PC slots into them.

## Crash recovery

- A kstuff test build can crash-loop payload deployment ~20-40 s into a boot.
  Recover by flashing a known-good autoload list through the crash window - pldmgr
  answers within seconds of the jailbreak, BEFORE the crash lands. The flashing
  cycle still crashes once; the power-cycle after it boots the new list:

  ```powershell
  Set-PS5Autoload -AutoloadList @('local/kstuff','!3000','local/ftpsrv') -WaitMinutes 30
  ```

  Never hand-edit `/data/pldmgr/autoload.txt`: pldmgr must rewrite it, and a stray
  `\r` or comma breaks the chain. Never put two kstuff builds in one list.
- ShadowMount+ can crash on app exit. Recovery is a payload restart, not a reboot:

  ```powershell
  Invoke-PS5Payload -Name shadowmountplus.elf
  ```

  Read the previous run's log after a crash: `Get-PS5Log -Log shadowmount-prev`.
- ShadowMount+ titles stop launching (launch error on screen, `0x80940033` in the
  kernel log) while PS4 games still start. The SM+ log shows `runtime release
  awaiting sandbox removal: <ID>` with no `runtime release start` after it, then
  `launch mount unavailable: <ID> status=16 (Device busy)` for every title:

  ```powershell
  Get-PS5Log -Log shadowmount -Pattern 'runtime release|launch mount'
  ```

  A payload left a mount inside a closed app's sandbox, so the console never removed
  it. Known cause: `PS5SXHelper.elf`, the PS5SX2 helper build with the `/data` mount,
  under ShadowMount+ 1.7-beta5fix1; autoload `PS5SXHelper-no-data-mount.elf` instead.
  A full restart clears the stuck sandbox.

## Tests

```powershell
Invoke-Pester -Path tests    # offline; includes a scripted fake ftpsrv double
```

## Dependencies

Windows PowerShell 5.1 or later; built-in .NET TCP/file/text classes; `curl.exe`;
the `NetTCPIP` module (ships with Windows); Pester 5+ for tests. Console-side:
ftpsrv :2121, pldmgr :8084, elfldr :9021, optionally klogsrv :3232 and
SystemStateManager :9112. No administrator rights required.

## Safety

Uploading, deleting, ejecting, rebooting, shutting down or loading a payload
changes the console. State what you are about to run and confirm with the user
first. Rest mode panicked the kernel under the kstuff test builds; it is untried
under kstuff NG, so use full power-off until it has been tested.

pldmgr 0.6 performs actions only on POST (a GET to `/loadpayload:` answers 405);
the commands above already send POST. ftpsrv 0.23 advertises `127.0.0.1` in its
PASV reply, so any other FTP client must ignore that address (curl
`--ftp-skip-pasv-ip`); the module dials the control host itself.

The payload layout, ports, storage map and failure modes are documented in
`%USERPROFILE%\.ecosystem\ps5\index.md` and the pages it lists.

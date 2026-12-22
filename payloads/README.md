# payloads

Third-party PS5 payload binaries (`.elf`) go here. They are not committed (see `.gitignore`);
get them from their upstream releases. Our own payloads live in `PS5Tools/Payloads/` with their source.

| Payload | Source |
|---|---|
| `SystemStateManager.elf` | https://github.com/StonedModder/PS5-SystemStateManager/releases |
| `kstuff-1.15-dr-test4.elf` | drakmor's 12.xx FPKG test build (2026-11-27), from the GBATemp "PS5 Exploit Guide" attachment; also on drakmor's Discord. sha256 `2acac07e93192856f15cf9dcac645c821ea20c9d2a75438ebcfd988f739828be`. **Caution (2026-11-28): crash-loops this console's boot chain from dirty, warm AND clean boots - do not re-arm it without `flash-autoload.ps1` recovery ready.** |
| `kstuff-1.15-12.60-dr-stable-mod-by-mrk.elf` | MrKalach's 12.xx-tuned mod of drakmor's kstuff 1.15 (2026-11-28; only the A53 tamper method differs; GTA 6 launches on 12.40 under it, minimal autoload). From drakmor's Discord, fpkg-payloads / fpks-testing channel (Drakos/[ANNI] forward). sha256 `78a8b9cdf075619fa031e74efe9b7dec8b63995cf79f56d4159c99686f468f1a` |

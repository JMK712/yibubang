---
name: windows-portable-migration
description: Discover and inspect yibubang Windows ZIP builds, or perform an explicitly authorized in-place portable migration on the same Windows account and computer.
---

Use `scripts/migrate-windows-portable.ps1` and read `docs/windows-portable-migration.md`.

1. Discovery and preview are read-only. List Downloads or the requested folder with `-Json`. Prefer the exact requested Windows build SHA; do not silently apply the newest ZIP or accept an older Actions run.
2. For a requested migrate action, identify the exact ZIP and dedicated installed directory. Check the ZIP SHA-256 from the trusted build receipt, not a value calculated from an unverified replacement. Preview the paths first.
3. Do not apply without authorization for that install; never force-close or launch the app. Keep the Windows user's AppData and sync identity in place. Only the runtime SQLite tree below `.dart_tool\sqflite_common_ffi\databases` is copied from the install, without dropping WAL/SHM.
4. Use `-Apply` with the selected target and expected digest. Report backup location, preserved paths, and whether the new application or live cloud sync was actually verified. Never automatically delete the backup.

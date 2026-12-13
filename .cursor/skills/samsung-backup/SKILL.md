---
name: samsung-backup
description: >-
  Runs Samsung Android backup, classify, and cleanup via Backup-Android.ps1
  (ADB/MTP/Disk) under E:\Samsung. Use when the user asks to back up a phone,
  sync what is missing, classify or free space on Android backups, clean
  WhatsApp Databases, check ADB/MTP status, or work with Galaxy devices in
  E:\Samsung or the Samsung-Android-Backup repo.
---

# Samsung Android Backup

## Hard rules

1. **Never improvise** Delete/copy with ad-hoc Shell. Always drive `Backup-Android.ps1`.
2. Prefer repo scripts: `E:\Github\GiuBravo\Samsung-Android-Backup` (mirror also at `E:\Samsung`).
3. **Destructive ops require confirmation**: `Cleanup -Execute` and phone-side deletes only after the user explicitly agrees. Default = DryRun / list only.
4. Prefer **ADB** over MTP. If ADB unauthorized, run `Status` and tell the user to enable USB debugging / accept the prompt.

## Entrypoint

```powershell
cd E:\Github\GiuBravo\Samsung-Android-Backup
.\Backup-Android.ps1                  # Status + checklist
.\Backup-Android.ps1 Help
```

Policy lives in `E:\Samsung\backup-rules.json` (also in the repo). Reports go to `E:\Samsung\backup-reports\`.

## Default device

Focus device unless the user names another:

`Galaxy S23 FE SM-S711B DS`

MTP match hint: `S23 FE`

## Workflows

### Status / what is left

```powershell
.\Backup-Android.ps1 Status
```

Summarize connection (ADB/MTP), WhatsApp DB checklist, recent reports, and the next command from the script output.

### Backup (copy what is missing)

1. `.\Backup-Android.ps1 Backup -DeviceName "<Device>" -DryRun`
2. Show pending summary from the console / report JSON.
3. If the user wants the real copy: same without `-DryRun` (Auto picks ADB, else MTP).
4. Force MTP only if needed:

```powershell
.\Backup-Android.ps1 Backup -Transport Mtp -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS"
```

Disk (rare): `-Transport Disk -Source "F:\"`.

### Classify (what can be excluded)

```powershell
.\Backup-Android.ps1 Classify -DeviceName "<Device>"
# optional: -MinSizeMB 5
```

Report classes: `descartavel`, `rebaixavel`, `importante`, `critico`, `verificar`. Do not delete here.

### Cleanup (free space on HD backups)

1. List only (safe):

```powershell
.\Backup-Android.ps1 Cleanup -DeviceName "<Device>"
# optional: -IncludeRebaixavel   # games/OBB/streaming
```

2. Show candidates + approx GB.
3. **Ask before** `-Execute`. Only then:

```powershell
.\Backup-Android.ps1 Cleanup -DeviceName "<Device>" -IncludeRebaixavel -Execute
```

Never remove `importante` / `critico` / WhatsApp media / Telegram `files` via ad-hoc commands.

### WhatsApp Databases

Keep only `msgstore.db.crypt14`:

```powershell
.\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "<Device>" -DryRun
.\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "<Device>" -AlsoPhone   # needs ADB
```

Confirm before non-DryRun phone deletes.

## Progress / long runs

Scripts print phases, `[n/m] (%)`, elapsed/ETA/restantes, and console heartbeats (`.. Activity | status`) every few seconds. ADB aggregates small-file pulls (~3s) and streams % on large files; Sync measures a robocopy `/L` plan then heartbeats with current file, arq restantes, GB, MB/s, ETA and free space (via `/LOG`, no `/NFL`/`/NP`). After copy, fast integrity check: local exists + size match when known (ADB/Disk); MTP checks exists/non-empty; Sync checks dest path exists — no hashing. ADB retries once on size mismatch. For long jobs: run in background, monitor the terminal file, and give short status updates. Do not kill a healthy ADB/MTP/Sync because one folder is slow—look for heartbeat lines first.

## Do not

- Edit or invent parallel one-off delete/copy scripts when the entrypoint covers the task.
- Commit device data, `backup-reports/`, or `tools/platform-tools/`.
- Use MTP to delete on the phone (unstable). Use ADB or ask the user to delete manually.

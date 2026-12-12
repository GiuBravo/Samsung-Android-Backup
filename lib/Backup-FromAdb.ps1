<#
.SYNOPSIS
  Backup inteligente via ADB (adb pull), usando backup-rules.json.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$DeviceName,
  [string]$BackupRoot = "E:\Samsung",
  [string]$AdbPath,
  [string]$RemoteRoot = "/sdcard",
  [switch]$DryRun,
  [switch]$IncludeRebaixavel,
  [switch]$IncludeVerificar,
  [switch]$IncludeApk,
  [string[]]$OnlyPaths
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$here = Split-Path -Parent $PSScriptRoot
. (Join-Path $here "Backup-Rules.ps1")
. (Join-Path $PSScriptRoot "Progress.ps1")

if (-not $AdbPath) {
  $cands = @(
    (Join-Path $BackupRoot "tools\platform-tools\adb.exe"),
    (Join-Path $here "tools\platform-tools\adb.exe"),
    "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
  )
  foreach ($c in $cands) { if (Test-Path $c) { $AdbPath = $c; break } }
  if (-not $AdbPath) {
    $cmd = Get-Command adb -EA SilentlyContinue
    if ($cmd) { $AdbPath = $cmd.Source }
  }
}
if (-not $AdbPath -or -not (Test-Path $AdbPath)) { throw "adb.exe nao encontrado" }

$rules = Import-AndroidBackupRules -RulesPath (Join-Path $BackupRoot "backup-rules.json")
$safeName = New-SafeDeviceFolderName -Name $DeviceName
$destRoot = Join-Path $BackupRoot $safeName
$reportsDir = Join-Path $BackupRoot "backup-reports"
New-Item -ItemType Directory -Force -Path $destRoot, $reportsDir | Out-Null

function Invoke-AdbExe {
  param([string[]]$ArgList)
  # adb writes progress to stderr; with ErrorAction=Stop that becomes a terminating error
  $prevEa = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & $AdbPath @ArgList 2>&1
    $code = $LASTEXITCODE
  }
  finally {
    $ErrorActionPreference = $prevEa
  }
  return [PSCustomObject]@{ ExitCode = $code; Output = @($out | ForEach-Object { "$_" }) }
}

function Invoke-AdbShell {
  param([Parameter(Mandatory)][string]$Command)
  # IMPORTANT on Windows: pass the remote command as ONE argument after "shell"
  $prevEa = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & $AdbPath shell $Command 2>&1
    $code = $LASTEXITCODE
  }
  finally {
    $ErrorActionPreference = $prevEa
  }
  return [PSCustomObject]@{ ExitCode = $code; Output = @($out | ForEach-Object { "$_" }) }
}

function Escape-AdbSingleQuote([string]$Path) {
  return ($Path -replace "'", "'\''")
}

function Get-AdbLines([string]$RemotePath) {
  $q = Escape-AdbSingleQuote $RemotePath
  $r = Invoke-AdbShell "ls -1 -- '$q' 2>/dev/null"
  if ($r.ExitCode -ne 0) { return @() }
  return @($r.Output | Where-Object { $_ -and $_.Trim() -ne "" -and $_ -notmatch 'No such file|Permission denied|Not a directory' } | ForEach-Object { $_.Trim() })
}

function Test-AdbPath([string]$RemotePath) {
  $q = Escape-AdbSingleQuote $RemotePath
  $r = Invoke-AdbShell "if [ -e '$q' ]; then echo YES; else echo NO; fi"
  return (($r.Output -join "`n") -match 'YES')
}

function Test-AdbDir([string]$RemotePath) {
  $q = Escape-AdbSingleQuote $RemotePath
  $r = Invoke-AdbShell "if [ -d '$q' ]; then echo YES; else echo NO; fi"
  return (($r.Output -join "`n") -match 'YES')
}

function Get-AdbStat([string]$RemotePath) {
  $q = Escape-AdbSingleQuote $RemotePath
  $r = Invoke-AdbShell "stat -c '%s|%Y' -- '$q' 2>/dev/null"
  if ($r.ExitCode -ne 0) { return $null }
  $line = ($r.Output | Where-Object { $_ -match '\|' } | Select-Object -First 1)
  if (-not $line) { return $null }
  $parts = "$line" -split '\|'
  if ($parts.Count -lt 2) { return $null }
  return [PSCustomObject]@{
    Size = [int64]$parts[0]
    Mtime = [DateTimeOffset]::FromUnixTimeSeconds([int64]$parts[1]).LocalDateTime
  }
}

function Should-CopyRel([string]$Rel) {
  if (-not $OnlyPaths -or $OnlyPaths.Count -eq 0) { return $true }
  foreach ($o in $OnlyPaths) {
    $on = $o.Replace("\", "/")
    $rn = $Rel.Replace("\", "/")
    if ($rn -eq $on -or $rn.StartsWith("$on/", [StringComparison]::OrdinalIgnoreCase) -or $on.StartsWith("$rn/", [StringComparison]::OrdinalIgnoreCase)) {
      return $true
    }
  }
  return $false
}

$log = [System.Collections.Generic.List[object]]::new()
$pending = [System.Collections.Generic.List[object]]::new()
$copied = 0
$skipped = 0

function Queue-Pull {
  param([string]$Rel, [string]$Remote, [string]$Class, [string]$Action, [string]$Detail = "")
  $pending.Add([PSCustomObject]@{
      Rel = $Rel; Remote = $Remote; Class = $Class; Action = $Action; Detail = $Detail
    }) | Out-Null
}

function Get-PathDecision([string]$Rel) {
  $pkg = $null
  if ($Rel -match '(?i)^Android/(data|obb|media)/([^/]+)') { $pkg = $Matches[2] }
  $class = Get-AndroidPathClass -Rules $rules -RelPath $Rel -PackageName $pkg
  if ($Rel -match '(?i)^APK(/|$)' -and -not $IncludeApk -and -not $IncludeRebaixavel) {
    $class = "rebaixavel"
  }
  $behavior = Get-AndroidBackupBehavior -Rules $rules -Class $class `
    -IncludeRebaixavel:$IncludeRebaixavel -IncludeVerificar:$IncludeVerificar
  return [PSCustomObject]@{ Class = $class; Behavior = $behavior }
}

function Compare-AdbTreeBulk {
  param([string]$Rel, [string]$Remote)
  if (-not (Should-CopyRel $Rel)) { return }
  $decision = Get-PathDecision $Rel
  if ($decision.Behavior -eq "skip" -or $decision.Behavior -eq "skip_review") {
    $script:skipped++
    $log.Add([PSCustomObject]@{ path = $Rel; action = $decision.Behavior; class = $decision.Class }) | Out-Null
    return
  }

  $localPath = Join-Path $destRoot ($Rel.Replace("/", [IO.Path]::DirectorySeparatorChar))
  if (-not (Test-Path -LiteralPath $localPath)) {
    Queue-Pull -Rel $Rel -Remote $Remote -Class $decision.Class -Action "pull_dir" -Detail "missing locally"
    return
  }

  Write-Host ("  scanning {0} ..." -f $Rel) -ForegroundColor DarkGray
  $q = Escape-AdbSingleQuote $Remote
  $scanSw = [Diagnostics.Stopwatch]::StartNew()
  Write-Heartbeat -Activity "Comparando (ADB)" -Status ("find {0} ..." -f $Rel)
  $r = Invoke-AdbShell "find '$q' -type f -printf '%s|%T@|%P\n' 2>/dev/null"
  Write-Heartbeat -Activity "Comparando (ADB)" -Status ("parse {0} ({1} linhas, {2})" -f $Rel, @($r.Output).Count, (Format-Elapsed $scanSw.Elapsed))
  $missing = 0
  $outdated = 0
  $lineIdx = 0
  $lineTotal = @($r.Output).Count
  foreach ($line in $r.Output) {
    $lineIdx++
    if (($lineIdx % 500) -eq 0) {
      Write-Heartbeat -Activity "Comparando (ADB)" -Status ("parse {0} [{1}/{2}] ({3})" -f $Rel, $lineIdx, $lineTotal, (Format-Elapsed $scanSw.Elapsed)) -PercentComplete ([int](($lineIdx * 100.0) / [math]::Max(1, $lineTotal)))
    }
    if (-not ($line -match '^(\d+)\|([0-9.]+)\|(.+)$')) { continue }
    $size = [int64]$Matches[1]
    $mtime = [DateTimeOffset]::FromUnixTimeSeconds([int64][double]$Matches[2]).LocalDateTime
    $relFile = $Matches[3].Replace("\", "/")
    $childRel = "$Rel/$relFile"
    if (-not (Should-CopyRel $childRel)) { continue }
    if ($relFile -match '(?i)(^|/)\.thumbnails(/|$)') { continue }

    $localFile = Join-Path $localPath ($relFile.Replace("/", [IO.Path]::DirectorySeparatorChar))
    $remoteFile = "$Remote/$relFile"
    if (-not (Test-Path -LiteralPath $localFile)) {
      Queue-Pull -Rel $childRel -Remote $remoteFile -Class $decision.Class -Action "pull_file" -Detail "missing; size=$size"
      $missing++
    }
    else {
      $li = Get-Item -LiteralPath $localFile -Force
      if ($li.Length -ne $size -or $mtime -gt $li.LastWriteTime.AddMinutes(1)) {
        Queue-Pull -Rel $childRel -Remote $remoteFile -Class $decision.Class -Action "update_file" -Detail ("remoteSize={0} localSize={1}" -f $size, $li.Length)
        $outdated++
      }
    }
  }
  Write-Host ("  {0}: missing={1} outdated={2}" -f $Rel, $missing, $outdated) -ForegroundColor DarkGray
}

function Walk-AdbRoot {
  param([string]$Remote)
  $names = Get-AdbLines $Remote
  foreach ($name in $names) {
    if ($name -in @('.', '..')) { continue }
    $childRel = $name
    if (-not (Should-CopyRel $childRel)) { continue }
    if ($name -eq '.$Trash$' -or $name -eq '.Trash' -or $name -eq '.thumbnails') {
      $script:skipped++
      $log.Add([PSCustomObject]@{ path = $childRel; action = "skipped"; class = "descartavel" }) | Out-Null
      continue
    }

    $remoteChild = "$Remote/$name"
    $decision = Get-PathDecision $childRel
    if ($decision.Behavior -eq "skip" -or $decision.Behavior -eq "skip_review") {
      $script:skipped++
      $log.Add([PSCustomObject]@{ path = $childRel; action = $decision.Behavior; class = $decision.Class }) | Out-Null
      continue
    }

    $localPath = Join-Path $destRoot $name
    $isDir = Test-AdbDir $remoteChild
    if ($isDir) {
      # Deep trees handled below; only flag missing top-level dirs not in deep list
      if (-not (Test-Path -LiteralPath $localPath)) {
        Queue-Pull -Rel $childRel -Remote $remoteChild -Class $decision.Class -Action "pull_dir" -Detail "missing locally"
      }
    }
    else {
      $stat = Get-AdbStat $remoteChild
      if (-not (Test-Path -LiteralPath $localPath)) {
        Queue-Pull -Rel $childRel -Remote $remoteChild -Class $decision.Class -Action "pull_file" -Detail ("missing; size={0}" -f $(if ($stat) { $stat.Size } else { "?" }))
      }
      elseif ($stat) {
        $local = Get-Item -LiteralPath $localPath -Force
        if ($stat.Size -ne $local.Length -or $stat.Mtime -gt $local.LastWriteTime.AddMinutes(1)) {
          Queue-Pull -Rel $childRel -Remote $remoteChild -Class $decision.Class -Action "update_file" -Detail ("remoteSize={0} localSize={1}" -f $stat.Size, $local.Length)
        }
      }
    }
  }
}

Write-Host "Transport : ADB ($AdbPath)" -ForegroundColor Cyan
Write-Host "Remote    : $RemoteRoot"
Write-Host "Destino   : $destRoot"
Write-Host ""

Write-Phase "1/3 Listando raiz do telefone"
Walk-AdbRoot -Remote $RemoteRoot

$deepTrees = @(
  "DCIM",
  "Download",
  "Documents",
  "Pictures",
  "Movies",
  "Music",
  "Recordings",
  "Android/media/com.whatsapp/WhatsApp/Databases",
  "Android/media/com.whatsapp/WhatsApp/Backups",
  "Android/data/org.telegram.messenger/files"
)
$treesToScan = @($deepTrees | Where-Object { (Should-CopyRel $_) -and (Test-AdbPath "$RemoteRoot/$_") })
Write-Phase ("2/3 Comparando pastas importantes ({0})" -f $treesToScan.Count)
$scanIdx = 0
foreach ($rel in $treesToScan) {
  $scanIdx++
  Write-Step -Index $scanIdx -Total $treesToScan.Count -Message ("scan {0}" -f $rel) -Activity "Comparando (ADB)"
  Compare-AdbTreeBulk -Rel $rel -Remote "$RemoteRoot/$rel"
}
Write-StepDone -Activity "Comparando (ADB)"

Write-Phase ("3/3 Pendencias: {0}" -f $pending.Count)
$show = @($pending | Sort-Object Class, Rel)
$maxShow = 40
$show | Select-Object -First $maxShow | ForEach-Object {
  "  [{0,-10}] {1,-11} {2}" -f $_.Action, $_.Class, $_.Rel
}
if ($show.Count -gt $maxShow) {
  Write-Host ("  ... +{0} itens (ver relatorio JSON)" -f ($show.Count - $maxShow)) -ForegroundColor DarkGray
}

if ($DryRun) {
  Write-Host "`nDryRun: nenhuma copia feita." -ForegroundColor Yellow
}
else {
  $total = $pending.Count
  if ($total -eq 0) {
    Write-Host "Nada a copiar — backup ja esta alinhado." -ForegroundColor Green
  }
  $i = 0
  foreach ($job in $pending) {
    $i++
    $localParent = Join-Path $destRoot ((Split-Path $job.Rel -Parent).Replace("/", [IO.Path]::DirectorySeparatorChar))
    if ([string]::IsNullOrWhiteSpace((Split-Path $job.Rel -Parent))) { $localParent = $destRoot }
    New-Item -ItemType Directory -Force -Path $localParent | Out-Null
    $localTarget = Join-Path $destRoot ($job.Rel.Replace("/", [IO.Path]::DirectorySeparatorChar))
    Write-Step -Index $i -Total $total -Message ("pull {0}" -f $job.Rel) -Activity "Copiando (ADB)"
    if ($job.Action -eq "pull_dir") {
      New-Item -ItemType Directory -Force -Path $localTarget | Out-Null
      $r = Invoke-AdbExe -ArgList @("pull", $job.Remote, $localTarget)
    }
    else {
      $r = Invoke-AdbExe -ArgList @("pull", $job.Remote, $localTarget)
    }
    if ($r.ExitCode -ne 0) {
      Write-Host ("  ERRO exit={0} {1}" -f $r.ExitCode, ($r.Output -join ' ')) -ForegroundColor Red
      $log.Add([PSCustomObject]@{ path = $job.Rel; action = "error"; class = $job.Class; detail = ($r.Output -join ' ') }) | Out-Null
    }
    else {
      Write-Host "  OK" -ForegroundColor Green
      $script:copied++
      $log.Add([PSCustomObject]@{ path = $job.Rel; action = "copied"; class = $job.Class }) | Out-Null
    }
  }
  Write-StepDone -Activity "Copiando (ADB)"
}

$stamp = Get-Date -Format "yyyy-MM-dd-HHmmss"
$reportPath = Join-Path $reportsDir "backup-adb-$safeName-$stamp.json"
[PSCustomObject]@{
  timestamp = (Get-Date).ToString("o")
  transport = "adb"
  device    = $safeName
  remoteRoot = $RemoteRoot
  dryRun    = [bool]$DryRun
  pending   = @($pending | Select-Object Rel, Class, Action, Detail)
  log       = $log
  copied    = $copied
  skipped   = $skipped
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $reportPath -Encoding UTF8

Write-Host "`nRelatorio: $reportPath"
Write-Host ("Copied={0} SkippedPolicy={1} PendingListed={2}" -f $copied, $skipped, $pending.Count)

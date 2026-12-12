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

  Write-Host ("  scanning {0} ... (find no telefone; pode demorar)" -f $Rel) -ForegroundColor DarkGray
  $q = Escape-AdbSingleQuote $Remote
  $scanSw = [Diagnostics.Stopwatch]::StartNew()
  $adbForFind = $AdbPath
  $findRaw = Invoke-WithConsoleHeartbeat -Activity "Comparando (ADB)" -Status ("find {0}" -f $Rel) -IntervalSec 5 `
    -ArgumentList @($adbForFind, $q) -Work {
    param($Adb, $QuotedRemote)
    $prevEa = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
      $out = & $Adb shell "find '$QuotedRemote' -type f -printf '%s|%T@|%P\n' 2>/dev/null" 2>&1
      $code = $LASTEXITCODE
    }
    finally {
      $ErrorActionPreference = $prevEa
    }
    [PSCustomObject]@{ ExitCode = $code; Output = @($out | ForEach-Object { "$_" }) }
  }
  $r = @($findRaw)[-1]
  Write-Heartbeat -Activity "Comparando (ADB)" -Status ("parse {0} ({1} linhas, {2})" -f $Rel, @($r.Output).Count, (Format-Elapsed $scanSw.Elapsed)) -ForceHost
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
$scanSwAll = [Diagnostics.Stopwatch]::StartNew()
foreach ($rel in $treesToScan) {
  $scanIdx++
  Write-Step -Index $scanIdx -Total $treesToScan.Count -Message ("scan {0}" -f $rel) -Activity "Comparando (ADB)" -Stopwatch $scanSwAll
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
  else {
    Write-Host ("Copiando {0} itens via ADB (progresso a cada ~3s + arquivos grandes)..." -f $total) -ForegroundColor DarkGray
  }
  $i = 0
  $copySw = [Diagnostics.Stopwatch]::StartNew()
  $reportSw = [Diagnostics.Stopwatch]::StartNew()
  $errorsCount = 0
  $verifyFailCount = 0
  $verifiedCount = 0
  foreach ($job in $pending) {
    $i++
    $localParent = Join-Path $destRoot ((Split-Path $job.Rel -Parent).Replace("/", [IO.Path]::DirectorySeparatorChar))
    if ([string]::IsNullOrWhiteSpace((Split-Path $job.Rel -Parent))) { $localParent = $destRoot }
    New-Item -ItemType Directory -Force -Path $localParent | Out-Null
    $localTarget = Join-Path $destRoot ($job.Rel.Replace("/", [IO.Path]::DirectorySeparatorChar))

    $knownSize = Get-SizeFromDetailText -Detail $job.Detail
    $isDirJob = ($job.Action -eq "pull_dir")
    $isLarge = (($null -ne $knownSize) -and ($knownSize -ge 5MB)) -or $isDirJob
    $announce = $isLarge -or $i -eq 1 -or $i -eq $total -or $reportSw.Elapsed.TotalSeconds -ge 3

    if ($announce) {
      $leaf = Split-Path $job.Rel -Leaf
      $sizeHint = if (($null -ne $knownSize) -and ($knownSize -gt 0)) { " ({0})" -f (Format-Bytes $knownSize) } else { "" }
      $rate = if ($copySw.Elapsed.TotalSeconds -ge 1 -and ($i - 1) -gt 0) {
        (" | {0:N0} arq/s" -f (($i - 1) / $copySw.Elapsed.TotalSeconds))
      } else { "" }
      Write-Step -Index $i -Total $total -Message ("pull {0}{1}{2}" -f $leaf, $sizeHint, $rate) `
        -Activity "Copiando (ADB)" -Stopwatch $copySw
      if (-not $isLarge) {
        Write-HostHeartbeat -Message ("caminho: {0}" -f $job.Rel) -Force
      }
      $reportSw.Restart()
    }

    $itemSw = [Diagnostics.Stopwatch]::StartNew()
    $pullOk = $false
    $lastPullOut = ""
    $lastVerify = $null
    $maxAttempts = 2
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
      if ($isDirJob) {
        New-Item -ItemType Directory -Force -Path $localTarget | Out-Null
      }
      elseif ($attempt -gt 1 -and (Test-Path -LiteralPath $localTarget) -and -not (Get-Item -LiteralPath $localTarget -Force).PSIsContainer) {
        Remove-Item -LiteralPath $localTarget -Force -ErrorAction SilentlyContinue
      }

      $pullOut = [System.Collections.Generic.List[string]]::new()
      $lastPullPct = -1
      $beatSw = [Diagnostics.Stopwatch]::StartNew()
      $prevEa = $ErrorActionPreference
      $ErrorActionPreference = 'Continue'
      try {
        & $AdbPath pull $job.Remote $localTarget 2>&1 | ForEach-Object {
          $line = "$_"
          [void]$pullOut.Add($line)
          if ($isLarge -and $line -match '\[\s*(\d+)%\]') {
            $p = [int]$Matches[1]
            if ($p -ne $lastPullPct -and ($p -eq 100 -or ($p - $lastPullPct) -ge 5 -or $beatSw.Elapsed.TotalSeconds -ge 3)) {
              $overall = if ($total -gt 0) {
                [int](((($i - 1) * 100.0) + $p) / $total)
              } else { $p }
              Write-Heartbeat -Activity "Copiando (ADB)" `
                -Status ("[{0}/{1}] {2}% {3} ({4})" -f $i, $total, $p, (Split-Path $job.Rel -Leaf), (Format-Elapsed $itemSw.Elapsed)) `
                -PercentComplete $overall -ForceHost
              $lastPullPct = $p
              $beatSw.Restart()
            }
          }
          elseif ($line -match '(?i)error|failed|permission' -and $line.Trim() -ne '') {
            Write-HostHeartbeat -Message $line -Color DarkYellow -Force
          }
        }
        $pullCode = $LASTEXITCODE
      }
      finally {
        $ErrorActionPreference = $prevEa
      }
      $lastPullOut = ($pullOut -join ' ')

      if ($pullCode -ne 0) {
        if ($attempt -lt $maxAttempts) {
          Write-HostHeartbeat -Message ("pull falhou exit={0}; retentando ({1}/{2})" -f $pullCode, $attempt, $maxAttempts) -Color DarkYellow -Force
          continue
        }
        break
      }

      $lastVerify = Test-CopiedFileIntegrity -LocalPath $localTarget -ExpectedBytes $knownSize -IsDirectory:$isDirJob
      if ($lastVerify.Ok) {
        $pullOk = $true
        break
      }

      if ($attempt -lt $maxAttempts) {
        Write-HostHeartbeat -Message ("integridade {0} (local={1} esperado={2}); retentando ({3}/{4})" -f `
            $lastVerify.Reason,
            $(if ($null -ne $lastVerify.LocalBytes) { Format-Bytes $lastVerify.LocalBytes } else { "?" }),
            $(if ($null -ne $lastVerify.ExpectedBytes) { Format-Bytes $lastVerify.ExpectedBytes } else { "?" }),
            $attempt, $maxAttempts) -Color DarkYellow -Force
      }
    }

    if (-not $pullOk) {
      $errorsCount++
      if ($lastVerify -and -not $lastVerify.Ok) {
        $verifyFailCount++
        Write-Host ("  ERRO integridade [{0}/{1}] {2} local={3} esperado={4}  {5}" -f `
            $i, $total, $lastVerify.Reason,
            $(if ($null -ne $lastVerify.LocalBytes) { Format-Bytes $lastVerify.LocalBytes } else { "?" }),
            $(if ($null -ne $lastVerify.ExpectedBytes) { Format-Bytes $lastVerify.ExpectedBytes } else { "?" }),
            $job.Rel) -ForegroundColor Red
        $log.Add([PSCustomObject]@{
            path = $job.Rel; action = "verify_fail"; class = $job.Class
            detail = ("{0}; local={1}; expected={2}; pull={3}" -f $lastVerify.Reason, $lastVerify.LocalBytes, $lastVerify.ExpectedBytes, $lastPullOut)
          }) | Out-Null
      }
      else {
        Write-Host ("  ERRO [{0}/{1}] pull {2}" -f $i, $total, $job.Rel) -ForegroundColor Red
        $log.Add([PSCustomObject]@{ path = $job.Rel; action = "error"; class = $job.Class; detail = $lastPullOut }) | Out-Null
      }
    }
    else {
      $script:copied++
      $verifiedCount++
      $log.Add([PSCustomObject]@{
          path = $job.Rel; action = "copied"; class = $job.Class
          verified = $true; bytes = $lastVerify.LocalBytes
        }) | Out-Null
      if ($isLarge -or $announce) {
        $vHint = if ($null -ne $lastVerify.LocalBytes) { " verificado {0}" -f (Format-Bytes $lastVerify.LocalBytes) } else { " verificado" }
        Write-Host ("  OK [{0}/{1}] ({2}){3}" -f $i, $total, (Format-Elapsed $itemSw.Elapsed), $vHint) -ForegroundColor Green
      }
    }
  }
  if ($total -gt 0) {
    Write-Host ("Resumo copia: {0} ok (verificados), {1} erro(s) [{2} integridade], {3} total em {4}" -f `
        $copied, $errorsCount, $verifyFailCount, $total, (Format-Elapsed $copySw.Elapsed)) -ForegroundColor Cyan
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
  verified  = $(if ($DryRun) { 0 } else { $verifiedCount })
  verifyFail = $(if ($DryRun) { 0 } else { $verifyFailCount })
  integrity = "size+exists (no hash)"
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $reportPath -Encoding UTF8

Write-Host "`nRelatorio: $reportPath"
Write-Host ("Copied={0} Verified={1} VerifyFail={2} SkippedPolicy={3} PendingListed={4}" -f `
    $copied, $(if ($DryRun) { 0 } else { $verifiedCount }), $(if ($DryRun) { 0 } else { $verifyFailCount }), $skipped, $pending.Count)

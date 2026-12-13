<#
.SYNOPSIS
  Remove do backup local pastas classificadas como descartaveis (e opcionalmente rebaixaveis).

.DESCRIPTION
  Por padrao so lista (DryRun). Passe -Execute para apagar de verdade.
  Classes alvo: descartavel; com -IncludeRebaixavel tambem rebaixavel.
  Nunca remove importante/critico (exceto cleanupForcePackages nas regras).
  Tambem limpa Databases extras do WhatsApp (mantem so msgstore.db.crypt14)
  e cache do Telegram (files/ permanece).

.EXAMPLE
  .\lib\Cleanup-AndroidBackup.ps1 -Root "F:\Samsung" -IncludeRebaixavel
  .\lib\Cleanup-AndroidBackup.ps1 -Root "F:\Samsung" -IncludeRebaixavel -Execute -Fast
#>
[CmdletBinding()]
param(
  [string]$Root = "E:\Samsung",
  [string]$Device,
  [int]$MinSizeMB = 0,
  [switch]$IncludeRebaixavel,
  [switch]$Execute,
  [switch]$Fast,
  [string]$KeepDbName = "msgstore.db.crypt14",
  [string]$OutReport
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot "Backup-Rules.ps1")
. (Join-Path $PSScriptRoot "Progress.ps1")

$rulesPath = Join-Path $Root "backup-rules.json"
if (-not (Test-Path -LiteralPath $rulesPath)) {
  $rulesPath = Join-Path $repoRoot "backup-rules.json"
}
$rules = Import-AndroidBackupRules -RulesPath $rulesPath
$reportsDir = Join-Path $Root "backup-reports"
if (-not (Test-Path -LiteralPath $reportsDir)) {
  $fallbackReports = Join-Path "E:\Samsung" "backup-reports"
  if (Test-Path -LiteralPath $fallbackReports) { $reportsDir = $fallbackReports }
  else { New-Item -ItemType Directory -Force -Path $reportsDir | Out-Null }
}

$forcePackages = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
if ($rules.PSObject.Properties.Name -contains "cleanupForcePackages" -and $rules.cleanupForcePackages) {
  foreach ($p in @($rules.cleanupForcePackages)) { [void]$forcePackages.Add([string]$p) }
}

$targetClasses = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
[void]$targetClasses.Add("descartavel")
if ($IncludeRebaixavel) { [void]$targetClasses.Add("rebaixavel") }

$skipDirNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
@("backup-reports", "tools", "lib", "legacy", ".git") | ForEach-Object { [void]$skipDirNames.Add($_) }

$devices = if ($Device) {
  @(Get-Item -LiteralPath (Join-Path $Root $Device))
}
else {
  @(Get-ChildItem -LiteralPath $Root -Directory -Force -EA SilentlyContinue | Where-Object {
      -not $skipDirNames.Contains($_.Name) -and
      $_.Name -notlike "backup-*" -and
      $_.Name -notmatch '\.(ps1|json)$'
    })
}

if ($devices.Count -eq 0) {
  throw "Nenhum dispositivo encontrado em $Root"
}

$modeLabel = if ($Execute) { "EXECUTE (apagando)" } else { "DryRun (apenas lista)" }
Write-Host ("Cleanup — {0}" -f $modeLabel) -ForegroundColor Cyan
Write-Host ("Root: {0}" -f $Root)
Write-Host ("Regras: {0}" -f $rulesPath)
Write-Host ("Classes alvo: {0}" -f (($targetClasses | Sort-Object) -join ", "))
Write-Host ("Dispositivos: {0}" -f $devices.Count)
if ($Fast) { Write-Host "Fast: sem medir tamanho antes de apagar" -ForegroundColor DarkYellow }

function Get-FolderBytes([string]$Path) {
  if ($Fast -and $Execute) { return [int64]0 }
  # StrictMode: Measure-Object omits Sum when there are no files
  $m = Get-ChildItem -LiteralPath $Path -Recurse -File -Force -EA SilentlyContinue | Measure-Object -Property Length -Sum
  if ($null -eq $m -or $null -eq $m.PSObject.Properties['Sum'] -or $null -eq $m.Sum) { return [int64]0 }
  return [int64]$m.Sum
}

function Remove-TreeFast([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $true }
  $null = cmd /c "rd /s /q `"$Path`"" 2>&1
  if (Test-Path -LiteralPath $Path) {
    Remove-Item -LiteralPath $Path -Recurse -Force -EA SilentlyContinue
  }
  return -not (Test-Path -LiteralPath $Path)
}

$candidates = [System.Collections.Generic.List[object]]::new()
$waDbDeletes = [System.Collections.Generic.List[object]]::new()
$devIdx = 0

foreach ($dev in $devices) {
  $devIdx++
  Write-Step -Index $devIdx -Total $devices.Count -Message ("scan {0}" -f $dev.Name) -Activity "Cleanup scan"

  foreach ($thumbRel in @("Android\.Trash", "DCIM\.thumbnails", "Pictures\.thumbnails", "Movies\.thumbnails", "Music\.thumbnails")) {
    $full = Join-Path $dev.FullName $thumbRel
    if (-not (Test-Path -LiteralPath $full)) { continue }
    $sum = Get-FolderBytes $full
    if ($sum -lt ($MinSizeMB * 1MB) -and -not ($Fast -and $Execute)) { continue }
    if (-not $targetClasses.Contains("descartavel")) { continue }
    $rel = $thumbRel.Replace("\", "/")
    $candidates.Add([PSCustomObject]@{
        Device = $dev.Name; Path = $rel; Full = $full; Class = "descartavel"; Bytes = $sum
        SizeMB = [math]::Round($sum / 1MB, 1)
      }) | Out-Null
  }

  $android = Join-Path $dev.FullName "Android"
  if (Test-Path -LiteralPath $android) {
    foreach ($sub in @("data", "obb", "media")) {
      $base = Join-Path $android $sub
      if (-not (Test-Path -LiteralPath $base)) { continue }
      $pkgs = @(Get-ChildItem -LiteralPath $base -Directory -Force -EA SilentlyContinue)
      $pkgIdx = 0
      foreach ($pkgDir in $pkgs) {
        $pkgIdx++
        $pkg = $pkgDir.Name
        if (($pkgIdx % 20) -eq 0) {
          Write-Heartbeat -Activity "Cleanup scan" -Status ("[{0}/{1}] {2}/Android/{3}/{4}" -f $devIdx, $devices.Count, $dev.Name, $sub, $pkg) -PercentComplete ([int]((($devIdx - 1) * 100.0 + ($pkgIdx * 100.0 / [math]::Max(1, $pkgs.Count))) / $devices.Count))
        }

        if ($pkg -eq "org.telegram.messenger" -and $sub -eq "data") {
          $cache = Join-Path $pkgDir.FullName "cache"
          if (Test-Path -LiteralPath $cache) {
            $sum = Get-FolderBytes $cache
            if (($sum -ge ($MinSizeMB * 1MB) -or ($Fast -and $Execute)) -and $targetClasses.Contains("descartavel")) {
              $candidates.Add([PSCustomObject]@{
                  Device = $dev.Name; Path = "Android/data/$pkg/cache"; Full = $cache
                  Class = "descartavel"; Bytes = $sum; SizeMB = [math]::Round($sum / 1MB, 1)
                }) | Out-Null
            }
          }
          continue
        }

        if ($sub -eq "data") {
          $cache = Join-Path $pkgDir.FullName "cache"
          if (Test-Path -LiteralPath $cache) {
            $clsPkg = Get-AndroidPathClass -Rules $rules -RelPath "Android/data/$pkg" -PackageName $pkg
            $force = $forcePackages.Contains($pkg)
            $whole = $force -or $targetClasses.Contains($clsPkg)
            if (-not $whole -and $targetClasses.Contains("descartavel")) {
              $sum = Get-FolderBytes $cache
              if ($sum -ge ($MinSizeMB * 1MB) -or ($Fast -and $Execute)) {
                $candidates.Add([PSCustomObject]@{
                    Device = $dev.Name; Path = "Android/data/$pkg/cache"; Full = $cache
                    Class = "descartavel"; Bytes = $sum; SizeMB = [math]::Round($sum / 1MB, 1)
                  }) | Out-Null
              }
            }
          }
        }

        $rel = "Android/$sub/$pkg"
        $cls = Get-AndroidPathClass -Rules $rules -RelPath $rel -PackageName $pkg
        $force = $forcePackages.Contains($pkg)
        if (-not $force -and -not $targetClasses.Contains($cls)) { continue }
        if (($cls -eq "importante" -or $cls -eq "critico") -and -not $force) { continue }

        $sum = Get-FolderBytes $pkgDir.FullName
        if ($sum -lt ($MinSizeMB * 1MB) -and -not ($Fast -and $Execute)) { continue }

        $candidates.Add([PSCustomObject]@{
            Device = $dev.Name; Path = $rel; Full = $pkgDir.FullName
            Class = $(if ($force -and $cls -notin @("descartavel","rebaixavel")) { "force" } else { $cls })
            Bytes = $sum; SizeMB = [math]::Round($sum / 1MB, 1)
          }) | Out-Null
      }
    }
  }

  $dbDir = Join-Path $dev.FullName "Android\media\com.whatsapp\WhatsApp\Databases"
  if (Test-Path -LiteralPath $dbDir) {
    Get-ChildItem -LiteralPath $dbDir -File -Force -EA SilentlyContinue |
      Where-Object { $_.Name -ne $KeepDbName } |
      ForEach-Object {
        $waDbDeletes.Add([PSCustomObject]@{
            Device = $dev.Name; Path = "Android/media/com.whatsapp/WhatsApp/Databases/$($_.Name)"
            Full = $_.FullName; Class = "wa-db-extra"; Bytes = [int64]$_.Length
            SizeMB = [math]::Round($_.Length / 1MB, 1)
          }) | Out-Null
      }
  }
}

Write-StepDone -Activity "Cleanup scan"

$sortedCand = @($candidates | Sort-Object Device, Path)
$final = [System.Collections.Generic.List[object]]::new()
foreach ($c in ($sortedCand | Sort-Object Device, @{ Expression = { $_.Path.Length } }, Path)) {
  $isChild = $false
  foreach ($p in $final) {
    if ($c.Device -eq $p.Device -and ($c.Path -eq $p.Path -or $c.Path.StartsWith("$($p.Path)/", [StringComparison]::OrdinalIgnoreCase))) {
      $isChild = $true
      break
    }
  }
  if (-not $isChild) { $final.Add($c) | Out-Null }
}
foreach ($w in $waDbDeletes) { $final.Add($w) | Out-Null }

$totalBytes = [int64]0
foreach ($c in $final) { $totalBytes += $c.Bytes }

Write-Phase ("Candidatos: {0} itens (~{1:N2} GB)" -f $final.Count, ($totalBytes / 1GB))
$final | Sort-Object SizeMB -Descending | Select-Object -First 40 Device, Class, SizeMB, Path | Format-Table -AutoSize
if ($final.Count -gt 40) { Write-Host ("  ... e mais {0} itens" -f ($final.Count - 40)) }

$deleted = [System.Collections.Generic.List[object]]::new()
$errors = [System.Collections.Generic.List[object]]::new()
$freeBefore = $null
try {
  $qual = Split-Path -Qualifier $Root
  $vol = Get-Volume -DriveLetter $qual.TrimEnd(':') -EA SilentlyContinue
  if ($vol) { $freeBefore = [int64]$vol.SizeRemaining }
} catch { }

if (-not $Execute) {
  Write-Host "`nDryRun: nada foi apagado. Para apagar:" -ForegroundColor Yellow
  $devArg = if ($Device) { " -DeviceName `"$Device`"" } else { "" }
  $reb = if ($IncludeRebaixavel) { " -IncludeRebaixavel" } else { "" }
  $rootArg = if ($Root -ne "E:\Samsung") { " -BackupRoot `"$Root`"" } else { "" }
  Write-Host ("  .\Backup-Android.ps1 Cleanup{0}{1}{2} -Execute -Fast" -f $rootArg, $devArg, $reb) -ForegroundColor Cyan
}
elseif ($final.Count -eq 0) {
  Write-Host "Nada a apagar." -ForegroundColor Green
}
else {
  Write-Phase ("Apagando {0} itens..." -f $final.Count)
  $i = 0
  $delSw = [Diagnostics.Stopwatch]::StartNew()
  foreach ($c in $final) {
    $i++
    Write-Step -Index $i -Total $final.Count -Message ("del {0}\{1}" -f $c.Device, $c.Path) -Activity "Cleanup delete" -Stopwatch $delSw
    try {
      $ok = $true
      if (Test-Path -LiteralPath $c.Full) {
        $item = Get-Item -LiteralPath $c.Full -Force
        if ($item.PSIsContainer) { $ok = Remove-TreeFast $c.Full }
        else { Remove-Item -LiteralPath $c.Full -Force -EA Stop }
      }
      if (-not $ok) { throw "pasta ainda existe apos rd/Remove-Item" }
      $deleted.Add([PSCustomObject]@{
          Device = $c.Device; Path = $c.Path; Class = $c.Class; Bytes = $c.Bytes
        }) | Out-Null
      Write-Host ("  OK  {0,8:N1} MB  {1}" -f $c.SizeMB, $c.Path) -ForegroundColor Green
    }
    catch {
      $errors.Add([PSCustomObject]@{ Device = $c.Device; Path = $c.Path; Error = "$_" }) | Out-Null
      Write-Host ("  ERRO {0}: {1}" -f $c.Path, $_) -ForegroundColor Red
    }
  }
  Write-StepDone -Activity "Cleanup delete"
}

$freeAfter = $null
$freedByVolume = $null
try {
  $qual = Split-Path -Qualifier $Root
  $vol = Get-Volume -DriveLetter $qual.TrimEnd(':') -EA SilentlyContinue
  if ($vol) {
    $freeAfter = [int64]$vol.SizeRemaining
    if ($null -ne $freeBefore) { $freedByVolume = $freeAfter - $freeBefore }
  }
} catch { }

if (-not $OutReport) {
  $stamp = Get-Date -Format "yyyy-MM-dd-HHmmss"
  $suffix = if ($Device) { "-$Device" } else { "" }
  $OutReport = Join-Path $reportsDir ("cleanup{0}-{1}.json" -f $suffix, $stamp)
}

$freed = [int64]0
foreach ($d in $deleted) { $freed += $d.Bytes }

[PSCustomObject]@{
  timestamp         = (Get-Date).ToString("o")
  root              = $Root
  rulesPath         = $rulesPath
  rulesVersion      = $rules.version
  execute           = [bool]$Execute
  fast              = [bool]$Fast
  includeRebaixavel = [bool]$IncludeRebaixavel
  minSizeMB         = $MinSizeMB
  deviceFilter      = $Device
  candidateCount    = $final.Count
  candidateBytes    = $totalBytes
  deleted           = @($deleted)
  deletedBytes      = $freed
  freedByVolume     = $freedByVolume
  freeBefore        = $freeBefore
  freeAfter         = $freeAfter
  errors            = @($errors)
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $OutReport -Encoding UTF8

Write-Host "`nRelatorio: $OutReport"
if ($Execute) {
  Write-Host ("Apagado: {0} itens (estimado ~{1:N2} GB)" -f $deleted.Count, ($freed / 1GB)) -ForegroundColor Green
  if ($null -ne $freedByVolume) {
    Write-Host ("Espaco livre no volume: +{0:N2} GB (agora {1:N1} GB livres)" -f ($freedByVolume / 1GB), ($freeAfter / 1GB)) -ForegroundColor Green
  }
  if ($errors.Count -gt 0) {
    Write-Host ("Erros: {0}" -f $errors.Count) -ForegroundColor Red
  }
}

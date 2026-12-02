<#
.SYNOPSIS
  Classifica pastas Android de um (ou todos) dispositivos segundo backup-rules.json.

.DESCRIPTION
  Apenas relatorio — nao apaga nada. Use Cleanup para aplicar a politica.

.EXAMPLE
  .\lib\Classify-AndroidBackup.ps1 -Device "Galaxy S23 FE SM-S711B DS"
  .\lib\Classify-AndroidBackup.ps1 -MinSizeMB 5
#>
[CmdletBinding()]
param(
  [string]$Root = "E:\Samsung",
  [string]$Device,
  [int]$MinSizeMB = 1,
  [string]$OutReport
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot "Backup-Rules.ps1")
. (Join-Path $PSScriptRoot "Progress.ps1")

$rulesPath = Join-Path $Root "backup-rules.json"
$rules = Import-AndroidBackupRules -RulesPath $rulesPath
$reportsDir = Join-Path $Root "backup-reports"
New-Item -ItemType Directory -Force -Path $reportsDir | Out-Null

$skipDirNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
@("backup-reports", "tools", "lib", "legacy", ".git") | ForEach-Object { [void]$skipDirNames.Add($_) }

# Nota: `if` como expressao desembrulha arrays de 1 item — forcar @() por fora.
$devices = @(
  if ($Device) {
    Get-Item -LiteralPath (Join-Path $Root $Device)
  }
  else {
    Get-ChildItem -LiteralPath $Root -Directory -Force -EA SilentlyContinue | Where-Object {
      -not $skipDirNames.Contains($_.Name) -and
      $_.Name -notlike "backup-*" -and
      $_.Name -notmatch '\.(ps1|json)$'
    }
  }
)

if (@($devices).Count -eq 0) {
  throw "Nenhum dispositivo encontrado em $Root"
}

Write-Host "Classificando $($devices.Count) dispositivo(s) (min ${MinSizeMB} MB)..." -ForegroundColor Cyan
$rows = [System.Collections.Generic.List[object]]::new()
$devIdx = 0

function Get-FolderBytes([string]$Path) {
  $measured = Get-ChildItem -LiteralPath $Path -Recurse -File -Force -EA SilentlyContinue | Measure-Object -Property Length -Sum
  if ($null -eq $measured -or $null -eq $measured.PSObject.Properties['Sum'] -or $null -eq $measured.Sum) {
    return [int64]0
  }
  return [int64]$measured.Sum
}

function Add-ClassRow {
  param(
    [string]$DeviceName,
    [string]$RelPath,
    [string]$Class,
    [double]$SizeMB
  )
  $behavior = if ($rules.classes.$Class) { [string]$rules.classes.$Class.behavior } else { "manual_review" }
  $rows.Add([PSCustomObject]@{
      Device = $DeviceName
      Path   = $RelPath
      Class  = $Class
      SizeMB = $SizeMB
      Policy = $behavior
    }) | Out-Null
}

foreach ($dev in $devices) {
  $devIdx++
  Write-Step -Index $devIdx -Total $devices.Count -Message ("device {0}" -f $dev.Name) -Activity "Classify"
  $android = Join-Path $dev.FullName "Android"
  if (-not (Test-Path -LiteralPath $android)) {
    Write-Host ("  (sem pasta Android)") -ForegroundColor DarkGray
    continue
  }

  $trash = Join-Path $android ".Trash"
  if (Test-Path -LiteralPath $trash) {
    Write-Host ("  scanning Android/.Trash ...") -ForegroundColor DarkGray
    $sum = Get-FolderBytes $trash
    if ($sum -ge ($MinSizeMB * 1MB)) {
      $cls = Get-AndroidPathClass -Rules $rules -RelPath "Android/.Trash"
      Add-ClassRow -DeviceName $dev.Name -RelPath "Android/.Trash" -Class $cls -SizeMB ([math]::Round($sum / 1MB, 1))
    }
  }

  foreach ($sub in @("data", "obb", "media")) {
    $base = Join-Path $android $sub
    if (-not (Test-Path -LiteralPath $base)) { continue }
    $pkgs = @(Get-ChildItem -LiteralPath $base -Directory -Force -EA SilentlyContinue)
    $pkgIdx = 0
    foreach ($pkgDir in $pkgs) {
      $pkgIdx++
      $pkg = $pkgDir.Name
      Write-Heartbeat -Activity "Classify" -Status ("[{0}/{1}] {2}/Android/{3}/{4}" -f $devIdx, $devices.Count, $dev.Name, $sub, $pkg) -PercentComplete ([int]((($devIdx - 1) * 100.0 + ($pkgIdx * 100.0 / [math]::Max(1, $pkgs.Count))) / $devices.Count))

      $sum = Get-FolderBytes $pkgDir.FullName
      if ($sum -lt ($MinSizeMB * 1MB)) { continue }

      if ($pkg -eq "org.telegram.messenger" -and $sub -eq "data") {
        foreach ($part in @("cache", "files")) {
          $pp = Join-Path $pkgDir.FullName $part
          if (-not (Test-Path -LiteralPath $pp)) { continue }
          $ps = Get-FolderBytes $pp
          if ($ps -lt ($MinSizeMB * 1MB)) { continue }
          $rel = "Android/data/$pkg/$part"
          $cls = Get-AndroidPathClass -Rules $rules -RelPath $rel -PackageName $pkg
          Add-ClassRow -DeviceName $dev.Name -RelPath $rel -Class $cls -SizeMB ([math]::Round($ps / 1MB, 1))
        }
        continue
      }

      $rel = "Android/$sub/$pkg"
      $cls = Get-AndroidPathClass -Rules $rules -RelPath $rel -PackageName $pkg
      Add-ClassRow -DeviceName $dev.Name -RelPath $rel -Class $cls -SizeMB ([math]::Round($sum / 1MB, 1))
    }
  }
}

Write-StepDone -Activity "Classify"

$sorted = @($rows | Sort-Object Class, SizeMB -Descending)
if ($sorted.Count -eq 0) {
  Write-Host "Nenhuma pasta acima de $MinSizeMB MB." -ForegroundColor Yellow
}
else {
  $sorted | Format-Table -AutoSize
}

Write-Host ""
Write-Host "Totais por classe:"
$sorted | Group-Object Class | ForEach-Object {
  $mb = ($_.Group | Measure-Object SizeMB -Sum).Sum
  "  {0,-12} {1,8:N1} MB  ({2} pastas)" -f $_.Name, $mb, $_.Count
}

if (-not $OutReport) {
  $stamp = Get-Date -Format "yyyy-MM-dd-HHmmss"
  $suffix = if ($Device) { "-$Device" } else { "" }
  $OutReport = Join-Path $reportsDir ("classify{0}-{1}.json" -f $suffix, $stamp)
}

New-Item -ItemType Directory -Force -Path (Split-Path $OutReport -Parent) | Out-Null
[PSCustomObject]@{
  timestamp    = (Get-Date).ToString("o")
  rulesVersion = $rules.version
  minSizeMB    = $MinSizeMB
  deviceFilter = $Device
  rows         = $sorted
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $OutReport -Encoding UTF8

Write-Host "`nRelatorio: $OutReport"

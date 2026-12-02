# LEGADO — preferivel: .\Backup-Android.ps1 Classify -DeviceName "..."
<#
.SYNOPSIS
  Classifica pastas Android de um (ou todos) dispositivos segundo backup-rules.json.
.DESCRIPTION
  Modo padrao: dry-run / relatorio. Nao apaga nada.
.EXAMPLE
  .\Classify-AndroidBackup.ps1
  .\Classify-AndroidBackup.ps1 -Device "Galaxy S23 FE SM-S711B DS"
  .\Classify-AndroidBackup.ps1 -MinSizeMB 5
#>
[CmdletBinding()]
param(
  [string]$Root = "E:\Samsung",
  [string]$Device,
  [int]$MinSizeMB = 1,
  [string]$OutReport
)

$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
. (Join-Path $here "Backup-Rules.ps1")

$rulesPath = Join-Path $Root "backup-rules.json"
$rules = Import-AndroidBackupRules -RulesPath $rulesPath

$devices = if ($Device) {
  @(Get-Item -LiteralPath (Join-Path $Root $Device))
}
else {
  @(Get-ChildItem -LiteralPath $Root -Directory | Where-Object {
      $_.Name -notlike "backup-*" -and $_.Name -notmatch '\.(ps1|json)$'
    })
}

$rows = [System.Collections.Generic.List[object]]::new()

foreach ($dev in $devices) {
  $android = Join-Path $dev.FullName "Android"
  if (-not (Test-Path -LiteralPath $android)) { continue }

  $trash = Join-Path $android ".Trash"
  if (Test-Path -LiteralPath $trash) {
    $sum = (Get-ChildItem -LiteralPath $trash -Recurse -File -Force -EA SilentlyContinue | Measure-Object Length -Sum).Sum
    if ($sum -ge ($MinSizeMB * 1MB)) {
      $cls = Get-AndroidPathClass -Rules $rules -RelPath "Android/.Trash"
      $rows.Add([PSCustomObject]@{
          Device = $dev.Name
          Path   = "Android/.Trash"
          Class  = $cls
          SizeMB = [math]::Round($sum / 1MB, 1)
          Policy = $rules.classes.$cls.behavior
        }) | Out-Null
    }
  }

  foreach ($sub in @("data", "obb", "media")) {
    $base = Join-Path $android $sub
    if (-not (Test-Path -LiteralPath $base)) { continue }
    Get-ChildItem -LiteralPath $base -Directory -Force -EA SilentlyContinue | ForEach-Object {
      $pkg = $_.Name
      $sum = (Get-ChildItem -LiteralPath $_.FullName -Recurse -File -Force -EA SilentlyContinue | Measure-Object Length -Sum).Sum
      if (-not $sum -or $sum -lt ($MinSizeMB * 1MB)) { return }

      if ($pkg -eq "org.telegram.messenger" -and $sub -eq "data") {
        foreach ($part in @("cache", "files")) {
          $pp = Join-Path $_.FullName $part
          if (-not (Test-Path $pp)) { continue }
          $ps = (Get-ChildItem -LiteralPath $pp -Recurse -File -Force -EA SilentlyContinue | Measure-Object Length -Sum).Sum
          if (-not $ps -or $ps -lt ($MinSizeMB * 1MB)) { continue }
          $rel = "Android/data/$pkg/$part"
          $cls = Get-AndroidPathClass -Rules $rules -RelPath $rel -PackageName $pkg
          $behavior = if ($rules.classes.$cls) { $rules.classes.$cls.behavior } else { "manual_review" }
          $rows.Add([PSCustomObject]@{
              Device = $dev.Name; Path = $rel; Class = $cls
              SizeMB = [math]::Round($ps / 1MB, 1); Policy = $behavior
            }) | Out-Null
        }
        return
      }

      $rel = "Android/$sub/$pkg"
      $cls = Get-AndroidPathClass -Rules $rules -RelPath $rel -PackageName $pkg
      $behavior = if ($rules.classes.$cls) { $rules.classes.$cls.behavior } else { "manual_review" }
      $rows.Add([PSCustomObject]@{
          Device = $dev.Name; Path = $rel; Class = $cls
          SizeMB = [math]::Round($sum / 1MB, 1); Policy = $behavior
        }) | Out-Null
    }
  }
}

$sorted = $rows | Sort-Object Class, SizeMB -Descending
$sorted | Format-Table -AutoSize

Write-Host ""
Write-Host "Totais por classe:"
$sorted | Group-Object Class | ForEach-Object {
  $mb = ($_.Group | Measure-Object SizeMB -Sum).Sum
  "  {0,-12} {1,8:N1} MB  ({2} pastas)" -f $_.Name, $mb, $_.Count
}

if (-not $OutReport) {
  $stamp = Get-Date -Format "yyyy-MM-dd-HHmmss"
  $OutReport = Join-Path $Root "backup-reports\classify-$stamp.json"
}

[PSCustomObject]@{
  timestamp    = (Get-Date).ToString("o")
  rulesVersion = $rules.version
  minSizeMB    = $MinSizeMB
  deviceFilter = $Device
  rows         = $sorted
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $OutReport -Encoding UTF8

Write-Host "`nRelatorio: $OutReport"

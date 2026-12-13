<#
.SYNOPSIS
  Sincroniza conteudo importante/critico entre dois HDs de backup (ex.: E:\Samsung -> F:\Samsung).

.DESCRIPTION
  Usa robocopy /E /XO (copia o que falta ou e mais novo). NAO espelha (/MIR) — nada e apagado no destino.
  Copia so pastas de usuario e midia (DCIM, WhatsApp, Telegram files, etc.).
  Nao copia OBB, caches, Trash nem pacotes rebaixaveis de Android/data.
  Com -OnlyExistingDest, so sincroniza aparelhos cuja pasta ja existe no destino
  (nao cria pastas novas, ex.: S23 FE se ainda nao estiver em F:\Samsung).

.EXAMPLE
  .\lib\Sync-AndroidBackup.ps1 -SourceRoot "E:\Samsung" -DestRoot "F:\Samsung" -DryRun
  .\lib\Sync-AndroidBackup.ps1 -SourceRoot "E:\Samsung" -DestRoot "F:\Samsung"
  .\lib\Sync-AndroidBackup.ps1 -SourceRoot "E:\Samsung" -DestRoot "F:\Samsung" -OnlyExistingDest
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$SourceRoot,
  [Parameter(Mandatory)][string]$DestRoot,
  [string]$Device,
  [switch]$DryRun,
  [switch]$OnlyExistingDest,
  [string]$OutReport
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot "Backup-Rules.ps1")
. (Join-Path $PSScriptRoot "Progress.ps1")

if (-not (Test-Path -LiteralPath $SourceRoot)) { throw "SourceRoot inexistente: $SourceRoot" }
if (-not (Test-Path -LiteralPath $DestRoot)) {
  New-Item -ItemType Directory -Force -Path $DestRoot | Out-Null
}

$aliases = @{
  "Galaxy S20+ SM-G985F (Helen)" = @("Galaxy S20+ SM-G985F")
  "Galaxy S20+ SM-G985F"         = @("Galaxy S20+ SM-G985F (Helen)")
  "Galaxy S23 FE SM-S711B DS"    = @("Galaxy S23 FE")
  "Galaxy S23 FE"                = @("Galaxy S23 FE SM-S711B DS")
}

$skipDirNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
@("backup-reports", "tools", "lib", "legacy", ".git") | ForEach-Object { [void]$skipDirNames.Add($_) }

$topLevelCopy = @(
  "DCIM", "Documents", "Pictures", "Recordings", "Music", "Movies", "Download",
  "Books", "Audiobooks", "Alarms", "Notifications", "Ringtones", "Podcasts", "WhatsApp"
)

# Relativos sob o device root
$androidCopy = @(
  "Android\media",
  "Android\data\org.telegram.messenger\files",
  "Android\data\com.whatsapp"
)

function Resolve-DestDeviceFolder {
  param([string]$SourceName)
  $exact = Join-Path $DestRoot $SourceName
  if (Test-Path -LiteralPath $exact) { return $exact }
  if ($aliases.ContainsKey($SourceName)) {
    foreach ($a in $aliases[$SourceName]) {
      $p = Join-Path $DestRoot $a
      if (Test-Path -LiteralPath $p) { return $p }
    }
    # prefer canonical source name on dest
  }
  return $exact
}

function Test-DestDeviceExists {
  param([string]$SourceName)
  $resolved = Resolve-DestDeviceFolder -SourceName $SourceName
  return (Test-Path -LiteralPath $resolved)
}

# Outer @() is required: PowerShell unwraps single-element arrays returned from if/else
$devices = @(
  if ($Device) {
    Get-Item -LiteralPath (Join-Path $SourceRoot $Device)
  }
  else {
    Get-ChildItem -LiteralPath $SourceRoot -Directory -Force -EA SilentlyContinue | Where-Object {
      -not $skipDirNames.Contains($_.Name) -and
      $_.Name -notlike "backup-*" -and
      $_.Name -notmatch '\.(ps1|json)$'
    }
  }
)

if ($OnlyExistingDest) {
  $before = $devices.Count
  $devices = @($devices | Where-Object { Test-DestDeviceExists -SourceName $_.Name })
  $skipped = $before - $devices.Count
  if ($skipped -gt 0) {
    Write-Host ("OnlyExistingDest: pulando {0} aparelho(s) sem pasta no destino" -f $skipped) -ForegroundColor Yellow
  }
}

Write-Host ("Sync — {0}" -f $(if ($DryRun) { "DryRun" } else { "EXECUTE" })) -ForegroundColor Cyan
Write-Host ("De:  {0}" -f $SourceRoot)
Write-Host ("Para:{0}" -f $DestRoot)
if ($OnlyExistingDest) { Write-Host "Modo: so aparelhos ja existentes no destino" -ForegroundColor Cyan }
Write-Host ("Dispositivos fonte: {0}" -f $devices.Count)

$results = [System.Collections.Generic.List[object]]::new()
$devIdx = 0

foreach ($dev in $devices) {
  $devIdx++
  $destDev = Resolve-DestDeviceFolder -SourceName $dev.Name
  Write-Step -Index $devIdx -Total $devices.Count -Message ("{0} -> {1}" -f $dev.Name, (Split-Path $destDev -Leaf)) -Activity "Sync devices"

  if (-not (Test-Path -LiteralPath $destDev)) {
    if ($OnlyExistingDest) {
      Write-Host ("  pulando (pasta destino inexistente): {0}" -f $destDev) -ForegroundColor Yellow
      continue
    }
    if ($DryRun) {
      Write-Host ("  [DryRun] criaria pasta destino: {0}" -f $destDev) -ForegroundColor Yellow
    }
    else {
      New-Item -ItemType Directory -Force -Path $destDev | Out-Null
    }
  }

  $jobs = [System.Collections.Generic.List[object]]::new()

  foreach ($top in $topLevelCopy) {
    $src = Join-Path $dev.FullName $top
    if (-not (Test-Path -LiteralPath $src)) { continue }
    $jobs.Add([PSCustomObject]@{ Rel = $top; Src = $src; Dst = (Join-Path $destDev $top) }) | Out-Null
  }

  foreach ($rel in $androidCopy) {
    $src = Join-Path $dev.FullName $rel
    if (-not (Test-Path -LiteralPath $src)) { continue }
    $jobs.Add([PSCustomObject]@{ Rel = $rel; Src = $src; Dst = (Join-Path $destDev $rel) }) | Out-Null
  }

  # Outros top-level desconhecidos: copiar (politica importante), exceto Android/tools-ish
  Get-ChildItem -LiteralPath $dev.FullName -Directory -Force -EA SilentlyContinue | ForEach-Object {
    if ($_.Name -eq "Android") { return }
    if ($topLevelCopy -contains $_.Name) { return }
    if ($_.Name -match '^\.') { return }
    $jobs.Add([PSCustomObject]@{ Rel = $_.Name; Src = $_.FullName; Dst = (Join-Path $destDev $_.Name) }) | Out-Null
  }

  Write-Host ("  Pastas neste dispositivo: {0}" -f $jobs.Count) -ForegroundColor DarkGray
  $j = 0
  $jobSw = [Diagnostics.Stopwatch]::StartNew()
  foreach ($job in $jobs) {
    $j++
    Write-Step -Index $j -Total $jobs.Count -Message ("{0}\{1}" -f $dev.Name, $job.Rel) -Activity "Sync" -Stopwatch $jobSw

    $dstParent = Split-Path -Parent $job.Dst
    if (-not $DryRun -and -not (Test-Path -LiteralPath $dstParent)) {
      New-Item -ItemType Directory -Force -Path $dstParent | Out-Null
    }

    # /XO = exclui se destino e mais novo ou mesma data; sem /MIR
    # /XD = nao entra em lixo regeneravel
    # Sem /NFL /NP: log com nomes + % para o heartbeat (Invoke-RobocopyWithProgress usa /LOG)
    $robArgs = @(
      $job.Src, $job.Dst, "/E", "/XO", "/FFT", "/R:1", "/W:1", "/BYTES", "/NDL", "/NJH", "/NJS",
      "/XD", ".Trash", ".thumbnails", "cache", "lost+found", "code_cache"
    )
    if ($DryRun) { $robArgs += "/L" }

    $label = ("{0}\{1}" -f $dev.Name, $job.Rel)
    $expectFiles = $null
    $expectBytes = $null
    if (-not $DryRun) {
      $plan = Get-RobocopyCopyPlan -ArgumentList $robArgs -Activity "Sync" -Label $label
      if ($plan.FilesToCopy -gt 0 -or $plan.BytesToCopy -gt 0) {
        $expectFiles = [int]$plan.FilesToCopy
        $expectBytes = [int64]$plan.BytesToCopy
        Write-Host ("  plano {0}: {1} arq, {2}" -f $job.Rel, $expectFiles, (Format-Bytes $expectBytes)) -ForegroundColor DarkGray
      }
      else {
        Write-Host ("  plano {0}: nada a copiar" -f $job.Rel) -ForegroundColor DarkGray
      }
    }

    $itemSw = [Diagnostics.Stopwatch]::StartNew()
    $robResult = Invoke-RobocopyWithProgress -ArgumentList $robArgs -Activity "Sync" `
      -Label $label -IntervalSec 5 -ExpectedFiles $expectFiles -ExpectedBytes $expectBytes `
      -DestPath $job.Dst
    $code = [int]$robResult.ExitCode
    $output = $robResult.Output
    # robocopy bits: 1=copied, 2=extras on dest, 4=mismatch, 8+=error
    # Bit 2 sozinho = F: tem arquivos a mais (ok; nao usamos /MIR)
    $ok = ($code -lt 8)
    $copied = ($code -band 1) -ne 0 -or ($code -band 4) -ne 0
    $extrasOnly = $ok -and -not $copied -and (($code -band 2) -ne 0)
    # Checagem rapida: destino existe (sem re-hash da arvore)
    if ($ok -and -not (Test-Path -LiteralPath $job.Dst)) {
      $ok = $false
      $copied = $false
      $extrasOnly = $false
    }

    $results.Add([PSCustomObject]@{
        Device     = $dev.Name
        DestDevice = Split-Path $destDev -Leaf
        Rel        = $job.Rel
        Robocopy   = $code
        Ok         = $ok
        HadChanges = $copied
        ExtrasOnDest = $extrasOnly
        DryRun     = [bool]$DryRun
      }) | Out-Null

    $flag = if (-not $ok) { "ERR" } elseif ($copied) { "UPD" } elseif ($extrasOnly) { "EXT" } else { "OK " }
    $color = if (-not $ok) { "Red" } elseif ($copied) { "Green" } else { "DarkGray" }
    $xfer = ""
    if ($robResult.FilesSeen -gt 0 -or $robResult.BytesSeen -gt 0) {
      $xfer = (" | {0} arq, {1}" -f $robResult.FilesSeen, (Format-Bytes ([int64]$robResult.BytesSeen)))
    }
    Write-Host ("  {0} rc={1}  {2}  ({3}{4})" -f $flag, $code, $job.Rel, (Format-Elapsed $itemSw.Elapsed), $xfer) -ForegroundColor $color
  }
}

Write-StepDone -Activity "Sync devices"

$reportsDir = Join-Path $SourceRoot "backup-reports"
if (-not (Test-Path -LiteralPath $reportsDir)) {
  $reportsDir = Join-Path "E:\Samsung" "backup-reports"
  New-Item -ItemType Directory -Force -Path $reportsDir | Out-Null
}
if (-not $OutReport) {
  $stamp = Get-Date -Format "yyyy-MM-dd-HHmmss"
  $OutReport = Join-Path $reportsDir ("sync-{0}.json" -f $stamp)
}

$changed = @($results | Where-Object { $_.HadChanges })
$failed = @($results | Where-Object { -not $_.Ok })

[PSCustomObject]@{
  timestamp  = (Get-Date).ToString("o")
  sourceRoot = $SourceRoot
  destRoot   = $DestRoot
  dryRun     = [bool]$DryRun
  deviceFilter = $Device
  jobs       = @($results)
  changedCount = $changed.Count
  failedCount  = $failed.Count
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $OutReport -Encoding UTF8

Write-Host ""
Write-Host ("Relatorio: {0}" -f $OutReport)
Write-Host ("Pastas com mudanca: {0}  |  erros: {1}" -f $changed.Count, $failed.Count) -ForegroundColor $(if ($failed.Count) { "Yellow" } else { "Green" })
if ($DryRun) {
  Write-Host "DryRun: nada foi gravado. Rode sem -DryRun para sincronizar." -ForegroundColor Yellow
}

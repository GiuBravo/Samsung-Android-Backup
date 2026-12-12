<#
.SYNOPSIS
  Copia backup inteligente de qualquer dispositivo Android segundo backup-rules.json.

.DESCRIPTION
  Funciona com qualquer aparelho: informe a raiz do armazenamento (fonte) e um nome
  amigavel do dispositivo. Aplica a politica compartilhada em backup-rules.json.

  - descartavel  -> nunca copia
  - rebaixavel   -> nao copia (use -IncludeRebaixavel para forcar)
  - importante   -> copia sempre
  - critico      -> copia sempre; nao espelha/apaga no destino; opcional snapshot em _history
  - verificar    -> nao copia por padrao (use -IncludeVerificar ou -PromptVerificar)

  A fonte deve ser um caminho do Windows (letra de unidade, pasta exportada, etc.).
  MTP puro do Explorer nem sempre e acessivel via PowerShell; nesse caso copie para
  uma pasta temporaria ou use driver que monte como unidade.

.EXAMPLE
  # Preferivel via entrypoint:
  # .\Backup-Android.ps1 Backup -Transport Disk -Source "F:\" -DeviceName "Galaxy S24" -DryRun
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
  [Parameter(Mandatory = $true)]
  [string]$Source,

  [Parameter(Mandatory = $true)]
  [string]$DeviceName,

  [string]$BackupRoot = "E:\Samsung",

  [string]$RulesPath,

  [switch]$DryRun,

  [switch]$IncludeRebaixavel,

  [switch]$IncludeVerificar,

  [switch]$PromptVerificar,

  [switch]$SnapshotCritical,

  [switch]$ListOnly,

  [int]$RobocopyRetries = 2,

  [int]$RobocopyWaitSec = 3
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot "Backup-Rules.ps1")
. (Join-Path $PSScriptRoot "Progress.ps1")

if (-not $RulesPath) { $RulesPath = Join-Path $BackupRoot "backup-rules.json" }
$rules = Import-AndroidBackupRules -RulesPath $RulesPath

$Source = (Resolve-Path -LiteralPath $Source).Path
if (-not (Test-AndroidStorageRoot -Path $Source)) {
  Write-Warning "A fonte nao parece raiz tipica de armazenamento Android (DCIM/Android/Download...). Continuando mesmo assim."
}

$safeName = New-SafeDeviceFolderName -Name $DeviceName
$destRoot = Join-Path $BackupRoot $safeName
$reportsDir = Join-Path $BackupRoot "backup-reports"
New-Item -ItemType Directory -Force -Path $reportsDir | Out-Null
if (-not $DryRun -and -not $ListOnly) {
  New-Item -ItemType Directory -Force -Path $destRoot | Out-Null
}

$stamp = Get-Date -Format "yyyy-MM-dd-HHmmss"
$historyRoot = Join-Path $destRoot "_history\$((Get-Date).ToString('yyyy-MM-dd'))"
$logEntries = [System.Collections.Generic.List[object]]::new()
$stats = [ordered]@{
  copiedBytes   = [int64]0
  skippedBytes  = [int64]0
  copiedFolders = 0
  skippedFolders = 0
  reviewFolders = 0
}

function Add-Log {
  param(
    [string]$RelPath,
    [string]$Class,
    [string]$Action,
    [int64]$Bytes = 0,
    [string]$Reason = "",
    [string]$Detail = ""
  )
  $logEntries.Add([PSCustomObject]@{
      timestamp = (Get-Date).ToString("o")
      device    = $safeName
      path      = $RelPath
      class     = $Class
      action    = $Action
      bytes     = $Bytes
      reason    = $Reason
      detail    = $Detail
    }) | Out-Null
}

function Get-DirBytes([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return [int64]0 }
  $sum = (Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue |
    Measure-Object -Property Length -Sum).Sum
  if ($null -eq $sum) { return [int64]0 }
  return [int64]$sum
}

function Invoke-RoboCopySafe {
  param(
    [string]$From,
    [string]$To,
    [switch]$Critical
  )
  New-Item -ItemType Directory -Force -Path $To | Out-Null
  # /E subdirs including empty; /XO skip older; /NFL /NDL quieter; never /MIR (would delete history)
  $args = @(
    $From, $To, "/E", "/XO", "/COPY:DAT", "/DCOPY:DAT",
    "/R:$RobocopyRetries", "/W:$RobocopyWaitSec",
    "/NFL", "/NDL", "/NJH", "/NJS", "/NP"
  )
  if ($Critical) {
    # Keep newer AND older extras on destination (still skip older source overwrites via /XO)
  }
  & robocopy @args | Out-Null
  $code = $LASTEXITCODE
  # robocopy 0-7 = success-ish; >=8 error
  if ($code -ge 8) {
    throw "robocopy falhou (exit $code) de '$From' para '$To'"
  }
  return $code
}

function Resolve-VerificarAction {
  param([string]$RelPath, [string]$Class)
  if ($Class -ne "verificar") { return $null }
  if ($IncludeVerificar) { return "copy" }
  if ($PromptVerificar) {
    $ans = Read-Host "Incluir pasta desconhecida '$RelPath'? [s/N]"
    if ($ans -match '^(s|sim|y|yes)$') { return "copy" }
    return "skip_review"
  }
  return "skip_review"
}

# --- Build work list: top-level dirs + special Android children ---
$work = [System.Collections.Generic.List[object]]::new()

Get-ChildItem -LiteralPath $Source -Force -ErrorAction Stop | ForEach-Object {
  $name = $_.Name
  if ($name -eq "Android" -and $_.PSIsContainer) {
    # Evaluate Android children specially
    $androidPath = $_.FullName

    # .Trash
    $trash = Join-Path $androidPath ".Trash"
    if (Test-Path -LiteralPath $trash) {
      $work.Add([PSCustomObject]@{ Rel = "Android/.Trash"; Full = $trash; Package = $null }) | Out-Null
    }

    foreach ($sub in @("data", "obb", "media")) {
      $subPath = Join-Path $androidPath $sub
      if (-not (Test-Path -LiteralPath $subPath)) { continue }

      if ($sub -eq "obb") {
        $work.Add([PSCustomObject]@{ Rel = "Android/obb"; Full = $subPath; Package = $null }) | Out-Null
        continue
      }

      Get-ChildItem -LiteralPath $subPath -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
        $pkg = $_.Name

        # Telegram: split cache vs files
        if ($pkg -eq "org.telegram.messenger" -and $sub -eq "data") {
          foreach ($part in @("cache", "files")) {
            $pp = Join-Path $_.FullName $part
            if (Test-Path -LiteralPath $pp) {
              $work.Add([PSCustomObject]@{
                  Rel     = "Android/data/$pkg/$part"
                  Full    = $pp
                  Package = $pkg
                }) | Out-Null
            }
          }
          # other siblings under telegram data (if any)
          Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notin @("cache", "files") } | ForEach-Object {
              $relExtra = "Android/data/$pkg/$($_.Name)"
              $work.Add([PSCustomObject]@{ Rel = $relExtra; Full = $_.FullName; Package = $pkg }) | Out-Null
            }
          return
        }

        $work.Add([PSCustomObject]@{
            Rel     = "Android/$sub/$pkg"
            Full    = $_.FullName
            Package = $pkg
          }) | Out-Null
      }
    }

    # Other Android top entries (rare)
    Get-ChildItem -LiteralPath $androidPath -Force -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -notin @("data", "obb", "media", ".Trash") } | ForEach-Object {
        $work.Add([PSCustomObject]@{
            Rel     = "Android/$($_.Name)"
            Full    = $_.FullName
            Package = $null
          }) | Out-Null
      }
    return
  }

  if ($_.PSIsContainer) {
    $work.Add([PSCustomObject]@{ Rel = $name; Full = $_.FullName; Package = $null }) | Out-Null
  }
  else {
    # Loose files at storage root (e.g. Imei.txt) -> always copy as importante
    $work.Add([PSCustomObject]@{ Rel = $name; Full = $_.FullName; Package = $null; IsFile = $true }) | Out-Null
  }
}

Write-Host "Transport  : Disk" -ForegroundColor Cyan
Write-Host "Dispositivo: $safeName"
Write-Host "Fonte      : $Source"
Write-Host "Destino    : $destRoot"
Write-Host "Regras     : v$($rules.version) ($RulesPath)"
Write-Host "Itens      : $($work.Count)"
Write-Host ""

$workSorted = @($work | Sort-Object Rel)
$workTotal = $workSorted.Count
$workIdx = 0
$workSw = [Diagnostics.Stopwatch]::StartNew()
Write-Phase ("Processando {0} itens" -f $workTotal)

foreach ($item in $workSorted) {
  $workIdx++
  $rel = $item.Rel
  $full = $item.Full
  $pkg = $item.Package
  $isFile = $false
  if ($item.PSObject.Properties.Name -contains "IsFile") { $isFile = [bool]$item.IsFile }
  Write-Step -Index $workIdx -Total $workTotal -Message $rel -Activity "Backup (Disk)" -Stopwatch $workSw

  $class = if ($isFile) {
    "importante"
  }
  else {
    Get-AndroidPathClass -Rules $rules -RelPath $rel -PackageName $pkg
  }

  $behavior = Get-AndroidBackupBehavior -Rules $rules -Class $class `
    -IncludeRebaixavel:$IncludeRebaixavel -IncludeVerificar:$IncludeVerificar

  if ($class -eq "verificar") {
    $override = Resolve-VerificarAction -RelPath $rel -Class $class
    if ($override) { $behavior = $override }
  }

  # Exceptions: always copy even if rebaixavel
  if ($class -eq "rebaixavel" -and $rules.exceptions.alwaysCopyEvenIfRebaixavel) {
    $norm = $rel.Replace("\", "/")
    foreach ($ex in $rules.exceptions.alwaysCopyEvenIfRebaixavel) {
      $exn = [string]$ex.Replace("\", "/")
      if ($norm -eq $exn -or $norm.StartsWith("$exn/", [StringComparison]::OrdinalIgnoreCase)) {
        $behavior = "copy"
        break
      }
    }
  }

  $bytes = if ($isFile) {
    [int64](Get-Item -LiteralPath $full).Length
  }
  else {
    Get-DirBytes $full
  }

  $reason = switch ($class) {
    "descartavel" { "Politica: nunca copiar" }
    "rebaixavel" { "Politica: rebaixavel (conta/loja)" }
    "importante" { "Politica: copiar sempre" }
    "critico" { "Politica: copiar + preservar historico no destino" }
    "verificar" { "Desconhecido: revisar / nao copiado por padrao" }
    default { "" }
  }

  if ($behavior -eq "skip" -or $behavior -eq "skip_review") {
    if ($behavior -eq "skip_review") {
      $script:stats.reviewFolders++
      $action = "skip_review"
    }
    else {
      $script:stats.skippedFolders++
      $action = "skipped"
    }
    $script:stats.skippedBytes += $bytes
    Add-Log -RelPath $rel -Class $class -Action $action -Bytes $bytes -Reason $reason
    $mb = [math]::Round($bytes / 1MB, 1)
    Write-Host ("[{0,-11}] {1,8} MB  {2}" -f $action, $mb, $rel) -ForegroundColor DarkGray
    continue
  }

  # copy / copy_history
  $destPath = Join-Path $destRoot ($rel.Replace("/", [IO.Path]::DirectorySeparatorChar))
  $action = if ($DryRun -or $ListOnly) { "would_copy" } else { "copied" }

  if ($ListOnly -or $DryRun) {
    $script:stats.copiedFolders++
    $script:stats.copiedBytes += $bytes
    Add-Log -RelPath $rel -Class $class -Action $action -Bytes $bytes -Reason $reason
    $mb = [math]::Round($bytes / 1MB, 1)
    $tag = if ($class -eq "critico") { "CRIT" } else { "COPY" }
    Write-Host ("[{0,-11}] {1,8} MB  {2}" -f $tag, $mb, $rel) -ForegroundColor Green
    continue
  }

  if ($PSCmdlet.ShouldProcess($rel, "Backup para $destPath")) {
    if ($isFile) {
      $destDir = Split-Path -Parent $destPath
      New-Item -ItemType Directory -Force -Path $destDir | Out-Null
      Copy-Item -LiteralPath $full -Destination $destPath -Force
      $verify = Test-CopiedFileIntegrity -LocalPath $destPath -ExpectedBytes $bytes
      if (-not $verify.Ok) {
        Write-Host ("[{0,-11}] integridade {1}  {2}" -f "FAIL", $verify.Reason, $rel) -ForegroundColor Red
        Add-Log -RelPath $rel -Class $class -Action "verify_fail" -Bytes $bytes -Reason $verify.Reason
        continue
      }
    }
    else {
      Invoke-RoboCopySafe -From $full -To $destPath -Critical:($class -eq "critico")
      if (-not (Test-Path -LiteralPath $destPath)) {
        Write-Host ("[{0,-11}] destino ausente  {1}" -f "FAIL", $rel) -ForegroundColor Red
        Add-Log -RelPath $rel -Class $class -Action "verify_fail" -Bytes $bytes -Reason "missing"
        continue
      }
    }

    if ($SnapshotCritical -and $class -eq "critico") {
      $snapDest = Join-Path $historyRoot ($rel.Replace("/", [IO.Path]::DirectorySeparatorChar))
      if ($isFile) {
        $d = Split-Path -Parent $snapDest
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        Copy-Item -LiteralPath $full -Destination $snapDest -Force
      }
      else {
        Invoke-RoboCopySafe -From $full -To $snapDest -Critical
      }
    }

    $script:stats.copiedFolders++
    $script:stats.copiedBytes += $bytes
    Add-Log -RelPath $rel -Class $class -Action $(if ($SnapshotCritical -and $class -eq "critico") { "copied+snapshot" } else { "copied" }) `
      -Bytes $bytes -Reason $reason
    $mb = [math]::Round($bytes / 1MB, 1)
    Write-Host ("[{0,-11}] {1,8} MB  {2}  (verificado)" -f "copied", $mb, $rel) -ForegroundColor Green
  }
}

Write-StepDone -Activity "Backup (Disk)"

# --- Write report ---
$reportPath = Join-Path $reportsDir "backup-$safeName-$stamp.json"
$report = [PSCustomObject]@{
  timestamp            = (Get-Date).ToString("o")
  rulesVersion         = $rules.version
  deviceName           = $safeName
  source               = $Source
  destination          = $destRoot
  dryRun               = [bool]$DryRun
  listOnly             = [bool]$ListOnly
  includeRebaixavel    = [bool]$IncludeRebaixavel
  includeVerificar     = [bool]$IncludeVerificar
  snapshotCritical     = [bool]$SnapshotCritical
  stats                = [PSCustomObject]@{
    copiedFolders  = $stats.copiedFolders
    skippedFolders = $stats.skippedFolders
    reviewFolders  = $stats.reviewFolders
    copiedBytes    = $stats.copiedBytes
    skippedBytes   = $stats.skippedBytes
    copiedGB       = [math]::Round($stats.copiedBytes / 1GB, 2)
    skippedGB      = [math]::Round($stats.skippedBytes / 1GB, 2)
  }
  entries              = $logEntries
}
$report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $reportPath -Encoding UTF8

Write-Host ""
Write-Host "==== Resumo ===="
Write-Host ("Copiar/copiado : {0} pastas  ({1:N2} GB)" -f $stats.copiedFolders, ($stats.copiedBytes / 1GB))
Write-Host ("Pulado         : {0} pastas  ({1:N2} GB)" -f $stats.skippedFolders, ($stats.skippedBytes / 1GB))
Write-Host ("Para revisar   : {0} pastas (classe verificar)" -f $stats.reviewFolders)
Write-Host "Relatorio      : $reportPath"
if ($DryRun) { Write-Host "Modo DryRun: nenhuma copia foi feita." -ForegroundColor Yellow }
if ($ListOnly) { Write-Host "Modo ListOnly: apenas listagem." -ForegroundColor Yellow }

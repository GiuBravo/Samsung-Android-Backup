<#
.SYNOPSIS
  Ferramenta unica de backup Android para E:\Samsung.

.DESCRIPTION
  Une classificacao, backup (disco/MTP/ADB) e limpeza de Databases do WhatsApp.

  MODOS:
    Status              - Detecta telefone (MTP/ADB) e resume pastas de backup
    Classify            - Classifica pastas ja no HD segundo backup-rules.json
    Backup              - Copia do aparelho para E:\Samsung\<DeviceName>
    CleanupWhatsAppDb   - Mantem so msgstore.db.crypt14 (backup e/ou telefone)

  CONEXAO (do melhor para o pior):
    1) ADB  - Depuracao USB ligada (recomendado). Copia/apaga rapido e confiavel.
    2) Disco - Celular montado como letra (raro no Samsung moderno).
    3) MTP  - "Transferir arquivos" sem ADB. Bom para copiar; ruim para apagar.

.EXAMPLE
  .\Backup-Android.ps1 Status
  .\Backup-Android.ps1 Classify -DeviceName "Galaxy S23 FE SM-S711B DS"
  .\Backup-Android.ps1 Backup -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS" -DryRun
  .\Backup-Android.ps1 Backup -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS"
  .\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone
  .\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone -DryRun
#>
[CmdletBinding()]
param(
  [Parameter(Position = 0)]
  [ValidateSet("Status", "Classify", "Backup", "CleanupWhatsAppDb", "Help")]
  [string]$Mode = "Help",

  [string]$BackupRoot = "E:\Samsung",
  [string]$DeviceName,
  [string]$DeviceMatch,
  [string]$Source,
  [string]$StorageName = "Armazenamento interno",
  [string]$KeepDbName = "msgstore.db.crypt14",
  [string]$WhatsAppDbRel = "Android/media/com.whatsapp/WhatsApp/Databases",

  [ValidateSet("Auto", "Adb", "Mtp", "Disk")]
  [string]$Transport = "Auto",

  [switch]$DryRun,
  [switch]$AlsoPhone,
  [switch]$IncludeRebaixavel,
  [switch]$IncludeVerificar,
  [switch]$IncludeApk,
  [string[]]$OnlyPaths,
  [int]$MinSizeMB = 1
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
. (Join-Path $here "Backup-Rules.ps1")

$rulesPath = Join-Path $BackupRoot "backup-rules.json"
$reportsDir = Join-Path $BackupRoot "backup-reports"
$adbCandidates = @(
  (Join-Path $BackupRoot "tools\platform-tools\adb.exe"),
  (Join-Path $here "tools\platform-tools\adb.exe"),
  "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
)

function Get-AdbPath {
  foreach ($c in $adbCandidates) { if (Test-Path -LiteralPath $c) { return $c } }
  $cmd = Get-Command adb -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  return $null
}

function Invoke-Adb {
  param([Parameter(Mandatory)][string[]]$AdbArgs)
  $adb = Get-AdbPath
  if (-not $adb) { throw "adb nao encontrado. Rode Status para ver como instalar/ativar." }
  & $adb @AdbArgs
  return $LASTEXITCODE
}

function Get-AdbState {
  $adb = Get-AdbPath
  if (-not $adb) {
    return [PSCustomObject]@{ Available = $false; Devices = @(); Path = $null }
  }
  & $adb start-server 2>$null | Out-Null
  $lines = @(& $adb devices 2>$null | Select-Object -Skip 1 | Where-Object { $_.Trim() -ne "" })
  $devs = foreach ($l in $lines) {
    if ($l -match '^(\S+)\s+(\S+)') {
      [PSCustomObject]@{ Serial = $Matches[1]; State = $Matches[2] }
    }
  }
  return [PSCustomObject]@{ Available = $true; Devices = @($devs); Path = $adb }
}

function Get-MtpPhoneNames {
  $names = @()
  try {
    $shell = New-Object -ComObject Shell.Application
    foreach ($it in $shell.NameSpace(17).Items()) {
      if ($it.Type -match 'Telefone|Phone|Portable|Celular' -or $it.Name -match 'Galaxy|S2|S1|SM-|FE|A[0-9]') {
        $names += $it.Name
      }
      elseif ($it.Path -match 'usb#vid_04e8|ms_comp_mtp|samsung_android') {
        $names += $it.Name
      }
    }
  }
  catch { }
  return $names
}

function Show-Help {
  @"
Backup-Android.ps1  —  ferramenta unica

USO RAPIDO
  .\Backup-Android.ps1 Status
  .\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS" -DryRun
  .\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS"
  .\Backup-Android.ps1 Backup -Transport Mtp -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS"
  .\Backup-Android.ps1 Classify -DeviceName "Galaxy S23 FE SM-S711B DS"
  .\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone

TRANSPORT (-Transport)
  Auto  = ADB se disponivel, senao MTP (padrao)
  Adb   = forcar ADB (Depuracao USB)
  Mtp   = forcar MTP (Este Computador\Telefone) — exige -DeviceMatch
  Disk  = pasta/letra local — exige -Source

ARQUIVOS
  Backup-Android.ps1     <- use este
  backup-rules.json      <- politica
  Backup-Rules.ps1       <- funcoes
  lib\Backup-FromAdb.ps1 / Backup-FromMtp.ps1 / Backup-FromDisk.ps1
"@ | Write-Host
}

function Invoke-Status {
  New-Item -ItemType Directory -Force -Path $reportsDir | Out-Null
  Write-Host "=== Status ===" -ForegroundColor Cyan
  Write-Host "BackupRoot: $BackupRoot"

  $adb = Get-AdbState
  if ($adb.Available) {
    Write-Host "ADB: $($adb.Path)"
    $devs = @($adb.Devices)
    if ($devs.Count -eq 0) {
      Write-Host "ADB devices: (nenhum). Ligue Depuracao USB e autorize o PC." -ForegroundColor Yellow
    }
    else {
      $devs | ForEach-Object { Write-Host ("ADB device: {0}  [{1}]" -f $_.Serial, $_.State) }
      try {
        $model = (& $adb.Path shell getprop ro.product.model 2>$null | Out-String).Trim()
        $manuf = (& $adb.Path shell getprop ro.product.manufacturer 2>$null | Out-String).Trim()
        if ($model) { Write-Host "Telefone ADB: $manuf $model" }
      } catch { }
    }
  }
  else {
    Write-Host "ADB: nao instalado (esperado em $BackupRoot\tools\platform-tools\adb.exe)" -ForegroundColor Yellow
  }

  $mtp = @(Get-MtpPhoneNames)
  if ($mtp.Count -gt 0) {
    Write-Host "MTP visivel em Este Computador:"
    $mtp | ForEach-Object { Write-Host "  - $_" }
  }
  else {
    Write-Host "MTP: nenhum telefone listado."
  }

  Write-Host "`nPastas de backup:"
  Get-ChildItem -LiteralPath $BackupRoot -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -notmatch '^(tools|backup-reports|lib)$' -and $_.Name -notlike '*.ps1' } |
    ForEach-Object { Write-Host ("  - {0}" -f $_.Name) }
}

function Invoke-Classify {
  if (-not $DeviceName) { throw "Informe -DeviceName (pasta em $BackupRoot)" }
  $rules = Import-AndroidBackupRules -RulesPath $rulesPath
  $devPath = Join-Path $BackupRoot (New-SafeDeviceFolderName $DeviceName)
  if (-not (Test-Path -LiteralPath $devPath)) { throw "Pasta nao encontrada: $devPath" }

  # Reuse classifier logic via calling existing script if present, else inline light version
  $legacy = Join-Path $here "Classify-AndroidBackup.ps1"
  if (Test-Path $legacy) {
    & $legacy -Root $BackupRoot -Device (Split-Path $devPath -Leaf) -MinSizeMB $MinSizeMB
    return
  }
  throw "Classify interno ainda nao embutido; mantenha Classify-AndroidBackup.ps1 ou use Backup."
}

function Invoke-CleanupWhatsAppDb {
  if (-not $DeviceName) { throw "Informe -DeviceName" }
  $rules = Import-AndroidBackupRules -RulesPath $rulesPath
  $safe = New-SafeDeviceFolderName $DeviceName
  $dbBackup = Join-Path $BackupRoot "$safe\$($WhatsAppDbRel.Replace('/','\'))"
  New-Item -ItemType Directory -Force -Path $reportsDir | Out-Null

  Write-Host "=== CleanupWhatsAppDb ===" -ForegroundColor Cyan
  Write-Host "Manter: $KeepDbName"
  Write-Host "Backup: $dbBackup"

  $report = [ordered]@{
    timestamp = (Get-Date).ToString("o")
    keep      = $KeepDbName
    backupDir = $dbBackup
    dryRun    = [bool]$DryRun
    deletedBackup = @()
    deletedPhone  = @()
    phoneMode     = $null
    errors        = @()
  }

  # --- Backup on disk ---
  if (Test-Path -LiteralPath $dbBackup) {
    $files = @(Get-ChildItem -LiteralPath $dbBackup -File -Force)
    $keepFile = $files | Where-Object { $_.Name -eq $KeepDbName } | Select-Object -First 1
    if (-not $keepFile) {
      # fallback: keep largest+newest
      $keepFile = $files | Sort-Object @{Expression='Length';Descending=$true}, @{Expression='LastWriteTime';Descending=$true} | Select-Object -First 1
      Write-Host "AVISO: $KeepDbName ausente; manteria $($keepFile.Name)" -ForegroundColor Yellow
    }
    $toRemove = @($files | Where-Object { $_.Name -ne $keepFile.Name })
    $bytes = [int64]0
    if ($toRemove.Count -gt 0) {
      $measured = $toRemove | Measure-Object -Property Length -Sum
      if ($null -ne $measured -and $null -ne $measured.Sum) { $bytes = [int64]$measured.Sum }
    }
    Write-Host ("Backup: remover {0} arquivo(s), liberar ~{1:N2} GB" -f $toRemove.Count, ($bytes / 1GB))
    if ($toRemove.Count -eq 0) {
      Write-Host "Backup ja esta limpo (so $KeepDbName)." -ForegroundColor Green
    }
    foreach ($f in $toRemove) {
      Write-Host ("  DEL backup  {0,8:N1} MB  {1}" -f ($f.Length / 1MB), $f.Name)
      if (-not $DryRun) {
        Remove-Item -LiteralPath $f.FullName -Force
      }
      $report.deletedBackup += $f.Name
    }
  }
  else {
    Write-Host "Pasta Databases do backup nao existe (ok se ainda nao copiou)." -ForegroundColor Yellow
  }

  if (-not $AlsoPhone) {
    Write-Host "Telefone: omitido (passe -AlsoPhone para limpar no aparelho)."
    $stamp = Get-Date -Format "yyyy-MM-dd-HHmmss"
    ($report | ConvertTo-Json -Depth 5) | Set-Content (Join-Path $reportsDir "cleanup-wa-db-$safe-$stamp.json") -Encoding UTF8
    return
  }

  # --- Phone via ADB (preferred) ---
  $adbState = Get-AdbState
  $ready = @($adbState.Devices | Where-Object { $_.State -eq "device" })
  if ($adbState.Available -and @($ready).Count -ge 1) {
    $report.phoneMode = "adb"
    Write-Host "Telefone via ADB..." -ForegroundColor Green
    $candidates = @(
      "/sdcard/Android/media/com.whatsapp/WhatsApp/Databases",
      "/storage/emulated/0/Android/media/com.whatsapp/WhatsApp/Databases"
    )
    $remoteDir = $null
    foreach ($c in $candidates) {
      $out = & (Get-AdbPath) shell ls $c 2>$null
      if (($out -join "`n") -match "msgstore") { $remoteDir = $c; break }
    }
    if (-not $remoteDir) { throw "Nao achei pasta Databases no telefone via ADB." }

    $listing = & (Get-AdbPath) shell ls -1 $remoteDir 2>$null
    $remoteFiles = @($listing | Where-Object { $_ -and $_.Trim() -ne "" } | ForEach-Object { $_.Trim() })
    Write-Host "No telefone ($remoteDir):"
    $remoteFiles | ForEach-Object { Write-Host "  $_" }

    $phoneKeep = $KeepDbName
    if ($remoteFiles -notcontains $phoneKeep) {
      throw "Arquivo $phoneKeep nao esta no telefone; abortando exclusao remota."
    }
    foreach ($rf in $remoteFiles) {
      if ($rf -eq $phoneKeep) { continue }
      Write-Host "  DEL phone   $rf"
      if (-not $DryRun) {
        & (Get-AdbPath) shell rm -f "$remoteDir/$rf" | Out-Null
      }
      $report.deletedPhone += $rf
    }
    if (-not $DryRun) {
      Write-Host "Telefone apos limpeza:"
      & (Get-AdbPath) shell "ls -lh '$remoteDir'"
    }
    else {
      Write-Host "DryRun: nada foi apagado no telefone." -ForegroundColor Yellow
    }
  }
  else {
    $report.phoneMode = "manual_required"
    Write-Host @"

Nao ha ADB autorizado — exclusao automatica no telefone via MTP e instavel
(fica presa em dialogo do Windows).

FACIL (2 min) no celular:
  Meus Arquivos -> Armazenamento interno -> Android -> media -> com.whatsapp
  -> WhatsApp -> Databases
  Apague tudo EXCETO: $KeepDbName

OU ative ADB (recomendado) e rode de novo:
  .\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "$DeviceName" -AlsoPhone
"@ -ForegroundColor Yellow

    # Open MTP folder in Explorer to help
    try {
      $shell = New-Object -ComObject Shell.Application
      $match = if ($DeviceMatch) { $DeviceMatch } else { ($DeviceName -split '\s+')[0..2] -join ' ' }
      if (-not $DeviceMatch -and $DeviceName -match 'S23') { $match = 'S23 FE' }
      $phoneItem = $null
      foreach ($it in $shell.NameSpace(17).Items()) {
        if ($it.Name -like "*$match*") { $phoneItem = $it; break }
      }
      if ($phoneItem) {
        Write-Host "Abrindo o telefone no Explorer para facilitacao..." -ForegroundColor Cyan
        $shell.Explore($phoneItem)
      }
    }
    catch { }
  }

  $stamp = Get-Date -Format "yyyy-MM-dd-HHmmss"
  $out = Join-Path $reportsDir "cleanup-wa-db-$safe-$stamp.json"
  ($report | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $out -Encoding UTF8
  Write-Host "Relatorio: $out"
}

function Invoke-Backup {
  if (-not $DeviceName) { throw "Informe -DeviceName (nome da pasta destino em $BackupRoot)" }

  $adbState = Get-AdbState
  $adbReady = @($adbState.Devices | Where-Object { $_.State -eq "device" })
  $chosen = $Transport

  if ($chosen -eq "Auto") {
    if ($Source) { $chosen = "Disk" }
    elseif (@($adbReady).Count -ge 1) { $chosen = "Adb" }
    else { $chosen = "Mtp" }
  }

  Write-Host ("Transport escolhido: {0}" -f $chosen) -ForegroundColor Cyan

  if ($chosen -eq "Disk" -or $Source) {
    if (-not $Source) { throw "Transport Disk exige -Source (caminho local)." }
    $engine = Join-Path $here "lib\Backup-FromDisk.ps1"
    if (-not (Test-Path $engine)) { throw "Motor de disco ausente: $engine" }
    $diskArgs = @{
      Source     = $Source
      DeviceName = $DeviceName
      BackupRoot = $BackupRoot
    }
    if ($DryRun) { $diskArgs.DryRun = $true }
    if ($IncludeRebaixavel) { $diskArgs.IncludeRebaixavel = $true }
    if ($IncludeVerificar) { $diskArgs.IncludeVerificar = $true }
    & $engine @diskArgs
    return
  }

  if ($chosen -eq "Adb") {
    if (@($adbReady).Count -lt 1) {
      throw "Transport Adb pedido, mas nenhum device ADB em estado 'device'. Rode Status ou use -Transport Mtp."
    }
    $engine = Join-Path $here "lib\Backup-FromAdb.ps1"
    if (-not (Test-Path $engine)) { throw "Motor ADB ausente: $engine" }
    $adbArgs = @{
      DeviceName = $DeviceName
      BackupRoot = $BackupRoot
    }
    if ($adbState.Path) { $adbArgs.AdbPath = $adbState.Path }
    if ($DryRun) { $adbArgs.DryRun = $true }
    if ($IncludeRebaixavel) { $adbArgs.IncludeRebaixavel = $true }
    if ($IncludeVerificar) { $adbArgs.IncludeVerificar = $true }
    if ($IncludeApk) { $adbArgs.IncludeApk = $true }
    if ($OnlyPaths) { $adbArgs.OnlyPaths = $OnlyPaths }
    & $engine @adbArgs
    return
  }

  if ($chosen -eq "Mtp") {
    if (-not $DeviceMatch) {
      # try derive from DeviceName
      if ($DeviceName -match 'S23') { $DeviceMatch = "S23 FE" }
      elseif ($DeviceName -match 'S21') { $DeviceMatch = "S21" }
      elseif ($DeviceName -match 'S20') { $DeviceMatch = "S20" }
      else { throw "Transport Mtp exige -DeviceMatch (nome em Este Computador), ex.: 'S23 FE'." }
      Write-Host "DeviceMatch inferido: $DeviceMatch" -ForegroundColor Yellow
    }
    $mtpScript = Join-Path $here "Backup-FromMtp.ps1"
    if (-not (Test-Path $mtpScript)) { throw "Backup-FromMtp.ps1 nao encontrado." }
    $splat = @{
      DeviceMatch = $DeviceMatch
      DeviceName  = $DeviceName
      BackupRoot  = $BackupRoot
      StorageName = $StorageName
      DryRun      = $DryRun
      IncludeRebaixavel = $IncludeRebaixavel
      IncludeVerificar  = $IncludeVerificar
      IncludeApk        = $IncludeApk
    }
    if ($OnlyPaths) { $splat.OnlyPaths = $OnlyPaths }
    & $mtpScript @splat
    return
  }

  throw "Transport desconhecido: $chosen"
}

switch ($Mode) {
  "Help" { Show-Help }
  "Status" { Invoke-Status }
  "Classify" { Invoke-Classify }
  "Backup" { Invoke-Backup }
  "CleanupWhatsAppDb" { Invoke-CleanupWhatsAppDb }
}

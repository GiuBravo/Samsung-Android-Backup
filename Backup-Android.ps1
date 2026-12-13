<#
.SYNOPSIS
  Ferramenta unica de backup Android para E:\Samsung.

.DESCRIPTION
  Une classificacao, limpeza de backup no HD, backup (disco/MTP/ADB) e limpeza de Databases do WhatsApp.

  MODOS:
    Status              - Detecta telefone (MTP/ADB) e checklist do que falta
    Classify            - Classifica pastas ja no HD segundo backup-rules.json
    Cleanup             - Lista/apaga pastas descartaveis (e opcionalmente rebaixaveis) no HD
    Sync                - Copia o que falta entre HDs (robocopy /XO, sem espelhar)
    Backup              - Copia do aparelho para <BackupRoot>\<DeviceName>
    CleanupWhatsAppDb   - Mantem so msgstore.db.crypt14 (backup e/ou telefone)

  CONEXAO (do melhor para o pior):
    1) ADB  - Depuracao USB ligada (recomendado). Copia/apaga rapido e confiavel.
    2) Disco - Celular montado como letra (raro no Samsung moderno).
    3) MTP  - "Transferir arquivos" sem ADB. Bom para copiar; ruim para apagar.

.EXAMPLE
  .\Backup-Android.ps1 Status
  .\Backup-Android.ps1 Classify -DeviceName "Galaxy S23 FE SM-S711B DS"
  .\Backup-Android.ps1 Cleanup -DeviceName "Galaxy S23 FE SM-S711B DS"
  .\Backup-Android.ps1 Cleanup -BackupRoot "F:\Samsung" -IncludeRebaixavel -Execute -Fast
  .\Backup-Android.ps1 Sync -BackupRoot "E:\Samsung" -SyncTo "F:\Samsung" -OnlyExistingDest -DryRun
  .\Backup-Android.ps1 Sync -BackupRoot "E:\Samsung" -SyncTo "F:\Samsung" -OnlyExistingDest
  .\Backup-Android.ps1 Backup -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS" -DryRun
  .\Backup-Android.ps1 Backup -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS"
  .\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone
  .\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone -DryRun
#>
[CmdletBinding()]
param(
  [Parameter(Position = 0)]
  [ValidateSet("Status", "Classify", "Cleanup", "Sync", "Backup", "CleanupWhatsAppDb", "Help")]
  [string]$Mode = "Status",

  [string]$BackupRoot = "E:\Samsung",
  [string]$SyncTo,
  [string]$DeviceName,
  [string]$DeviceMatch,
  [string]$Source,
  [string]$StorageName = "Armazenamento interno",
  [string]$KeepDbName = "msgstore.db.crypt14",
  [string]$WhatsAppDbRel = "Android/media/com.whatsapp/WhatsApp/Databases",

  [ValidateSet("Auto", "Adb", "Mtp", "Disk")]
  [string]$Transport = "Auto",

  [switch]$DryRun,
  [switch]$Execute,
  [switch]$Fast,
  [switch]$AlsoPhone,
  [switch]$IncludeRebaixavel,
  [switch]$IncludeVerificar,
  [switch]$IncludeApk,
  [switch]$OnlyExistingDest,
  [string[]]$OnlyPaths,
  [int]$MinSizeMB = 1
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
. (Join-Path $here "Backup-Rules.ps1")

$rulesPath = Join-Path $here "backup-rules.json"
if (-not (Test-Path -LiteralPath $rulesPath)) {
  $rulesPath = Join-Path $BackupRoot "backup-rules.json"
}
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

USE SOMENTE ESTE ARQUIVO:
  Backup-Android.ps1

(Os outros .ps1 sao motores internos — ignore-os no dia a dia.)

COMANDOS
  .\Backup-Android.ps1
      -> Status + checklist do que falta

  .\Backup-Android.ps1 Classify -DeviceName "Galaxy S23 FE SM-S711B DS"
      -> Classifica pastas Android no HD (descartavel/rebaixavel/...)

  .\Backup-Android.ps1 Cleanup -BackupRoot "F:\Samsung" -IncludeRebaixavel
      -> Lista o que pode apagar no HD. Use -Execute -Fast para apagar.

  .\Backup-Android.ps1 Sync -BackupRoot "E:\Samsung" -SyncTo "F:\Samsung" -OnlyExistingDest -DryRun
      -> Mostra o que falta copiar so para aparelhos ja presentes no destino

  .\Backup-Android.ps1 Sync -BackupRoot "E:\Samsung" -SyncTo "F:\Samsung" -OnlyExistingDest
      -> Copia midia/importante que falta (nao cria pastas de aparelhos novos)

  .\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS" -DryRun
      -> Simula o que ainda falta copiar do telefone (nao grava)

  .\Backup-Android.ps1 Backup -DeviceName "Galaxy S23 FE SM-S711B DS"
      -> Copia o que falta (ADB se ligado; senao MTP)

  .\Backup-Android.ps1 Backup -Transport Mtp -DeviceMatch "S23 FE" -DeviceName "Galaxy S23 FE SM-S711B DS"
      -> Forca MTP

  .\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName "Galaxy S23 FE SM-S711B DS" -AlsoPhone
      -> Mantem so msgstore.db.crypt14 (PC + telefone via ADB)

"@ | Write-Host
}

function Get-DefaultDeviceName {
  if ($DeviceName) { return $DeviceName }
  $preferred = "Galaxy S23 FE SM-S711B DS"
  if (Test-Path (Join-Path $BackupRoot $preferred)) { return $preferred }
  return $null
}

function Write-Check {
  param([bool]$Ok, [string]$Text, [string]$Hint = "")
  if ($Ok) {
    Write-Host ("  [OK] {0}" -f $Text) -ForegroundColor Green
  }
  else {
    Write-Host ("  [  ] {0}" -f $Text) -ForegroundColor Yellow
    if ($Hint) { Write-Host ("       -> {0}" -f $Hint) -ForegroundColor DarkYellow }
  }
}

function Invoke-Status {
  New-Item -ItemType Directory -Force -Path $reportsDir | Out-Null
  $dev = Get-DefaultDeviceName

  Write-Host ""
  Write-Host "========================================" -ForegroundColor Cyan
  Write-Host " Backup Android — Status" -ForegroundColor Cyan
  Write-Host "========================================" -ForegroundColor Cyan
  Write-Host "Pasta dos backups: $BackupRoot"
  Write-Host "Script unico:      Backup-Android.ps1"
  if ($dev) { Write-Host "Dispositivo foco:  $dev" }

  Write-Host "`nConexao" -ForegroundColor White
  $adb = Get-AdbState
  $adbOk = $false
  if ($adb.Available) {
    $devs = @($adb.Devices | Where-Object { $_.State -eq "device" })
    $adbOk = $devs.Count -ge 1
    if ($adbOk) {
      $model = (& $adb.Path shell getprop ro.product.model 2>$null | Out-String).Trim()
      Write-Check $true ("ADB conectado ({0})" -f $(if ($model) { $model } else { $devs[0].Serial }))
    }
    else {
      Write-Check $false "ADB instalado, mas sem device autorizado" "Ligue Depuracao USB e aceite no celular"
    }
  }
  else {
    Write-Check $false "ADB nao encontrado" "Coloque platform-tools em $BackupRoot\tools\platform-tools\"
  }

  $mtp = @(Get-MtpPhoneNames)
  if ($mtp.Count -gt 0) {
    Write-Check $true ("MTP visivel: {0}" -f ($mtp -join ", "))
  }
  else {
    Write-Check $false "MTP nao listado em Este Computador" "Opcional se ADB estiver ok"
  }

  Write-Host "`nChecklist (S23 FE / dispositivo foco)" -ForegroundColor White
  $waPhoneOk = $false
  $waBackupOk = $false
  $backupFolderOk = $false

  if ($dev) {
    $backupFolderOk = Test-Path (Join-Path $BackupRoot $dev)
    Write-Check $backupFolderOk ("Pasta de backup existe: {0}" -f $dev)

    $dbBackup = Join-Path $BackupRoot "$dev\Android\media\com.whatsapp\WhatsApp\Databases"
    if (Test-Path $dbBackup) {
      $dbs = @(Get-ChildItem -LiteralPath $dbBackup -File -Force -EA SilentlyContinue)
      $waBackupOk = ($dbs.Count -eq 1 -and $dbs[0].Name -eq $KeepDbName)
      if ($waBackupOk) {
        Write-Check $true "WhatsApp Databases no PC: so msgstore.db.crypt14"
      }
      else {
        Write-Check $false ("WhatsApp Databases no PC: {0} arquivo(s)" -f $dbs.Count) "Rode CleanupWhatsAppDb"
      }
    }
    else {
      Write-Check $false "WhatsApp Databases ainda nao estao no backup" "Rode Backup"
    }

    if ($adbOk) {
      $listing = & $adb.Path shell "ls '/sdcard/Android/media/com.whatsapp/WhatsApp/Databases'" 2>$null
      $phoneDbs = @($listing | Where-Object { $_ -and $_.Trim() -ne "" } | ForEach-Object { $_.Trim() })
      $waPhoneOk = ($phoneDbs.Count -eq 1 -and $phoneDbs[0] -eq $KeepDbName)
      if ($waPhoneOk) {
        Write-Check $true "WhatsApp Databases no telefone: so msgstore.db.crypt14"
      }
      else {
        Write-Check $false ("WhatsApp Databases no telefone: {0} arquivo(s)" -f $phoneDbs.Count) "Rode CleanupWhatsAppDb -AlsoPhone"
      }
    }
    else {
      Write-Check $false "Nao deu para checar Databases no telefone (sem ADB)"
    }
  }
  else {
    Write-Check $false "Nenhum DeviceName padrao encontrado" "Passe -DeviceName 'Galaxy ...'"
  }

  Write-Host "`nO que fazer agora" -ForegroundColor White
  $next = @()
  if (-not $adbOk -and $mtp.Count -eq 0) {
    $next += "Conecte o celular (ADB recomendado) e rode: .\Backup-Android.ps1"
  }
  if ($dev -and -not $waBackupOk) {
    $next += ".\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName `"$dev`""
  }
  if ($dev -and $adbOk -and -not $waPhoneOk) {
    $next += ".\Backup-Android.ps1 CleanupWhatsAppDb -DeviceName `"$dev`" -AlsoPhone"
  }
  if ($dev -and $backupFolderOk) {
    $next += ".\Backup-Android.ps1 Classify -DeviceName `"$dev`""
    $next += ".\Backup-Android.ps1 Cleanup -DeviceName `"$dev`""
    $next += ".\Backup-Android.ps1 Backup -DeviceName `"$dev`" -DryRun"
    $next += ".\Backup-Android.ps1 Backup -DeviceName `"$dev`""
  }

  if ($next.Count -eq 0) {
    Write-Host "  Nada urgente na checklist. Para ver se falta midia nova:" -ForegroundColor Green
    if ($dev) {
      Write-Host ("  .\Backup-Android.ps1 Backup -DeviceName `"{0}`" -DryRun" -f $dev)
    }
  }
  else {
    $step = 1
    foreach ($cmd in $next) {
      Write-Host ("  {0}. {1}" -f $step, $cmd) -ForegroundColor Cyan
      $step++
    }
  }

  Write-Host "`nRelatorios recentes" -ForegroundColor White
  if (Test-Path -LiteralPath $reportsDir) {
    $recent = @(Get-ChildItem -LiteralPath $reportsDir -File -Filter "*.json" -EA SilentlyContinue |
      Sort-Object LastWriteTime -Descending | Select-Object -First 5)
    if ($recent.Count -eq 0) {
      Write-Host "  (nenhum ainda)" -ForegroundColor DarkGray
    }
    else {
      foreach ($r in $recent) {
        Write-Host ("  {0:yyyy-MM-dd HH:mm}  {1}" -f $r.LastWriteTime, $r.Name) -ForegroundColor DarkGray
      }
    }
  }
  else {
    Write-Host "  (pasta backup-reports ainda nao existe)" -ForegroundColor DarkGray
  }

  Write-Host "`nAjuda: .\Backup-Android.ps1 Help" -ForegroundColor DarkGray
}

function Invoke-Classify {
  $engine = Join-Path $here "lib\Classify-AndroidBackup.ps1"
  if (-not (Test-Path -LiteralPath $engine)) { throw "Classificador ausente: $engine" }
  $clsArgs = @{ Root = $BackupRoot; MinSizeMB = $MinSizeMB }
  if ($DeviceName) {
    $safe = New-SafeDeviceFolderName $DeviceName
    $devPath = Join-Path $BackupRoot $safe
    if (-not (Test-Path -LiteralPath $devPath)) { throw "Pasta nao encontrada: $devPath" }
    $clsArgs.Device = $safe
  }
  & $engine @clsArgs
}

function Invoke-Cleanup {
  $engine = Join-Path $here "lib\Cleanup-AndroidBackup.ps1"
  if (-not (Test-Path -LiteralPath $engine)) { throw "Cleanup ausente: $engine" }
  $clnArgs = @{
    Root              = $BackupRoot
    MinSizeMB         = $MinSizeMB
    IncludeRebaixavel = $IncludeRebaixavel
    Execute           = $Execute
    Fast              = $Fast
    KeepDbName        = $KeepDbName
  }
  if ($DeviceName) {
    $safe = New-SafeDeviceFolderName $DeviceName
    $devPath = Join-Path $BackupRoot $safe
    if (-not (Test-Path -LiteralPath $devPath)) { throw "Pasta nao encontrada: $devPath" }
    $clnArgs.Device = $safe
  }
  & $engine @clnArgs
}

function Invoke-Sync {
  if (-not $SyncTo) { throw "Informe -SyncTo (ex.: F:\Samsung)" }
  $engine = Join-Path $here "lib\Sync-AndroidBackup.ps1"
  if (-not (Test-Path -LiteralPath $engine)) { throw "Sync ausente: $engine" }
  $syncArgs = @{
    SourceRoot       = $BackupRoot
    DestRoot         = $SyncTo
    DryRun           = $DryRun
    OnlyExistingDest = $OnlyExistingDest
  }
  if ($DeviceName) {
    $safe = New-SafeDeviceFolderName $DeviceName
    $devPath = Join-Path $BackupRoot $safe
    if (-not (Test-Path -LiteralPath $devPath)) { throw "Pasta fonte nao encontrada: $devPath" }
    $syncArgs.Device = $safe
  }
  & $engine @syncArgs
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
    $mtpScript = Join-Path $here "lib\Backup-FromMtp.ps1"
    if (-not (Test-Path $mtpScript)) { throw "Motor MTP ausente: $mtpScript" }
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
  "Cleanup" { Invoke-Cleanup }
  "Sync" { Invoke-Sync }
  "Backup" { Invoke-Backup }
  "CleanupWhatsAppDb" { Invoke-CleanupWhatsAppDb }
}

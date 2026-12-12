<#
.SYNOPSIS
  Backup a partir de telefone conectado via MTP (Este Computador), usando backup-rules.json.

.DESCRIPTION
  O Windows expoe Samsung/Android como MTP, sem letra de unidade — robocopy nao funciona.
  Este script usa Shell.Application para comparar e copiar.
  Preferivel: .\Backup-Android.ps1 Backup -Transport Mtp ...
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$DeviceMatch,
  [Parameter(Mandatory)][string]$DeviceName,
  [string]$BackupRoot = "E:\Samsung",
  [string]$StorageName = "Armazenamento interno",
  [switch]$DryRun,
  [switch]$IncludeRebaixavel,
  [switch]$IncludeVerificar,
  [switch]$IncludeApk,
  [string[]]$OnlyPaths
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repoRoot "Backup-Rules.ps1")
. (Join-Path $PSScriptRoot "Progress.ps1")

$rules = Import-AndroidBackupRules -RulesPath (Join-Path $BackupRoot "backup-rules.json")
$safeName = New-SafeDeviceFolderName -Name $DeviceName
$destRoot = Join-Path $BackupRoot $safeName
New-Item -ItemType Directory -Force -Path $destRoot | Out-Null
$reportsDir = Join-Path $BackupRoot "backup-reports"
New-Item -ItemType Directory -Force -Path $reportsDir | Out-Null

function Get-MtpDeviceRoot {
  param([string]$Match, [string]$Storage)
  $shell = New-Object -ComObject Shell.Application
  $phoneItem = $null
  foreach ($it in $shell.NameSpace(17).Items()) {
    if ($it.Name -like "*$Match*") { $phoneItem = $it; break }
  }
  if (-not $phoneItem) { throw "Dispositivo MTP '*$Match*' nao encontrado em Este Computador." }
  $storageItem = $null
  foreach ($it in $phoneItem.GetFolder.Items()) {
    if ($it.Name -eq $Storage) { $storageItem = $it; break }
  }
  if (-not $storageItem) { throw "Pasta '$Storage' nao encontrada no dispositivo." }
  return [PSCustomObject]@{ Shell = $shell; RootFolder = $storageItem.GetFolder; PhoneName = $phoneItem.Name }
}

function Find-MtpChildItem {
  param($Folder, [string]$Name)
  foreach ($it in $Folder.Items()) {
    if ($it.Name -eq $Name) { return $it }
  }
  return $null
}

function Get-MtpFolderByRelPath {
  param($RootFolder, [string]$RelPath)
  if ([string]::IsNullOrWhiteSpace($RelPath) -or $RelPath -eq "." ) { return $RootFolder }
  $cur = $RootFolder
  foreach ($part in ($RelPath -split '[\\/]' | Where-Object { $_ })) {
    $item = Find-MtpChildItem -Folder $cur -Name $part
    if (-not $item) { return $null }
    if (-not $item.IsFolder) { throw "Caminho MTP nao e pasta: $RelPath" }
    $cur = $item.GetFolder
  }
  return $cur
}

function Wait-FileStable {
  param([string]$Path, [int]$TimeoutSec = 3600, [string]$Label = "")
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $last = -1L
  $stableHits = 0
  $lastBeat = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
    if (Test-Path -LiteralPath $Path) {
      $len = (Get-Item -LiteralPath $Path -Force).Length
      if ($len -gt 0 -and $len -eq $last) {
        $stableHits++
        if ($stableHits -ge 3) { return $true }
      }
      else { $stableHits = 0; $last = $len }
    }
    if ($lastBeat.Elapsed.TotalSeconds -ge 5) {
      $sizeTxt = if ($last -gt 0) { Format-Bytes $last } else { "..." }
      $msg = if ($Label) { $Label } else { Split-Path $Path -Leaf }
      Write-Heartbeat -Activity "Copiando (MTP)" -Status ("aguardando {0} ({1}, {2})" -f $msg, $sizeTxt, (Format-Elapsed $sw.Elapsed)) -ForceHost
      $lastBeat.Restart()
    }
    Start-Sleep -Seconds 2
  }
  return $false
}

function Copy-MtpItemToDisk {
  param($Shell, $MtpItem, [string]$DestDir, [string]$ExpectedName, [switch]$IsFolder)
  New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
  $destNs = $Shell.NameSpace($DestDir)
  if (-not $destNs) { throw "Falha ao abrir destino Shell: $DestDir" }
  # 16 = Yes to All
  $destNs.CopyHere($MtpItem, 16)
  $target = Join-Path $DestDir $ExpectedName
  if ($IsFolder) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $lastBeat = [Diagnostics.Stopwatch]::StartNew()
    Write-Heartbeat -Activity "Copiando (MTP)" -Status ("aguardando pasta {0}" -f $ExpectedName) -ForceHost
    while (-not (Test-Path -LiteralPath $target) -and $sw.Elapsed.TotalSeconds -lt 120) {
      if ($lastBeat.Elapsed.TotalSeconds -ge 5) {
        Write-Heartbeat -Activity "Copiando (MTP)" -Status ("aguardando pasta {0} ({1})" -f $ExpectedName, (Format-Elapsed $sw.Elapsed)) -ForceHost
        $lastBeat.Restart()
      }
      Start-Sleep -Seconds 1
    }
    if (-not (Test-Path -LiteralPath $target)) { throw "Pasta nao apareceu no destino: $target" }
    Start-Sleep -Seconds 3
    return $target
  }
  if (-not (Wait-FileStable -Path $target -TimeoutSec 7200 -Label $ExpectedName)) {
    throw "Timeout aguardando copia: $target"
  }
  return $target
}

function Should-CopyRel([string]$Rel) {
  if ($OnlyPaths -and $OnlyPaths.Count -gt 0) {
    foreach ($o in $OnlyPaths) {
      $on = $o.Replace("/", "\")
      $rn = $Rel.Replace("/", "\")
      if ($rn -eq $on -or $rn.StartsWith("$on\", [StringComparison]::OrdinalIgnoreCase) -or $on.StartsWith("$rn\", [StringComparison]::OrdinalIgnoreCase)) {
        return $true
      }
    }
    return $false
  }
  return $true
}

Write-Host "Transport : MTP" -ForegroundColor Cyan
$mtp = Get-MtpDeviceRoot -Match $DeviceMatch -Storage $StorageName
Write-Host "Telefone  : $($mtp.PhoneName)"
Write-Host "Destino   : $destRoot"
Write-Host ""

$log = [System.Collections.Generic.List[object]]::new()
$copied = 0
$skipped = 0
$missingActions = [System.Collections.Generic.List[object]]::new()

function Queue-Missing {
  param([string]$Rel, [string]$Class, [string]$Action, $MtpItem, [bool]$IsFolder, [string]$SizeText, [string]$ModText)
  $missingActions.Add([PSCustomObject]@{
      Rel = $Rel; Class = $Class; Action = $Action; Item = $MtpItem
      IsFolder = $IsFolder; SizeText = $SizeText; ModText = $ModText
    }) | Out-Null
}

function Walk-Compare {
  param($MtpFolder, [string]$Rel, [int]$MaxDepth, [int]$Depth = 0)
  if (-not $MtpFolder) { return }
  $backupPath = if ($Rel) { Join-Path $destRoot ($Rel.Replace("/", [IO.Path]::DirectorySeparatorChar)) } else { $destRoot }

  foreach ($it in @($MtpFolder.Items())) {
    $name = $it.Name
    $childRel = if ($Rel) { "$Rel/$name" } else { $name }
    if (-not (Should-CopyRel $childRel)) { continue }

    if ($name -eq '.$Trash$' -or $name -eq '.Trash' -or $name -eq '.thumbnails') {
      $script:skipped++
      $log.Add([PSCustomObject]@{ path = $childRel; action = "skipped"; class = "descartavel"; reason = "trash/thumbnails" }) | Out-Null
      continue
    }

    $pkg = $null
    if ($childRel -match '(?i)^Android/(data|obb|media)/([^/]+)') { $pkg = $Matches[2] }
    $class = Get-AndroidPathClass -Rules $rules -RelPath $childRel -PackageName $pkg
    if ($childRel -match '(?i)^APK(/|$)' -and -not $IncludeApk -and -not $IncludeRebaixavel) {
      $class = "rebaixavel"
    }

    $behavior = Get-AndroidBackupBehavior -Rules $rules -Class $class -IncludeRebaixavel:$IncludeRebaixavel -IncludeVerificar:$IncludeVerificar
    $sz = $MtpFolder.GetDetailsOf($it, 2)
    $md = $MtpFolder.GetDetailsOf($it, 3)
    $destItem = Join-Path $backupPath $name

    if ($behavior -eq "skip" -or $behavior -eq "skip_review") {
      $script:skipped++
      $log.Add([PSCustomObject]@{ path = $childRel; action = $behavior; class = $class; size = $sz; modified = $md }) | Out-Null
      continue
    }

    $exists = Test-Path -LiteralPath $destItem
    if ($it.IsFolder) {
      if (-not $exists) {
        Queue-Missing -Rel $childRel -Class $class -Action "copy_folder" -MtpItem $it -IsFolder $true -SizeText $sz -ModText $md
      }
      elseif ($Depth -lt $MaxDepth) {
        Walk-Compare -MtpFolder $it.GetFolder -Rel $childRel -MaxDepth $MaxDepth -Depth ($Depth + 1)
      }
    }
    else {
      if (-not $exists) {
        Queue-Missing -Rel $childRel -Class $class -Action "copy_file" -MtpItem $it -IsFolder $false -SizeText $sz -ModText $md
      }
      else {
        try {
          $pdt = [datetime]::Parse($md)
          $b = Get-Item -LiteralPath $destItem -Force
          if ($pdt -gt $b.LastWriteTime.AddMinutes(2) -and $b.Length -ge 0) {
            Queue-Missing -Rel $childRel -Class $class -Action "update_file" -MtpItem $it -IsFolder $false -SizeText $sz -ModText $md
          }
        }
        catch { }
      }
    }
  }
}

Write-Phase "1/3 Listando raiz do telefone (MTP)"
Write-Heartbeat -Activity "Comparando (MTP)" -Status "listando raiz..." -PercentComplete 5
Walk-Compare -MtpFolder $mtp.RootFolder -Rel "" -MaxDepth 0

$deepPairs = @(
  @{ Rel = "DCIM"; Depth = 2 },
  @{ Rel = "Download"; Depth = 1 },
  @{ Rel = "Documents"; Depth = 2 },
  @{ Rel = "Pictures"; Depth = 1 },
  @{ Rel = "Movies"; Depth = 1 },
  @{ Rel = "Music"; Depth = 1 },
  @{ Rel = "Recordings"; Depth = 2 },
  @{ Rel = "Android/media/com.whatsapp/WhatsApp/Databases"; Depth = 1 },
  @{ Rel = "Android/media/com.whatsapp/WhatsApp/Backups"; Depth = 1 },
  @{ Rel = "Android/data/org.telegram.messenger/files"; Depth = 2 }
)
Write-Phase ("2/3 Comparando pastas importantes ({0})" -f $deepPairs.Count)
$scanIdx = 0
$scanSwAll = [Diagnostics.Stopwatch]::StartNew()
foreach ($pair in $deepPairs) {
  $scanIdx++
  Write-Step -Index $scanIdx -Total $deepPairs.Count -Message ("scan {0}" -f $pair.Rel) -Activity "Comparando (MTP)" -Stopwatch $scanSwAll
  $folder = Get-MtpFolderByRelPath -RootFolder $mtp.RootFolder -RelPath $pair.Rel
  if ($folder) {
    Walk-Compare -MtpFolder $folder -Rel $pair.Rel -MaxDepth $pair.Depth
  }
  else {
    Write-Host ("  (ausente no telefone)") -ForegroundColor DarkGray
  }
}
Write-StepDone -Activity "Comparando (MTP)"

Write-Phase ("3/3 Pendencias: {0}" -f $missingActions.Count)
$show = @($missingActions | Sort-Object Class, Rel)
$maxShow = 40
$show | Select-Object -First $maxShow | ForEach-Object {
  "  [{0,-11}] {1,-10} {2,-12} {3}" -f $_.Action, $_.Class, $_.SizeText, $_.Rel
}
if ($show.Count -gt $maxShow) {
  Write-Host ("  ... +{0} itens (ver relatorio JSON)" -f ($show.Count - $maxShow)) -ForegroundColor DarkGray
}

if ($DryRun) {
  Write-Host "`nDryRun: nenhuma copia feita." -ForegroundColor Yellow
}
else {
  $total = $missingActions.Count
  if ($total -eq 0) {
    Write-Host "Nada a copiar — backup ja esta alinhado." -ForegroundColor Green
  }
  $i = 0
  $copySw = [Diagnostics.Stopwatch]::StartNew()
  $verifyFailCount = 0
  foreach ($job in $missingActions) {
    $i++
    $destParent = Join-Path $destRoot ((Split-Path $job.Rel -Parent).Replace("/", [IO.Path]::DirectorySeparatorChar))
    if ([string]::IsNullOrWhiteSpace((Split-Path $job.Rel -Parent))) { $destParent = $destRoot }
    $sizeHint = if ($job.SizeText) { " ({0})" -f $job.SizeText } else { "" }
    Write-Step -Index $i -Total $total -Message ("copy {0}{1}" -f $job.Rel, $sizeHint) -Activity "Copiando (MTP)" -Stopwatch $copySw
    $itemSw = [Diagnostics.Stopwatch]::StartNew()
    $localTarget = Join-Path $destParent (Split-Path $job.Rel -Leaf)
    try {
      Copy-MtpItemToDisk -Shell $mtp.Shell -MtpItem $job.Item -DestDir $destParent -ExpectedName (Split-Path $job.Rel -Leaf) -IsFolder:$job.IsFolder | Out-Null
      # MTP nao expoe tamanho numerico confiavel; valida existe + nao vazio (arquivo)
      $verify = Test-CopiedFileIntegrity -LocalPath $localTarget -ExpectedBytes $null -IsDirectory:$job.IsFolder
      if (-not $verify.Ok) {
        $verifyFailCount++
        throw ("integridade {0} (local={1})" -f $verify.Reason, $(if ($null -ne $verify.LocalBytes) { Format-Bytes $verify.LocalBytes } else { "?" }))
      }
      $copied++
      $log.Add([PSCustomObject]@{
          path = $job.Rel; action = "copied"; class = $job.Class
          size = $job.SizeText; modified = $job.ModText; verified = $true; bytes = $verify.LocalBytes
        }) | Out-Null
      $vHint = if ($null -ne $verify.LocalBytes) { " verificado {0}" -f (Format-Bytes $verify.LocalBytes) } else { " verificado" }
      Write-Host ("  OK ({0}){1}" -f (Format-Elapsed $itemSw.Elapsed), $vHint) -ForegroundColor Green
    }
    catch {
      $log.Add([PSCustomObject]@{ path = $job.Rel; action = "error"; class = $job.Class; detail = "$_" }) | Out-Null
      Write-Host "  ERRO: $_" -ForegroundColor Red
    }
  }
  if ($total -gt 0) {
    Write-Host ("Resumo MTP: {0} ok (verificados), falhas integridade={1}" -f $copied, $verifyFailCount) -ForegroundColor Cyan
  }
  Write-StepDone -Activity "Copiando (MTP)"
}

$stamp = Get-Date -Format "yyyy-MM-dd-HHmmss"
$reportPath = Join-Path $reportsDir "backup-mtp-$safeName-$stamp.json"
[PSCustomObject]@{
  timestamp = (Get-Date).ToString("o")
  phone     = $mtp.PhoneName
  device    = $safeName
  dryRun    = [bool]$DryRun
  pending   = @($missingActions | Select-Object Rel, Class, Action, SizeText, ModText)
  log       = $log
  copied    = $copied
  skipped   = $skipped
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $reportPath -Encoding UTF8

Write-Host "`nRelatorio: $reportPath"
Write-Host ("Copied={0} SkippedPolicy={1} PendingListed={2}" -f $copied, $skipped, $missingActions.Count)

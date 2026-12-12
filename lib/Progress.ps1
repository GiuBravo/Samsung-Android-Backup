# Shared progress helpers for backup scripts
# Write-Progress (barra) + linhas no console para saber se ainda esta rodando e quanto falta.

$script:ProgressLastHostWrite = [datetime]::MinValue
$script:ProgressHostMinIntervalSec = 4

function Format-Elapsed([TimeSpan]$Elapsed) {
  if ($Elapsed.TotalHours -ge 1) {
    return ("{0:hh\:mm\:ss}" -f $Elapsed)
  }
  return ("{0:mm\:ss}" -f $Elapsed)
}

function Format-Eta {
  param(
    [TimeSpan]$Elapsed,
    [int]$Done,
    [int]$Total
  )
  if ($Done -le 0 -or $Total -le $Done -or $Elapsed.TotalSeconds -lt 2) {
    return "?"
  }
  $secPerItem = $Elapsed.TotalSeconds / $Done
  $remainSec = $secPerItem * ($Total - $Done)
  return (Format-Elapsed ([TimeSpan]::FromSeconds([math]::Max(0, $remainSec))))
}

function Format-Bytes([long]$Bytes) {
  if ($Bytes -ge 1GB) { return ("{0:N2} GB" -f ($Bytes / 1GB)) }
  if ($Bytes -ge 1MB) { return ("{0:N1} MB" -f ($Bytes / 1MB)) }
  if ($Bytes -ge 1KB) { return ("{0:N0} KB" -f ($Bytes / 1KB)) }
  return ("{0} B" -f $Bytes)
}

function Get-SizeFromDetailText {
  param([string]$Detail)
  if ([string]::IsNullOrWhiteSpace($Detail)) { return $null }
  if ($Detail -match '(?i)(?:remoteSize|size)=(\d+)') { return [int64]$Matches[1] }
  return $null
}

function Test-CopiedFileIntegrity {
  <#
  .SYNOPSIS
    Validacao rapida pos-copia: existe + tamanho (sem hash).
  #>
  param(
    [Parameter(Mandatory)][string]$LocalPath,
    [Nullable[int64]]$ExpectedBytes,
    [switch]$IsDirectory,
    [switch]$AllowEmpty
  )
  if (-not (Test-Path -LiteralPath $LocalPath)) {
    return [PSCustomObject]@{
      Ok = $false; Reason = 'missing'; LocalBytes = $null; ExpectedBytes = $ExpectedBytes
    }
  }
  $item = Get-Item -LiteralPath $LocalPath -Force
  if ($IsDirectory -or $item.PSIsContainer) {
    return [PSCustomObject]@{
      Ok = $true; Reason = 'dir-exists'; LocalBytes = $null; ExpectedBytes = $ExpectedBytes
    }
  }
  $len = [int64]$item.Length
  if ($null -ne $ExpectedBytes -and $ExpectedBytes -ge 0) {
    if ($len -ne [int64]$ExpectedBytes) {
      return [PSCustomObject]@{
        Ok = $false; Reason = 'size-mismatch'; LocalBytes = $len; ExpectedBytes = [int64]$ExpectedBytes
      }
    }
  }
  elseif (-not $AllowEmpty -and $len -le 0) {
    return [PSCustomObject]@{
      Ok = $false; Reason = 'empty'; LocalBytes = $len; ExpectedBytes = $ExpectedBytes
    }
  }
  return [PSCustomObject]@{
    Ok = $true; Reason = 'ok'; LocalBytes = $len; ExpectedBytes = $ExpectedBytes
  }
}

function Write-HostHeartbeat {
  param(
    [string]$Message,
    [ConsoleColor]$Color = 'DarkCyan',
    [switch]$Force
  )
  $now = Get-Date
  if (-not $Force -and ($now - $script:ProgressLastHostWrite).TotalSeconds -lt $script:ProgressHostMinIntervalSec) {
    return
  }
  $script:ProgressLastHostWrite = $now
  Write-Host ("  .. {0}" -f $Message) -ForegroundColor $Color
}

function Write-Phase {
  param([string]$Title)
  Write-Host ""
  Write-Host ("==> {0}" -f $Title) -ForegroundColor Yellow
}

function Write-Heartbeat {
  param(
    [string]$Activity = "Backup Android",
    [string]$Status = "trabalhando...",
    [int]$PercentComplete = -1,
    [switch]$ForceHost
  )
  if ($PercentComplete -ge 0) {
    Write-Progress -Activity $Activity -Status $Status -PercentComplete ([math]::Min(100, $PercentComplete))
  }
  else {
    Write-Progress -Activity $Activity -Status $Status
  }
  $msg = if ($PercentComplete -ge 0) {
    ("{0} | {1} ({2}%)" -f $Activity, $Status, [math]::Min(100, $PercentComplete))
  }
  else {
    ("{0} | {1}" -f $Activity, $Status)
  }
  Write-HostHeartbeat -Message $msg -Force:$ForceHost
}

function Write-Step {
  param(
    [int]$Index,
    [int]$Total,
    [string]$Message,
    [string]$Activity = "Backup Android",
    [Diagnostics.Stopwatch]$Stopwatch
  )
  $pct = if ($Total -gt 0) { [math]::Min(100, [int](($Index * 100.0) / $Total)) } else { 0 }
  $extra = ""
  if ($Stopwatch -and $Total -gt 0) {
    $done = [math]::Max(0, $Index - 1)
    $eta = Format-Eta -Elapsed $Stopwatch.Elapsed -Done $done -Total $Total
    $restam = [math]::Max(0, $Total - $Index)
    $extra = (" | {0} decorrido | ETA ~{1} | restam {2}" -f (Format-Elapsed $Stopwatch.Elapsed), $eta, $restam)
  }
  $status = ("[{0}/{1}] {2}{3}" -f $Index, $Total, $Message, $extra)
  Write-Progress -Activity $Activity -Status $status -PercentComplete $pct
  Write-Host ("[{0}/{1}] ({2,3}%) {3}{4}" -f $Index, $Total, $pct, $Message, $extra) -ForegroundColor Cyan
  $script:ProgressLastHostWrite = Get-Date
}

function Write-StepDone {
  param([string]$Activity = "Backup Android")
  Write-Progress -Activity $Activity -Completed
}

function Invoke-WithConsoleHeartbeat {
  <#
  .SYNOPSIS
    Executa um ScriptBlock bloqueante enquanto imprime heartbeat no console.
  #>
  param(
    [Parameter(Mandatory)][scriptblock]$Work,
    [object[]]$ArgumentList = @(),
    [string]$Activity = "Backup Android",
    [string]$Status = "trabalhando...",
    [int]$IntervalSec = 5
  )
  $rs = [runspacefactory]::CreateRunspace()
  $rs.Open()
  $ps = [powershell]::Create()
  $ps.Runspace = $rs
  [void]$ps.AddScript($Work)
  foreach ($a in $ArgumentList) { [void]$ps.AddArgument($a) }

  $handle = $ps.BeginInvoke()
  $sw = [Diagnostics.Stopwatch]::StartNew()
  Write-Heartbeat -Activity $Activity -Status $Status -ForceHost
  try {
    while (-not $handle.IsCompleted) {
      Start-Sleep -Seconds ([math]::Max(1, $IntervalSec))
      Write-Heartbeat -Activity $Activity -Status ("{0} ({1})" -f $Status, (Format-Elapsed $sw.Elapsed)) -ForceHost
    }
    $result = $ps.EndInvoke($handle)
    if ($ps.Streams.Error.Count -gt 0) {
      $errText = ($ps.Streams.Error | ForEach-Object { "$_" }) -join "; "
      throw "Falha em operacao longa: $errText"
    }
    return $result
  }
  finally {
    $ps.Dispose()
    $rs.Dispose()
  }
}

function Invoke-RobocopyWithProgress {
  <#
  .SYNOPSIS
    Roda robocopy e imprime progresso no console (%, tempo decorrido) em vez de ficar mudo.
  #>
  param(
    [Parameter(Mandatory)][string[]]$ArgumentList,
    [string]$Activity = "Sync",
    [string]$Label = "robocopy",
    [int]$IntervalSec = 5
  )
  # /NP esconde % — remover se vier no args
  $argsNoNp = @($ArgumentList | Where-Object { $_ -notin @('/NP', '/np', '/Np') })
  # Start-Process junta args com espaco; aspas obrigatorias em caminhos com espaco
  $argLine = (
    $argsNoNp | ForEach-Object {
      $a = "$_"
      if ($a -match '[\s"]') { '"' + ($a -replace '"', '""') + '"' } else { $a }
    }
  ) -join ' '

  $outFile = [IO.Path]::GetTempFileName()
  $errFile = [IO.Path]::GetTempFileName()
  $sw = [Diagnostics.Stopwatch]::StartNew()
  Write-Heartbeat -Activity $Activity -Status $Label -ForceHost

  try {
    $p = Start-Process -FilePath "robocopy.exe" -ArgumentList $argLine `
      -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile

    while (-not $p.HasExited) {
      Start-Sleep -Seconds ([math]::Max(1, $IntervalSec))
      $pctHint = $null
      try {
        $tail = @(Get-Content -LiteralPath $outFile -Tail 8 -ErrorAction SilentlyContinue)
        foreach ($line in $tail) {
          if ("$line" -match '([\d.]+)\s*%') { $pctHint = $Matches[1] }
        }
      }
      catch { }
      $status = if ($pctHint) {
        ("{0} — arquivo atual {1}% ({2})" -f $Label, $pctHint, (Format-Elapsed $sw.Elapsed))
      }
      else {
        ("{0} — em andamento ({1})" -f $Label, (Format-Elapsed $sw.Elapsed))
      }
      Write-Heartbeat -Activity $Activity -Status $status -ForceHost
    }

    # garantir exit code
    if (-not $p.HasExited) { $p.WaitForExit() }
    $code = [int]$p.ExitCode
    $output = @()
    try { $output = @(Get-Content -LiteralPath $outFile -ErrorAction SilentlyContinue) } catch { }
    try { $output += @(Get-Content -LiteralPath $errFile -ErrorAction SilentlyContinue) } catch { }
    return [PSCustomObject]@{ ExitCode = $code; Output = @($output | ForEach-Object { "$_" }) }
  }
  finally {
    Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
  }
}

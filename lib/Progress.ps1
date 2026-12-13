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

function Format-Rate([double]$BytesPerSec) {
  if ($BytesPerSec -le 0) { return "?" }
  if ($BytesPerSec -ge 1GB) { return ("{0:N2} GB/s" -f ($BytesPerSec / 1GB)) }
  if ($BytesPerSec -ge 1MB) { return ("{0:N1} MB/s" -f ($BytesPerSec / 1MB)) }
  if ($BytesPerSec -ge 1KB) { return ("{0:N0} KB/s" -f ($BytesPerSec / 1KB)) }
  return ("{0:N0} B/s" -f $BytesPerSec)
}

function Format-EtaFromBytes {
  param(
    [TimeSpan]$Elapsed,
    [long]$DoneBytes,
    [long]$TotalBytes
  )
  if ($DoneBytes -le 0 -or $TotalBytes -le $DoneBytes -or $Elapsed.TotalSeconds -lt 2) {
    return "?"
  }
  $bps = $DoneBytes / $Elapsed.TotalSeconds
  if ($bps -le 0) { return "?" }
  $remainSec = ($TotalBytes - $DoneBytes) / $bps
  return (Format-Elapsed ([TimeSpan]::FromSeconds([math]::Max(0, $remainSec))))
}

function Get-PathFreeBytes([string]$Path) {
  try {
    $full = [IO.Path]::GetFullPath($Path)
    $root = [IO.Path]::GetPathRoot($full)
    if ([string]::IsNullOrWhiteSpace($root)) { return $null }
    $drive = Get-PSDrive -Name $root.TrimEnd('\').TrimEnd(':') -PSProvider FileSystem -ErrorAction SilentlyContinue
    if ($drive -and $null -ne $drive.Free) { return [int64]$drive.Free }
  }
  catch { }
  return $null
}

function ConvertFrom-RobocopySizeToken {
  param([string]$Token)
  if ([string]::IsNullOrWhiteSpace($Token)) { return $null }
  $t = $Token.Trim() -replace ',', '.'
  if ($t -match '^(?i)([\d.]+)\s*([kmg])?$') {
    $n = [double]$Matches[1]
    $unit = if ($Matches[2]) { $Matches[2].ToLowerInvariant() } else { '' }
    switch ($unit) {
      'k' { return [int64]($n * 1KB) }
      'm' { return [int64]($n * 1MB) }
      'g' { return [int64]($n * 1GB) }
      default { return [int64]$n }
    }
  }
  return $null
}

function Get-RobocopyCopyPlan {
  <#
  .SYNOPSIS
    Dry-run rapido (/L) para saber quantos arquivos/bytes o robocopy pretende copiar.
  #>
  param(
    [Parameter(Mandatory)][string[]]$ArgumentList,
    [string]$Activity = "Sync",
    [string]$Label = "planejando"
  )
  $outFile = Join-Path ([IO.Path]::GetTempPath()) ("robocopy-plan-{0}.log" -f [guid]::NewGuid().ToString('N'))
  $nullOut = [IO.Path]::GetTempFileName()
  $nullErr = [IO.Path]::GetTempFileName()
  try {
    $planArgs = [System.Collections.Generic.List[string]]::new()
    foreach ($a in $ArgumentList) {
      if ($a -match '(?i)^/(LOG|TEE|NP|NFL|NDL|NJH|NJS|NC|NS|BYTES|L)([:+].*)?$') { continue }
      [void]$planArgs.Add($a)
    }
    foreach ($extra in @('/L', '/BYTES', '/NJH', '/NDL', '/NFL', '/NC', '/NS', '/NP', "/LOG:$outFile")) {
      [void]$planArgs.Add($extra)
    }
    $argLine = (
      $planArgs | ForEach-Object {
        $a = "$_"
        if ($a -match '[\s"]') { '"' + ($a -replace '"', '""') + '"' } else { $a }
      }
    ) -join ' '

    Write-Heartbeat -Activity $Activity -Status ("{0} — medindo o que falta..." -f $Label) -ForceHost
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath "robocopy.exe" -ArgumentList $argLine -NoNewWindow -PassThru `
      -RedirectStandardOutput $nullOut -RedirectStandardError $nullErr
    while (-not $p.HasExited) {
      Start-Sleep -Seconds 5
      Write-Heartbeat -Activity $Activity -Status ("{0} — medindo o que falta ({1})" -f $Label, (Format-Elapsed $sw.Elapsed)) -ForceHost
    }
    $text = @(Get-Content -LiteralPath $outFile -Encoding Default -ErrorAction SilentlyContinue)
    $files = 0
    $bytes = [int64]0
    foreach ($line in $text) {
      # Coluna "Copiada/Copied" = 2a (Total Copied Skipped ...) — EN ou PT-BR
      if ("$line" -match '(?i)^\s*(?:Files|Arquivos)\s*:\s*(.*)$') {
        $cols = @([regex]::Matches($Matches[1], '[\d]+') | ForEach-Object { [int]$_.Value })
        if ($cols.Count -ge 2) { $files = $cols[1] }
      }
      elseif ("$line" -match '(?i)^\s*Bytes\s*:\s*(.*)$') {
        $cols = @([regex]::Matches($Matches[1], '[\d]+') | ForEach-Object { [int64]$_.Value })
        if ($cols.Count -ge 2) { $bytes = $cols[1] }
      }
    }
    return [PSCustomObject]@{
      FilesToCopy = $files
      BytesToCopy = $bytes
      ExitCode    = [int]$p.ExitCode
    }
  }
  finally {
    Remove-Item -LiteralPath $outFile, $nullOut, $nullErr -Force -ErrorAction SilentlyContinue
  }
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

function Update-RobocopyProgressState {
  <#
  .SYNOPSIS
    Le novas linhas do /LOG do robocopy e atualiza o hashtable de estado.
  #>
  param(
    [Parameter(Mandatory)]$State,
    [Parameter(Mandatory)][string]$OutFile,
    [Parameter(Mandatory)][string]$FileLineRe
  )
  if (-not (Test-Path -LiteralPath $OutFile)) { return }
  try {
    $fs = [IO.File]::Open($OutFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
      if ($fs.Length -le [int64]$State.ReadPos) { return }
      $fs.Position = [int64]$State.ReadPos
      $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::Default, $true, 4096, $true)
      try {
        $chunk = $sr.ReadToEnd()
        $State.ReadPos = $fs.Position
      }
      finally { $sr.Dispose() }
    }
    finally { $fs.Dispose() }
  }
  catch { return }

  $text = [string]$State.Partial + $chunk
  $lines = [regex]::Split($text, '\r\n|\n|\r')
  if ($text -match '(\r\n|\n|\r)$') {
    $State.Partial = ""
  }
  else {
    $State.Partial = $lines[-1]
    if ($lines.Count -le 1) { $lines = @() }
    else { $lines = $lines[0..($lines.Count - 2)] }
  }

  foreach ($line in $lines) {
    $s = "$line"
    if ($s -match $FileLineRe) {
      if ([int64]$State.PendingSize -gt 0) {
        $State.BytesCommitted = [int64]$State.BytesCommitted + [int64]$State.PendingSize
        $State.PendingSize = [int64]0
      }
      $sz = ConvertFrom-RobocopySizeToken ($Matches[1] -replace '\s+', '')
      if ($null -eq $sz) { $sz = ConvertFrom-RobocopySizeToken $Matches[1] }
      $name = ($Matches[2] -replace '^\s+|\s+$', '')
      if ($name) {
        $State.FilesDone = [int]$State.FilesDone + 1
        $State.PendingSize = if ($null -ne $sz -and $sz -gt 0) { [int64]$sz } else { [int64]0 }
        $State.CurrentSize = [int64]$State.PendingSize
        $leaf = Split-Path -Leaf $name
        $State.CurrentFile = if ($leaf) { $leaf } else { $name }
        $State.CurrentPct = $null
      }
    }
    elseif ($s -match '^\s*([\d.]+)\s*%') {
      $State.CurrentPct = $Matches[1]
      if ([double]$State.CurrentPct -ge 100 -and [int64]$State.PendingSize -gt 0) {
        $State.BytesCommitted = [int64]$State.BytesCommitted + [int64]$State.PendingSize
        $State.PendingSize = [int64]0
        $State.CurrentPct = '100'
      }
    }
  }
}

function Invoke-RobocopyWithProgress {
  <#
  .SYNOPSIS
    Roda robocopy gravando /LOG (sem pipe buffered) e imprime progresso rico no console.
  #>
  param(
    [Parameter(Mandatory)][string[]]$ArgumentList,
    [string]$Activity = "Sync",
    [string]$Label = "robocopy",
    [int]$IntervalSec = 5,
    [Nullable[int]]$ExpectedFiles,
    [Nullable[int64]]$ExpectedBytes,
    [string]$DestPath
  )
  # Remover flags que atrapalham progresso / log proprio
  $clean = [System.Collections.Generic.List[string]]::new()
  foreach ($a in $ArgumentList) {
    if ($a -match '(?i)^/(NP|NFL|LOG|TEE)([:+].*)?$') { continue }
    [void]$clean.Add($a)
  }

  $outFile = Join-Path ([IO.Path]::GetTempPath()) ("robocopy-progress-{0}.log" -f [guid]::NewGuid().ToString('N'))
  [void]$clean.Add("/LOG:$outFile")

  $argLine = (
    $clean | ForEach-Object {
      $a = "$_"
      if ($a -match '[\s"]') { '"' + ($a -replace '"', '""') + '"' } else { $a }
    }
  ) -join ' '

  $sw = [Diagnostics.Stopwatch]::StartNew()
  $st = @{
    ReadPos        = [int64]0
    Partial        = ""
    FilesDone      = 0
    BytesCommitted = [int64]0
    PendingSize    = [int64]0
    CurrentFile    = $null
    CurrentPct     = $null
    CurrentSize    = [int64]0
  }
  $lastFreeCheck = [datetime]::MinValue
  $freeHint = $null
  if ($DestPath) {
    $free = Get-PathFreeBytes $DestPath
    if ($null -ne $free) { $freeHint = Format-Bytes $free }
  }

  $expectTxt = ""
  if (($null -ne $ExpectedFiles -and $ExpectedFiles -gt 0) -or ($null -ne $ExpectedBytes -and $ExpectedBytes -gt 0)) {
    $parts = @()
    if ($null -ne $ExpectedFiles -and $ExpectedFiles -gt 0) { $parts += ("{0} arq" -f $ExpectedFiles) }
    if ($null -ne $ExpectedBytes -and $ExpectedBytes -gt 0) { $parts += (Format-Bytes $ExpectedBytes) }
    $expectTxt = " | plano: " + ($parts -join ', ')
  }
  $startStatus = ("{0}{1}" -f $Label, $expectTxt)
  if ($freeHint) { $startStatus += (" | livre {0}" -f $freeHint) }
  Write-Heartbeat -Activity $Activity -Status $startStatus -ForceHost

  # EN + PT-BR (Novo Arquivo, Mais recente, ...)
  $fileLineRe = '(?i)^\s*(?:\*EXTRA File|New\s+File|Newer|Older|Modified|Novo\s+Arquivo|Mais\s+recente|Mais\s+antigo|Modificado)\s+([\d\.,]+(?:\s*[kmg])?)\s+(.+?)\s*$'
  $p = $null
  try {
    # Process .NET: Start-Process + Redirect perde ExitCode do robocopy
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'robocopy.exe'
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($psi)
    # Drenar stdout/err em background (mensagem "Arquivo de Log") para nao bloquear
    $stdoutTask = $p.StandardOutput.ReadToEndAsync()
    $stderrTask = $p.StandardError.ReadToEndAsync()

    while (-not $p.HasExited) {
      Start-Sleep -Seconds ([math]::Max(1, $IntervalSec))
      Update-RobocopyProgressState -State $st -OutFile $outFile -FileLineRe $fileLineRe

      $parts = [System.Collections.Generic.List[string]]::new()
      [void]$parts.Add($Label)
      if ($st.CurrentFile) {
        $fileBit = [string]$st.CurrentFile
        if ($null -ne $st.CurrentPct) { $fileBit += (" {0}%" -f $st.CurrentPct) }
        elseif ([int64]$st.CurrentSize -gt 0) { $fileBit += (" ({0})" -f (Format-Bytes ([int64]$st.CurrentSize))) }
        [void]$parts.Add($fileBit)
      }

      if ($null -ne $ExpectedFiles -and $ExpectedFiles -gt 0) {
        $left = [math]::Max(0, $ExpectedFiles - [int]$st.FilesDone)
        [void]$parts.Add(("{0}/{1} arq (faltam {2})" -f $st.FilesDone, $ExpectedFiles, $left))
      }
      elseif ([int]$st.FilesDone -gt 0) {
        [void]$parts.Add(("{0} arq" -f $st.FilesDone))
      }

      $frac = 0.0
      if ($null -ne $st.CurrentPct) {
        $frac = [math]::Min(1.0, [double]$st.CurrentPct / 100.0)
      }
      $bytesDone = [int64]([int64]$st.BytesCommitted + [math]::Round([int64]$st.PendingSize * $frac))
      if ($null -ne $ExpectedBytes -and $ExpectedBytes -gt 0) {
        $shown = [math]::Min($bytesDone, [int64]$ExpectedBytes)
        [void]$parts.Add(("{0}/{1}" -f (Format-Bytes $shown), (Format-Bytes $ExpectedBytes)))
      }
      elseif ($bytesDone -gt 0) {
        [void]$parts.Add((Format-Bytes $bytesDone))
      }

      if ($bytesDone -gt 0 -and $sw.Elapsed.TotalSeconds -ge 2) {
        [void]$parts.Add((Format-Rate ($bytesDone / $sw.Elapsed.TotalSeconds)))
      }

      [void]$parts.Add((Format-Elapsed $sw.Elapsed))

      if ($null -ne $ExpectedBytes -and $ExpectedBytes -gt 0 -and $bytesDone -gt 0) {
        [void]$parts.Add(("ETA ~{0}" -f (Format-EtaFromBytes -Elapsed $sw.Elapsed -DoneBytes $bytesDone -TotalBytes $ExpectedBytes)))
      }
      elseif ($null -ne $ExpectedFiles -and $ExpectedFiles -gt 0 -and [int]$st.FilesDone -gt 0) {
        [void]$parts.Add(("ETA ~{0}" -f (Format-Eta -Elapsed $sw.Elapsed -Done ([int]$st.FilesDone) -Total $ExpectedFiles)))
      }

      if ($DestPath -and ((Get-Date) - $lastFreeCheck).TotalSeconds -ge 30) {
        $free = Get-PathFreeBytes $DestPath
        if ($null -ne $free) { [void]$parts.Add(("livre {0}" -f (Format-Bytes $free))) }
        $lastFreeCheck = Get-Date
      }

      $pctComplete = -1
      if ($null -ne $ExpectedBytes -and $ExpectedBytes -gt 0 -and $bytesDone -gt 0) {
        $pctComplete = [math]::Min(99, [int](($bytesDone * 100.0) / $ExpectedBytes))
      }
      elseif ($null -ne $ExpectedFiles -and $ExpectedFiles -gt 0 -and [int]$st.FilesDone -gt 0) {
        $pctComplete = [math]::Min(99, [int](([int]$st.FilesDone * 100.0) / $ExpectedFiles))
      }

      Write-Heartbeat -Activity $Activity -Status ($parts -join ' | ') -PercentComplete $pctComplete -ForceHost
    }

    $p.WaitForExit()
    try { [void]$stdoutTask.Result } catch { }
    try { [void]$stderrTask.Result } catch { }
    # Consumir o restante do log (copias rapidas podem terminar antes do 1o heartbeat)
    Update-RobocopyProgressState -State $st -OutFile $outFile -FileLineRe $fileLineRe
    $code = [int]$p.ExitCode
    if ([int64]$st.PendingSize -gt 0) {
      $st.BytesCommitted = [int64]$st.BytesCommitted + [int64]$st.PendingSize
      $st.PendingSize = [int64]0
    }
    $bytesDone = [int64]$st.BytesCommitted
    $output = @()
    try { $output = @(Get-Content -LiteralPath $outFile -Encoding Default -ErrorAction SilentlyContinue) } catch { }

    $summary = ("{0} — concluido ({1})" -f $Label, (Format-Elapsed $sw.Elapsed))
    if ([int]$st.FilesDone -gt 0) { $summary += (" | {0} arq" -f $st.FilesDone) }
    if ($bytesDone -gt 0) { $summary += (" | {0}" -f (Format-Bytes $bytesDone)) }
    if ($bytesDone -gt 0 -and $sw.Elapsed.TotalSeconds -ge 1) {
      $summary += (" | media {0}" -f (Format-Rate ($bytesDone / $sw.Elapsed.TotalSeconds)))
    }
    Write-Heartbeat -Activity $Activity -Status $summary -PercentComplete 100 -ForceHost

    return [PSCustomObject]@{
      ExitCode   = $code
      Output     = @($output | ForEach-Object { "$_" })
      FilesSeen  = [int]$st.FilesDone
      BytesSeen  = $bytesDone
      ElapsedSec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    }
  }
  finally {
    if ($null -ne $p) { try { $p.Dispose() } catch { } }
    Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
  }
}

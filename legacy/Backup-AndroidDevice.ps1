# LEGADO — use: .\Backup-Android.ps1 Backup -Source <caminho> -DeviceName <nome>
Write-Host "Atalho legado -> Backup-Android.ps1 / lib\Backup-FromDisk.ps1" -ForegroundColor Yellow
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
& (Join-Path $here "lib\Backup-FromDisk.ps1") @args

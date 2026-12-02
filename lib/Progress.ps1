# Shared progress helpers for backup scripts

function Write-Step {
  param(
    [int]$Index,
    [int]$Total,
    [string]$Message,
    [string]$Activity = "Backup Android"
  )
  $pct = if ($Total -gt 0) { [math]::Min(100, [int](($Index * 100.0) / $Total)) } else { 0 }
  Write-Progress -Activity $Activity -Status ("[{0}/{1}] {2}" -f $Index, $Total, $Message) -PercentComplete $pct
  Write-Host ("[{0}/{1}] ({2,3}%) {3}" -f $Index, $Total, $pct, $Message) -ForegroundColor Cyan
}

function Write-StepDone {
  param([string]$Activity = "Backup Android")
  Write-Progress -Activity $Activity -Completed
}

function Write-Phase {
  param([string]$Title)
  Write-Host ""
  Write-Host ("==> {0}" -f $Title) -ForegroundColor Yellow
}

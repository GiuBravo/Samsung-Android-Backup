# Shared classification helpers for Samsung Android backups.
# Dot-source: . "$PSScriptRoot\Backup-Rules.ps1"

function Import-AndroidBackupRules {
  param(
    [Parameter(Mandatory)][string]$RulesPath
  )
  if (-not (Test-Path -LiteralPath $RulesPath)) {
    throw "Regras nao encontradas: $RulesPath"
  }
  return (Get-Content -LiteralPath $RulesPath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Get-AndroidPackageClass {
  param(
    [Parameter(Mandatory)]$Rules,
    [Parameter(Mandatory)][string]$PackageName
  )
  foreach ($rule in $Rules.pathRules) {
    if ($rule.match -eq "package" -and $rule.packages) {
      if ($rule.packages -contains $PackageName) { return [string]$rule.class }
    }
    if ($rule.match -eq "packagePrefix" -and $rule.prefixes) {
      foreach ($p in $rule.prefixes) {
        if ($PackageName.StartsWith($p, [StringComparison]::OrdinalIgnoreCase)) {
          return [string]$rule.class
        }
      }
    }
  }
  return $null
}

function Get-AndroidPathClass {
  param(
    [Parameter(Mandatory)]$Rules,
    [Parameter(Mandatory)][string]$RelPath,
    [string]$PackageName
  )
  $norm = $RelPath.Replace("\", "/")

  if ($norm -match "(?i)^Android/data/org\.telegram\.messenger/cache") { return "descartavel" }
  if ($norm -match "(?i)^Android/data/org\.telegram\.messenger/files") { return "importante" }
  if ($norm -match "(?i)(^|/)com\.whatsapp(/|$)") {
    $pkgClass = Get-AndroidPackageClass -Rules $Rules -PackageName "com.whatsapp"
    if ($pkgClass) { return $pkgClass }
    return "critico"
  }
  if ($norm -match "(?i)^Android/\.Trash") { return "descartavel" }
  if ($norm -match "(?i)^Android/obb(/|$)") { return "rebaixavel" }
  if ($norm -match "(?i)(^|/)cache(/|$)" ) {
    if ($norm -match "(?i)^Android/data/") { return "descartavel" }
  }
  if ($norm -match "(?i)(^|/)\.thumbnails(/|$)") { return "descartavel" }

  foreach ($top in @("DCIM", "Documents", "Pictures", "Recordings", "WhatsApp")) {
    if ($norm -eq $top -or $norm.StartsWith("$top/", [StringComparison]::OrdinalIgnoreCase)) {
      return "critico"
    }
  }
  foreach ($top in @("Music", "Movies", "Download", "Books", "Audiobooks")) {
    if ($norm -eq $top -or $norm.StartsWith("$top/", [StringComparison]::OrdinalIgnoreCase)) {
      return "importante"
    }
  }

  if ($Rules.topLevelDefaults) {
    $first = ($norm -split "/")[0]
    $prop = $Rules.topLevelDefaults.PSObject.Properties[$first]
    if ($prop -and $prop.Value -ne "evaluate_children") {
      return [string]$prop.Value
    }
  }

  if ($PackageName) {
    $pc = Get-AndroidPackageClass -Rules $Rules -PackageName $PackageName
    if ($pc) { return $pc }
  }

  # Unknown under Android/data = review; other Android/media = keep; other Android = review
  if ($norm -match "(?i)^Android/data/") { return "verificar" }
  if ($norm -match "(?i)^Android/media/") { return "importante" }
  if ($norm -match "(?i)^Android/") { return "verificar" }

  # Loose junk at storage root
  if ($norm -match "(?i)^(Thumbs\.db|desktop\.ini|\.DS_Store)$") { return "descartavel" }

  # Any other top-level folder/file on a phone is usually user content -> copy
  # (ex.: Musicas, Audios, CamScanner, Apk, Imagens, backups locais)
  return "importante"
}

function Test-AndroidStorageRoot {
  param([Parameter(Mandatory)][string]$Path)
  if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }
  $markers = @("DCIM", "Android", "Download", "Pictures", "Music", "Movies", "Documents")
  foreach ($m in $markers) {
    if (Test-Path -LiteralPath (Join-Path $Path $m)) { return $true }
  }
  return $false
}

function Get-AndroidBackupBehavior {
  param(
    [Parameter(Mandatory)]$Rules,
    [Parameter(Mandatory)][string]$Class,
    [switch]$IncludeRebaixavel,
    [switch]$IncludeVerificar,
    [string[]]$AlwaysCopyEvenIfRebaixavel = @()
  )
  switch ($Class) {
    "descartavel" { return "skip" }
    "rebaixavel" {
      if ($IncludeRebaixavel) { return "copy" }
      return "skip"
    }
    "importante" { return "copy" }
    "critico" { return "copy_history" }
    "verificar" {
      if ($IncludeVerificar) { return "copy" }
      return "skip_review"
    }
    default { return "skip_review" }
  }
}

function New-SafeDeviceFolderName {
  param([Parameter(Mandatory)][string]$Name)
  $invalid = [IO.Path]::GetInvalidFileNameChars()
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $Name.ToCharArray()) {
    if ($invalid -contains $ch) { [void]$sb.Append("_") }
    else { [void]$sb.Append($ch) }
  }
  $clean = $sb.ToString().Trim().TrimEnd(".")
  if ([string]::IsNullOrWhiteSpace($clean)) { $clean = "Device-$(Get-Date -Format 'yyyyMMdd-HHmmss')" }
  return $clean
}

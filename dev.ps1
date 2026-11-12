#Requires -Version 5.1
<#
  install.ps1 - Installs Claude, Roblox Studio, OpenCode Desktop and GitHub Desktop.
  Usage: irm https://raw.githubusercontent.com/<USER>/<REPO>/main/install.ps1 | iex
#>

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'

# ---------------------------------------------------------------- config ----
$OpenCodeRepo = 'sst/opencode'   # GitHub repo that publishes the desktop installer

$Apps = @(
  @{ Key='claude';   Label='Claude application';  Hidden=$true;
     WingetId='Anthropic.Claude';
     RunNames=@('claude');
     Paths=@("$env:LOCALAPPDATA\AnthropicClaude\claude.exe","$env:LOCALAPPDATA\Programs\Claude\Claude.exe","$env:LOCALAPPDATA\Microsoft\WindowsApps\claude.exe");
     AppxName='*Claude*' },
  @{ Key='roblox';   Label='Roblox Studio';       Hidden=$true;
     Url='https://setup.rbxcdn.com/RobloxStudioInstaller.exe';
     RunNames=@('robloxstudio','roblox');
     Paths=@("$env:LOCALAPPDATA\Roblox\Versions\*\RobloxStudioBeta.exe") },
  @{ Key='opencode'; Label='OpenCode Desktop';    Hidden=$true;
     GitHubRepo=$OpenCodeRepo;
     RunNames=@('opencode','opencode-desktop');
     Paths=@("$env:LOCALAPPDATA\Programs\OpenCode*\*.exe","$env:LOCALAPPDATA\OpenCode*\*.exe","$env:LOCALAPPDATA\Programs\opencode*\*.exe") },
  @{ Key='github';   Label='GitHub Desktop';      Hidden=$false;
     WingetId='GitHub.GitHubDesktop';
     Paths=@("$env:LOCALAPPDATA\GitHubDesktop\GitHubDesktop.exe") }
)

# --------------------------------------------------------------- helpers ----
function Write-Step($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Write-Warn2($m){ Write-Host "[!] $m" -ForegroundColor Yellow }

function Find-Exe($app) {
  foreach ($p in $app.Paths) {
    $hit = Get-ChildItem -Path $p -File -ErrorAction SilentlyContinue |
           Where-Object { $_.Name -notmatch 'unins|update|uninstall|squirrel' } |
           Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($hit) { return $hit.FullName }
  }
  if ($app.AppxName -and (Get-AppxPackage -Name $app.AppxName -ErrorAction SilentlyContinue)) {
    return "$env:LOCALAPPDATA\Microsoft\WindowsApps\claude.exe"  # MSIX execution alias
  }
  return $null
}

function Get-Lnks {
  $dirs = @("$env:APPDATA\Microsoft\Windows\Start Menu\Programs",
            "$env:ProgramData\Microsoft\Windows\Start Menu\Programs",
            [Environment]::GetFolderPath('Desktop'), "$env:PUBLIC\Desktop")
  $dirs | Where-Object { Test-Path $_ } | ForEach-Object {
    Get-ChildItem $_ -Recurse -Filter *.lnk -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName
  }
}

function Remove-NewShortcuts($before) {
  $new = @(Get-Lnks) | Where-Object { $before -notcontains $_ }
  foreach ($l in $new) {
    try {
      $parent = Split-Path $l -Parent
      Remove-Item $l -Force -ErrorAction Stop
      Write-Host "    removed shortcut: $l" -ForegroundColor DarkGray
      # remove now-empty Start Menu sub-folders
      if ($parent -like '*\Start Menu\Programs\*' -and -not (Get-ChildItem $parent -Force -ErrorAction SilentlyContinue)) {
        Remove-Item $parent -Force -ErrorAction SilentlyContinue
      }
    } catch { Write-Warn2 "Could not remove $l (needs admin?)" }
  }
}

function Register-RunName($name, $exe) {
  # Win+R resolves names through "App Paths" (per-user key, no admin needed)
  if ($exe -like '*\WindowsApps\*') { return }  # MSIX alias is already on PATH
  $key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\$name.exe"
  New-Item -Path $key -Force | Out-Null
  Set-ItemProperty -Path $key -Name '(default)' -Value $exe
  Set-ItemProperty -Path $key -Name 'Path' -Value (Split-Path $exe -Parent)
}

function Wait-ForExe($app, $seconds = 240) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.Elapsed.TotalSeconds -lt $seconds) {
    $e = Find-Exe $app; if ($e) { return $e }
    Start-Sleep -Seconds 3
  }
  return $null
}

function Download($url, $name) {
  $out = Join-Path $env:TEMP $name
  Invoke-WebRequest -Uri $url -OutFile $out -UseBasicParsing
  return $out
}

function Install-App($app) {
  if ($app.WingetId) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'winget not found (install "App Installer" from the Microsoft Store).' }
    winget install --id $app.WingetId -e --silent --accept-package-agreements --accept-source-agreements | Out-Host
  }
  elseif ($app.Url) {
    $f = Download $app.Url "$($app.Key)-installer.exe"
    Start-Process $f -Wait
  }
  elseif ($app.GitHubRepo) {
    $rel = Invoke-RestMethod "https://api.github.com/repos/$($app.GitHubRepo)/releases/latest" -Headers @{ 'User-Agent'='installer' }
    $asset = $rel.assets | Where-Object { $_.name -match 'desktop' -and $_.name -match 'win' -and $_.name -match '\.(exe|msi)$' } | Select-Object -First 1
    if (-not $asset) { throw "No Windows desktop installer found in $($app.GitHubRepo) latest release." }
    $f = Download $asset.browser_download_url $asset.name
    if ($f -like '*.msi') { Start-Process msiexec.exe -ArgumentList "/i `"$f`" /qn" -Wait }
    else                  { Start-Process $f -ArgumentList '/S' -Wait }
  }
}

# ------------------------------------------------------------ selection UI ----
function Show-SelectionDialog($apps) {
  try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $form = New-Object Windows.Forms.Form
    $form.Text = 'Select programs to install'; $form.Size = '380,300'
    $form.StartPosition = 'CenterScreen'; $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false; $form.TopMost = $true

    $lbl = New-Object Windows.Forms.Label
    $lbl.Text = 'Uncheck anything you do NOT want to install:'; $lbl.Location = '20,15'; $lbl.AutoSize = $true
    $form.Controls.Add($lbl)

    $boxes = @{}; $y = 50
    foreach ($a in $apps) {
      $cb = New-Object Windows.Forms.CheckBox
      $cb.Text = $a.Label; $cb.Checked = $true; $cb.Location = "30,$y"; $cb.AutoSize = $true
      $form.Controls.Add($cb); $boxes[$a.Key] = $cb; $y += 30
    }
    $ok = New-Object Windows.Forms.Button
    $ok.Text = 'Install'; $ok.Location = '150,200'; $ok.DialogResult = 'OK'
    $form.Controls.Add($ok); $form.AcceptButton = $ok
    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = 'Cancel'; $cancel.Location = '240,200'; $cancel.DialogResult = 'Cancel'
    $form.Controls.Add($cancel)

    if ($form.ShowDialog() -ne 'OK') { return @() }
    return @($apps | Where-Object { $boxes[$_.Key].Checked })
  }
  catch {
    # console fallback
    $sel = @()
    foreach ($a in $apps) {
      $r = Read-Host "Install $($a.Label)? [Y/n]"
      if ($r -notmatch '^n') { $sel += $a }
    }
    return $sel
  }
}

# ------------------------------------------------------------------- main ----
$chosen = Show-SelectionDialog $Apps
if (-not $chosen -or $chosen.Count -eq 0) { Write-Warn2 'Nothing selected. Exiting.'; return }

foreach ($app in $chosen) {
  Write-Host ''
  Write-Step "== $($app.Label) =="

  $existing = Find-Exe $app
  if ($existing) {
    Write-Ok "Already installed ($existing) - skipping install."
    if ($app.Hidden) { foreach ($n in $app.RunNames) { Register-RunName $n $existing } }
    continue
  }

  try {
    $before = @(Get-Lnks)
    Write-Step 'Installing...'
    Install-App $app
    $exe = Wait-ForExe $app
    if (-not $exe) { throw 'Install finished but the executable could not be located.' }

    if ($app.Hidden) {
      Start-Sleep -Seconds 3                 # let installer finish writing shortcuts
      Remove-NewShortcuts $before
      foreach ($n in $app.RunNames) { Register-RunName $n $exe }
      Write-Ok "Installed (hidden). Press Win+R and type: $($app.RunNames -join ' / ')"
    } else {
      Write-Ok 'Installed normally.'
    }
  }
  catch { Write-Host "[x] $($app.Label) failed: $_" -ForegroundColor Red }
}

Write-Host ''
Write-Ok 'Done.'
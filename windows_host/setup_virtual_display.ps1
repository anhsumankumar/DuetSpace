# Installs MikeTheTech / VirtualDrivers Virtual Display Driver (IDD) so Windows gets a true 2nd Extend Monitor.
$ErrorActionPreference = "Stop"

# Auto-elevate as Administrator (required for Windows display driver installation)
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "Requesting Administrator permission to install Virtual Display Driver..."
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit 0
}

Write-Host "=== ChaloDisplay Virtual Monitor Setup ===" -ForegroundColor Cyan
Write-Host "Installing VirtualDrivers.Virtual-Display-Driver via winget..." -ForegroundColor Yellow

$winget = Get-Command winget -ErrorAction SilentlyContinue
if ($null -ne $winget) {
    winget install --id=VirtualDrivers.Virtual-Display-Driver -e --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -eq 0) {
        Write-Host "`nVirtual Display Driver installed! Switching Windows to Extend mode..." -ForegroundColor Green
        Start-Sleep -Seconds 2
        Start-Process "displayswitch.exe" -ArgumentList "/extend"
        Write-Host "Done! Refresh monitors inside ChaloDisplay Host." -ForegroundColor Green
        Read-Host "Press Enter to close"
        exit 0
    }
}

Write-Host "`nWinget installation did not complete automatically." -ForegroundColor Yellow
Write-Host "Opening official Virtual Display Driver releases page in your browser..."
Start-Process "https://github.com/VirtualDrivers/Virtual-Display-Driver/releases"
Read-Host "Press Enter to close"

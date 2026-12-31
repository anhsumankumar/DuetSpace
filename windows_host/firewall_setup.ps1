# Adds Windows Firewall rules so phones on the same WiFi can discover and connect to ChaloDisplay.
$ErrorActionPreference = "Stop"

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit 0
}

Write-Host "Configuring Windows Firewall for ChaloDisplay (UDP 47890, TCP 47891)..." -ForegroundColor Cyan

Remove-NetFirewallRule -DisplayName "ChaloDisplay WiFi Discovery (UDP 47890)" -ErrorAction SilentlyContinue
Remove-NetFirewallRule -DisplayName "ChaloDisplay Video Stream (TCP 47891)" -ErrorAction SilentlyContinue

New-NetFirewallRule -DisplayName "ChaloDisplay WiFi Discovery (UDP 47890)" -Direction Inbound -Protocol UDP -LocalPort 47890 -Action Allow -Profile Any | Out-Null
New-NetFirewallRule -DisplayName "ChaloDisplay Video Stream (TCP 47891)" -Direction Inbound -Protocol TCP -LocalPort 47891 -Action Allow -Profile Any | Out-Null

Write-Host "Firewall rules added! Phones on the same WiFi can now connect." -ForegroundColor Green
Read-Host "Press Enter to close"

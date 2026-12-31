# Downloads & installs MikeTheTech's signed Virtual Display Driver (MttVDD) into C:\VirtualDisplayDriver
# so Windows creates a true 2nd extended monitor without winget user-scope conflicts.
$ErrorActionPreference = "Stop"

# Auto-elevate as Administrator (required to create ROOT\DISPLAY node and install driver)
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "Requesting Administrator permission to install Virtual Display Driver..." -ForegroundColor Yellow
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit 0
}

Write-Host "=== DuetSpace / ChaloDisplay Virtual Monitor Setup ===" -ForegroundColor Cyan

$VddDir = "C:\VirtualDisplayDriver"
$Arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "ARM64" } else { "x64" }
$AssetPattern = "VirtualDisplayDriver-$Arch.Driver.Only.zip"
$ZipPath = Join-Path $env:TEMP $AssetPattern

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Write-Host "Fetching latest Virtual Display Driver ($Arch) from GitHub..." -ForegroundColor Cyan
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/VirtualDrivers/Virtual-Display-Driver/releases/latest" -Headers @{ "User-Agent" = "DuetSpace-Setup" }
    $asset = $release.assets | Where-Object { $_.name -eq $AssetPattern } | Select-Object -First 1
    if ($null -eq $asset) {
        throw "Could not find asset $AssetPattern in release $($release.tag_name)"
    }

    Write-Host "Downloading $($asset.name) ($($release.tag_name))..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $ZipPath -UseBasicParsing

    New-Item -ItemType Directory -Force -Path $VddDir | Out-Null
    $ExtractTmp = Join-Path $env:TEMP "vdd_extract_tmp"
    if (Test-Path $ExtractTmp) { Remove-Item -Recurse -Force $ExtractTmp }
    Expand-Archive -Path $ZipPath -DestinationPath $ExtractTmp -Force

    # Copy driver binaries cleanly, preserving an existing vdd_settings.xml if user customized it
    Copy-Item (Join-Path $ExtractTmp "MttVDD.inf") $VddDir -Force
    Copy-Item (Join-Path $ExtractTmp "MttVDD.cat") $VddDir -Force
    Copy-Item (Join-Path $ExtractTmp "MttVDD.dll") $VddDir -Force
    $SettingsDest = Join-Path $VddDir "vdd_settings.xml"
    if (-not (Test-Path $SettingsDest)) {
        Copy-Item (Join-Path $ExtractTmp "vdd_settings.xml") $SettingsDest -Force
    }

    $InfPath = Join-Path $VddDir "MttVDD.inf"
    Write-Host "Adding signed MttVDD driver package to Windows Driver Store..." -ForegroundColor Cyan
    & pnputil.exe /add-driver $InfPath /install | Out-Host

    # Create ROOT\DISPLAY device node if not already present and bind MttVDD.inf
    $VddInstallerCs = @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class VddSetupHelper {
    private static readonly Guid DISPLAY_CLASS_GUID = new Guid("4D36E968-E325-11CE-BFC1-08002BE10318");
    private const uint DIGCF_PRESENT = 0x00000002;
    private const uint DICD_GENERATE_ID = 0x00000001;
    private const uint DIF_REGISTERDEVICE = 0x00000019;
    private const uint SPDRP_HARDWAREID = 0x00000001;
    private const uint INSTALLFLAG_FORCE = 0x00000001;

    [StructLayout(LayoutKind.Sequential)]
    private struct SP_DEVINFO_DATA {
        public uint cbSize;
        public Guid ClassGuid;
        public uint DevInst;
        public IntPtr Reserved;
    }

    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr SetupDiGetClassDevsW(
        ref Guid ClassGuid, string Enumerator, IntPtr hwndParent, uint Flags);

    [DllImport("setupapi.dll", SetLastError = true)]
    private static extern bool SetupDiEnumDeviceInfo(
        IntPtr DeviceInfoSet, uint MemberIndex, ref SP_DEVINFO_DATA DeviceInfoData);

    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool SetupDiGetDeviceRegistryPropertyW(
        IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData, uint Property,
        out uint PropertyRegDataType, byte[] PropertyBuffer, uint PropertyBufferSize, out uint RequiredSize);

    [DllImport("setupapi.dll", SetLastError = true)]
    private static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid ClassGuid, IntPtr hwndParent);

    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool SetupDiCreateDeviceInfoW(
        IntPtr DeviceInfoSet, string DeviceName, ref Guid ClassGuid, string DeviceDescription,
        IntPtr hwndParent, uint CreationFlags, ref SP_DEVINFO_DATA DeviceInfoData);

    [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool SetupDiSetDeviceRegistryPropertyW(
        IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData, uint Property,
        byte[] PropertyBuffer, uint PropertyBufferSize);

    [DllImport("setupapi.dll", SetLastError = true)]
    private static extern bool SetupDiCallClassInstaller(
        uint InstallFunction, IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData);

    [DllImport("setupapi.dll", SetLastError = true)]
    private static extern bool SetupDiDestroyDeviceInfoList(IntPtr DeviceInfoSet);

    [DllImport("newdev.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool UpdateDriverForPlugAndPlayDevicesW(
        IntPtr hwndParent, string HardwareId, string FullInfPath, uint InstallFlags, out bool bRebootRequired);

    public static bool HasRootDevice(string targetHwId) {
        Guid g = DISPLAY_CLASS_GUID;
        IntPtr set = SetupDiGetClassDevsW(ref g, null, IntPtr.Zero, DIGCF_PRESENT);
        if (set == new IntPtr(-1)) return false;
        try {
            uint idx = 0;
            byte[] buf = new byte[1024];
            while (true) {
                SP_DEVINFO_DATA data = new SP_DEVINFO_DATA();
                data.cbSize = (uint)Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
                if (!SetupDiEnumDeviceInfo(set, idx++, ref data)) break;
                uint regType, reqSize;
                if (SetupDiGetDeviceRegistryPropertyW(set, ref data, SPDRP_HARDWAREID, out regType, buf, (uint)buf.Length, out reqSize)) {
                    string text = Encoding.Unicode.GetString(buf, 0, (int)Math.Min(reqSize, (uint)buf.Length));
                    foreach (string part in text.Split('\0')) {
                        if (string.Equals(part, targetHwId, StringComparison.OrdinalIgnoreCase)) {
                            return true;
                        }
                    }
                }
            }
        } finally {
            SetupDiDestroyDeviceInfoList(set);
        }
        return false;
    }

    public static void EnsureInstalled(string infPath) {
        const string hwId = @"Root\MttVDD";
        if (!HasRootDevice(hwId)) {
            Guid g = DISPLAY_CLASS_GUID;
            IntPtr set = SetupDiCreateDeviceInfoList(ref g, IntPtr.Zero);
            if (set == new IntPtr(-1)) {
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "SetupDiCreateDeviceInfoList failed");
            }
            try {
                SP_DEVINFO_DATA data = new SP_DEVINFO_DATA();
                data.cbSize = (uint)Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
                if (!SetupDiCreateDeviceInfoW(set, "DISPLAY", ref g, "Virtual Display Driver", IntPtr.Zero, DICD_GENERATE_ID, ref data)) {
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "SetupDiCreateDeviceInfoW failed");
                }
                byte[] hwBytes = Encoding.Unicode.GetBytes(hwId + "\0\0");
                if (!SetupDiSetDeviceRegistryPropertyW(set, ref data, SPDRP_HARDWAREID, hwBytes, (uint)hwBytes.Length)) {
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "SetupDiSetDeviceRegistryPropertyW failed");
                }
                if (!SetupDiCallClassInstaller(DIF_REGISTERDEVICE, set, ref data)) {
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "DIF_REGISTERDEVICE failed");
                }
            } finally {
                SetupDiDestroyDeviceInfoList(set);
            }
        }

        bool reboot;
        if (!UpdateDriverForPlugAndPlayDevicesW(IntPtr.Zero, hwId, infPath, INSTALLFLAG_FORCE, out reboot)) {
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "UpdateDriverForPlugAndPlayDevicesW failed");
        }
    }
}
'@

    if (-not ([System.Management.Automation.PSTypeName]'VddSetupHelper').Type) {
        Add-Type -TypeDefinition $VddInstallerCs -Language CSharp
    }
    Write-Host "Registering virtual display device node..." -ForegroundColor Cyan
    [VddSetupHelper]::EnsureInstalled($InfPath)

    Write-Host "`nVirtual Display Driver installed! Switching Windows to Extend mode..." -ForegroundColor Green
    Start-Sleep -Seconds 2
    Start-Process "displayswitch.exe" -ArgumentList "/extend"
    Start-Sleep -Seconds 2
    Write-Host "Done! Now click 'Refresh Monitors' in ChaloDisplay Host (or reconnect from phone)." -ForegroundColor Green
    Read-Host "Press Enter to close"
} catch {
    Write-Host "`nAutomatic install failed: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Opening official Virtual Display Driver releases page as fallback (download VirtualDriverControl portable .exe)..." -ForegroundColor Yellow
    Start-Process "https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest"
    Read-Host "Press Enter to close"
}

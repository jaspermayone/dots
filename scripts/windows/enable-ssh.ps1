# Turns on OpenSSH Server on a personal Windows machine so ansible/ can reach
# it (inventory group windows_workstations). Start it with enable-ssh.cmd,
# which asks for administrator rights. Safe to run again.
$ErrorActionPreference = 'Stop'
$key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHm7lo7umraewipgQu1Pifmoo/V8jYGDHjBTmt+7SOCe me@jaspermayone.com'

try {
    Write-Host '1/5 Installing OpenSSH Server (can take a few minutes)...'
    # Skip the capability when sshd already exists, for example from
    # `winget install Microsoft.OpenSSH.Preview`. Add-WindowsCapability pulls
    # from Windows Update and can sit for a long time while other updates run.
    # On lovegood it failed with 0x800f0950 (feature-on-demand source not
    # found), so winget is the fallback.
    if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) {
        try {
            $cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*'
            if ($cap.State -ne 'Installed') { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
        }
        catch {
            Write-Host "    Windows Update failed ($($_.Exception.Message)). Trying winget..." -ForegroundColor Yellow
            winget install --id Microsoft.OpenSSH.Preview -e --source winget `
                --accept-package-agreements --accept-source-agreements
            if (-not (Get-Service sshd -ErrorAction SilentlyContinue)) {
                throw 'winget did not install sshd. Update "App Installer" in the Microsoft Store and run this again.'
            }
        }
    }

    Write-Host '2/5 Starting sshd and setting it to start at boot...'
    Set-Service sshd -StartupType Automatic
    Start-Service sshd

    Write-Host '3/5 Opening TCP 22 in the firewall...'
    if (-not (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' `
            -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
    }
    # Home Wi-Fi is often the Public profile; the rule must cover it.
    Set-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -Enabled True -Profile Any

    Write-Host '4/5 Setting PowerShell as the SSH shell...'
    New-Item -Path 'HKLM:\SOFTWARE\OpenSSH' -Force | Out-Null
    New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell `
        -Value "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -PropertyType String -Force | Out-Null

    Write-Host '5/5 Adding the SSH key for administrators...'
    $auth = "$env:ProgramData\ssh\administrators_authorized_keys"
    Set-Content -Path $auth -Value $key -Encoding ascii
    # sshd ignores the file if anyone but Administrators and SYSTEM can read it.
    # SIDs, not names, so this works on a non-English Windows too.
    icacls $auth /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null

    $ip = (Get-NetIPAddress -AddressFamily IPv4 |
        Where-Object { $_.PrefixOrigin -in 'Dhcp', 'Manual' -and $_.IPAddress -notlike '169.254.*' }).IPAddress -join ', '
    $report = @"
Done. sshd is $((Get-Service sshd).Status).
  Account (ansible_user): $env:USERNAME
  Computer name:          $env:COMPUTERNAME
  IPv4 address:           $ip
"@
    Write-Host ''
    Write-Host $report -ForegroundColor Green
    # Also leave the answer on the USB stick, next to this script.
    $report | Set-Content -Path (Join-Path $PSScriptRoot 'lovegood-ssh-result.txt')
}
catch {
    Write-Host "FAILED: $_" -ForegroundColor Red
}
Read-Host 'Press Enter to close'

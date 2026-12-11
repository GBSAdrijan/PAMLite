#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Bereitet einen Windows-Server als RDP-Ziel für Apache Guacamole vor.

.DESCRIPTION
  - Aktiviert Remotedesktop mit Netzwerkebenen-Authentifizierung (NLA)
  - Öffnet die Windows-Firewall für RDP NUR für den Guacamole-Server
    (plus optionale Notfall-IPs)
  - Fügt Windows-Konten der Gruppe "Remotedesktopbenutzer" hinzu
  - Prüft, ob RDP auf Port 3389 lauscht

.EXAMPLE
  .\prepare-rdp-target.ps1 -GuacamoleIP 192.168.10.20

.EXAMPLE
  .\prepare-rdp-target.ps1 -GuacamoleIP 192.168.10.20 `
      -RdpUsers "max.muster","DOMAIN\erika.muster" `
      -EmergencyIPs 192.168.10.50
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$GuacamoleIP,

    [string[]]$RdpUsers = @(),

    [string[]]$EmergencyIPs = @()
)

$ErrorActionPreference = 'Stop'
function Step($t) { Write-Host "`n==> $t" -ForegroundColor Cyan }
function Ok($t)   { Write-Host "    [OK] $t" -ForegroundColor Green }
function Warn($t) { Write-Host "    [!!] $t" -ForegroundColor Yellow }

# Sprachunabhängige Kennungen
$RdpFirewallGroup = '@FirewallAPI.dll,-28752'   # "Remotedesktop"
$RdpUsersSid      = 'S-1-5-32-555'              # "Remotedesktopbenutzer"
$TsKey            = 'HKLM:\System\CurrentControlSet\Control\Terminal Server'

Step "Remotedesktop aktivieren"
Set-ItemProperty -Path $TsKey -Name fDenyTSConnections -Value 0
Set-ItemProperty -Path "$TsKey\WinStations\RDP-Tcp" -Name UserAuthentication -Value 1
Ok "RDP aktiv, NLA eingeschaltet"

Step "Firewall auf Guacamole-Server beschränken"
$allowed = @($GuacamoleIP) + $EmergencyIPs
Enable-NetFirewallRule -Group $RdpFirewallGroup
Set-NetFirewallRule -Group $RdpFirewallGroup -RemoteAddress $allowed
Ok ("RDP erlaubt nur von: " + ($allowed -join ', '))

if ($RdpUsers.Count -gt 0) {
    Step "Benutzer berechtigen"
    $isDC = (Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4
    if ($isDC) {
        Warn "Dies ist ein Domänencontroller. Lokale Gruppen gibt es hier nicht; Benutzer per Gruppenrichtlinie berechtigen."
    } else {
        foreach ($u in $RdpUsers) {
            try {
                Add-LocalGroupMember -SID $RdpUsersSid -Member $u
                Ok "$u hinzugefügt"
            } catch {
                if ($_.FullyQualifiedErrorId -like '*MemberExists*') { Ok "$u ist bereits Mitglied" }
                else { Warn "$u konnte nicht hinzugefügt werden: $($_.Exception.Message)" }
            }
        }
    }
}

Step "Kontrolle"
Start-Sleep -Seconds 2
if (Get-NetTCPConnection -LocalPort 3389 -State Listen -ErrorAction SilentlyContinue) {
    Ok "RDP lauscht auf Port 3389"
} else {
    Warn "Port 3389 lauscht nicht. Dienst neu starten: Restart-Service TermService -Force"
}

$ip = Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' }
foreach ($a in $ip) {
    if ($a.PrefixOrigin -eq 'Dhcp') { Warn "$($a.IPAddress) ($($a.InterfaceAlias)) ist per DHCP vergeben. Feste IP empfohlen." }
    else { Ok "$($a.IPAddress) ($($a.InterfaceAlias)) ist fest eingestellt" }
}

Write-Host "`nMitglieder Remotedesktopbenutzer:" -ForegroundColor Cyan
try { Get-LocalGroupMember -SID $RdpUsersSid | Format-Table Name, ObjectClass -AutoSize } catch { Warn "Nicht verfügbar." }

Write-Host "`nFertig. Hinweis: Ohne RDS-Lizenzen sind max. 2 gleichzeitige RDP-Sitzungen möglich." -ForegroundColor Green

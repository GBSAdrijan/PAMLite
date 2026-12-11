# Firewall: pamlite hinter einer FortiGate

pamlite steht im Lab-Netz (hier `VLAN10`, `192.168.10.0/24`) hinter einer FortiGate. Damit Admins aus dem Servernetz die Weboberfläche erreichen, braucht es eine **Virtual IP** (Port-Weiterleitung) und eine **Policy** von WAN nach VLAN10.

> Platzhalter: `<WAN-IP>` ist die Adresse von `port5` (der FortiGate-Seite zum Servernetz), `<SERVERNETZ>` das Netz bzw. die IPs eurer Admin-PCs.

```
Admin-PC (Servernetz) ──► <WAN-IP>:8080 ──[VIP]──► 192.168.10.20:8080 (pamlite)
                                                        │
                                                        └── RDP 3389 nur innerhalb VLAN10
```

## 1. Virtual IP

**Policy & Objects → Virtual IPs → Create New → Virtual IP**

| Feld | Wert |
| --- | --- |
| Name | `VIP_Guacamole` |
| Interface | `WAN (port5)` |
| External IP address | `<WAN-IP>` |
| Mapped IP address | `192.168.10.20` |
| Port Forwarding | ein |
| Protocol | `TCP` |
| External service port | `8080` |
| Map to port | `8080` |

Die Admin-Oberfläche der FortiGate bleibt erreichbar, weitergeleitet wird nur Port 8080. Unter **System → Settings** prüfen, dass die Admin-Oberfläche nicht selbst auf 8080 läuft.

## 2. Adresse und Dienst

**Policy & Objects → Addresses → Create New**

| Feld | Wert |
| --- | --- |
| Name | `Servernetz` |
| Type | `Subnet` |
| IP/Netmask | `<SERVERNETZ>`, idealerweise nur die Admin-PCs |

**Policy & Objects → Services → Create New**

| Feld | Wert |
| --- | --- |
| Name | `Guacamole-8080` |
| Protocol | `TCP` |
| Destination Port | `8080` |

## 3. Policy

**Policy & Objects → Firewall Policy → Create New**

| Feld | Wert |
| --- | --- |
| Name | `WAN_to_Guacamole` |
| Incoming Interface | `WAN (port5)` |
| Outgoing Interface | `VLAN10` |
| Source | `Servernetz` (**niemals** `all`) |
| Destination | `VIP_Guacamole` |
| Schedule | `always` |
| Service | `Guacamole-8080` |
| Action | `ACCEPT` |
| NAT | **aus** (pamlite sieht so die echten IPs, die Sperre gegen Rateversuche trifft gezielt den Angreifer) |
| Security Profiles | aus |
| Log Allowed Traffic | `All Sessions` |

## 4. Test

Von einem PC im Servernetz: `http://<WAN-IP>:8080`

Erscheint die pamlite-Anmeldung nicht:

- **Log & Report → Forward Traffic** nach `WAN_to_Guacamole` filtern. Keine Einträge heisst: Die Verbindung kommt nicht bei der FortiGate an (eine weitere Firewall davor blockiert 8080).
- Auf dem pamlite-Server `sudo guacctl status` ausführen. Alle Container müssen laufen.

## Was nicht freigegeben wird

- **RDP 3389 zu den Zielservern:** läuft nur innerhalb von VLAN10 vom pamlite-Server aus. Genau das ist der Sinn des Gateways.
- **Port 8080 aus dem Internet:** Die Weboberfläche läuft über HTTP. Für Zugriff von aussen zuerst HTTPS oder ein VPN einrichten.

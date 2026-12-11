<div align="center">

<img src="branding/src/images/logo.png" alt="pamlite" width="280">

### Schlankes Privileged Access Gateway auf Basis von Apache Guacamole

Sicherer RDP-Zugriff im Browser · Zwei-Faktor-Anmeldung · Sitzungsaufzeichnung · eigenes Design

![Apache Guacamole](https://img.shields.io/badge/Apache%20Guacamole-1.6.0-1c5e20)
![Ubuntu](https://img.shields.io/badge/Ubuntu%20Server-24.04%20%7C%2026.04-419b44)
![Docker](https://img.shields.io/badge/Docker-Compose%20v2-2dc75c)
![MFA](https://img.shields.io/badge/MFA-TOTP-1c5e20)

</div>

---

## Was ist pamlite?

pamlite macht aus Apache Guacamole ein schlankes Gateway für privilegierte Zugriffe. Administratorinnen und Administratoren melden sich im Browser an und verbinden sich per RDP mit den Zielservern. Direkter RDP-Zugriff auf die Server ist nicht nötig, die Server akzeptieren RDP nur noch vom Gateway.

| | Funktion |
| --- | --- |
| 🌐 | **Zugriff im Browser:** kein Client nötig, RDP direkt in Chrome, Edge oder Firefox |
| 🔐 | **Zwei-Faktor-Anmeldung (TOTP)** mit jeder Authenticator-App |
| 🎥 | **Sitzungsaufzeichnung** jeder RDP-Sitzung mit Wiedergabe direkt im Verlauf |
| 👥 | **Benutzer, Gruppen und Berechtigungen** zentral in der Weboberfläche |
| 🧾 | **Protokollierung:** wer war wann wie lange auf welchem Server |
| 🎨 | **Eigenes Design** mit Logo, Favicon, Dark Mode und gestalteter MFA-Seite |
| ⚖️ | **Rechtlicher Hinweis** auf der Anmeldeseite |
| 💾 | **Tägliches Datenbank-Backup** und Verwaltungsbefehl `guacctl` |
| 🛠️ | **Selbstheilung:** Fehlerbehebungsskript mit automatischem Rückfall |

## Vorschau

<table>
<tr>
<td width="50%"><img src="docs/images/anmeldung.png" alt="Anmeldeseite"></td>
<td width="50%"><img src="docs/images/mfa.png" alt="Zwei-Faktor-Anmeldung"></td>
</tr>
<tr>
<td align="center"><sub>Anmeldeseite mit rechtlichem Hinweis</sub></td>
<td align="center"><sub>Zwei-Faktor-Anmeldung</sub></td>
</tr>
<tr>
<td width="50%"><img src="docs/images/startseite-hell.png" alt="Startseite hell"></td>
<td width="50%"><img src="docs/images/startseite-dunkel.png" alt="Startseite dunkel"></td>
</tr>
<tr>
<td align="center"><sub>Startseite</sub></td>
<td align="center"><sub>Startseite im Dark Mode</sub></td>
</tr>
</table>

## Architektur

```
 Browser (Admin-PC)
        │  HTTP :8080  (Firewall: nur aus dem Servernetz)
        ▼
┌───────────────────────────── pamlite-Server (Ubuntu + Docker) ─────────────────────────────┐
│                                                                                            │
│   guacamole (Weboberfläche)  ──►  guacd (RDP-Proxy)  ──►  Aufzeichnungen /opt/guacamole/   │
│            │                                                         recordings            │
│            ▼                                                                               │
│   postgres (Benutzer, Verbindungen, Verlauf, MFA)                                          │
└────────────────────────────────────────────┬───────────────────────────────────────────────┘
                                             │  RDP :3389  (Windows-Firewall: nur vom Gateway)
                                             ▼
                                   Windows-Zielserver
```

## Schnellstart

> Die vollständige Schritt-für-Schritt-Anleitung steht in **[docs/ANLEITUNG.md](docs/ANLEITUNG.md)**.

Auf einem frischen Ubuntu Server mit fester IP und Internetzugang:

```bash
git clone https://github.com/<organisation>/pamlite.git
cd pamlite

# 1. Guacamole, Datenbank, Admin-Konten, Backup
sudo PAMLITE_ADMINS="max.muster|Max Muster,erika.muster|Erika Muster" \
     TARGET_HOST=none bash scripts/install-guacamole.sh

# 2. Zwei-Faktor-Anmeldung
sudo bash scripts/enable-mfa.sh

# 3. Design, Aufzeichnung, Favicon, Dark Mode, MFA-Seite
sudo mkdir -p /opt/guacamole/home/extensions
sudo cp branding/pamlite-branding.jar /opt/guacamole/home/extensions/
sudo bash scripts/pamlite-v8.sh
```

Danach im Browser `http://<server-ip>:8080` öffnen und mit `Ctrl+F5` neu laden.

## Inhalt des Repositorys

```
pamlite/
├── README.md                     ← diese Datei
├── docs/
│   ├── ANLEITUNG.md              ← Installation Schritt für Schritt
│   ├── FIREWALL-FORTIGATE.md     ← Port-Weiterleitung und Policy auf der FortiGate
│   ├── BETRIEB.md                ← Benutzer, Verbindungen, Aufzeichnungen, Backup, Fehlerbehebung
│   └── images/                   ← Screenshots für die Dokumentation
├── scripts/
│   ├── install-guacamole.sh      ← Erstinstallation (Docker, Guacamole, PostgreSQL, Admins, Backup)
│   ├── enable-mfa.sh             ← aktiviert die Zwei-Faktor-Anmeldung
│   ├── pamlite-v8.sh             ← Design, Aufzeichnung, Hinweis, Favicon, Dark Mode, MFA-Seite
│   └── fix-pamlite.sh            ← Fehlerbehebung und Aufräumen
├── windows/
│   └── prepare-rdp-target.ps1    ← bereitet einen Windows-Server als RDP-Ziel vor
├── branding/
│   ├── pamlite-branding.jar      ← fertige Guacamole-Erweiterung
│   ├── build.sh                  ← baut die .jar aus src/
│   └── src/                      ← CSS, JavaScript, Logo, Favicon, Übersetzungen
└── docker/
    └── docker-compose.example.yml ← Referenz der Endkonfiguration
```

## Sicherheit

- **Keine Zugangsdaten ins Repository einchecken.** Die Datei `.env`, die Datenbank, Backups und Aufzeichnungen liegen nur auf dem Server unter `/opt/guacamole` und `/var/backups/guacamole`. Die `.gitignore` schliesst sie zusätzlich aus.
- Die Weboberfläche läuft über **HTTP auf Port 8080** und ist nur für interne Netze gedacht. Port 8080 nie ins Internet freigeben. Für Zugriff von aussen braucht es HTTPS oder ein VPN.
- Sitzungsaufzeichnungen enthalten Bildschirminhalte von Personen. Aufbewahrungsfrist (Standard 90 Tage) und Zugriffsrechte vorher mit der zuständigen Stelle klären.

## Technik

| Komponente | Version |
| --- | --- |
| Apache Guacamole (guacamole, guacd) | 1.6.0 |
| PostgreSQL | 16 |
| Betriebssystem | Ubuntu Server 24.04 LTS (getestet auch auf 26.04) |
| Laufzeit | Docker mit Compose v2 |

## Team

Projekt **pamlite**, entwickelt von Till Schmuki und Adrijan Djordjevic.

# pamlite – Installationsanleitung

Diese Anleitung baut pamlite von null auf. Am Ende melden sich die Admins im Browser mit Passwort und MFA-Code an und verbinden sich per RDP mit den Zielservern. Jede Sitzung wird aufgezeichnet.

**Dauer:** etwa 45 Minuten, davon rund 15 Minuten Ubuntu-Installation.

> Alle IP-Adressen sind Beispiele. Ersetzt sie überall durch eure eigenen.

| Wert | Beispiel |
| --- | --- |
| pamlite-Server | `192.168.10.20` |
| Windows-Zielserver | `192.168.10.56` |
| Gateway / DNS | `192.168.10.1` |
| Linux-Benutzer | `sysadmin` |

---

## Inhalt

1. [Ubuntu Server installieren](#1-ubuntu-server-installieren)
2. [System aktualisieren](#2-system-aktualisieren)
3. [Dateien auf den Server bringen](#3-dateien-auf-den-server-bringen)
4. [Guacamole installieren](#4-guacamole-installieren)
5. [Zugangsdaten verteilen und erster Login](#5-zugangsdaten-verteilen-und-erster-login)
6. [Zwei-Faktor-Anmeldung aktivieren](#6-zwei-faktor-anmeldung-aktivieren)
7. [Design und Sitzungsaufzeichnung](#7-design-und-sitzungsaufzeichnung)
8. [Windows-Zielserver vorbereiten](#8-windows-zielserver-vorbereiten)
9. [Verbindung in pamlite anlegen](#9-verbindung-in-pamlite-anlegen)
10. [Firewall](#10-firewall)
11. [Abschlusstest](#11-abschlusstest)

---

## 1. Ubuntu Server installieren

Auf einem eigenen Rechner oder einer VM, **nicht** auf dem Zielserver.

**Mindestens:** 2 CPU-Kerne, 4 GB RAM, 50 GB Disk (die Aufzeichnungen brauchen Platz).

1. Ubuntu Server 24.04 LTS (oder 26.04 LTS) von ubuntu.com herunterladen und mit Rufus oder balenaEtcher auf einen USB-Stick schreiben.
2. Im Installer:
   - **Tastatur:** German (Switzerland). Wichtig, sonst stimmt das Passwort später nicht (z ↔ y).
   - **Netzwerk:** «Edit IPv4» → «Manual» → feste IP `192.168.10.20/24`, Gateway und DNS `192.168.10.1`.
   - **Storage:** «Use an entire disk». In der Übersicht bei `ubuntu-lv` die Grösse auf das Maximum setzen.
   - **Profil:** Servername `guac01`, Benutzer `sysadmin`, starkes Passwort (im Passwort-Manager ablegen).
   - **SSH:** «Install OpenSSH server» ankreuzen.
   - **Featured snaps:** nichts auswählen, insbesondere nicht Docker.
3. Neu starten und den USB-Stick entfernen.

## 2. System aktualisieren

Vom eigenen PC (PowerShell oder Terminal):

```bash
ssh sysadmin@192.168.10.20
```

Auf dem Server:

```bash
sudo apt update && sudo apt full-upgrade -y && sudo reboot
```

Nach etwa einer Minute wieder verbinden.

> 💡 Beim Tippen des Passworts erscheinen keine Zeichen. Das ist normal.

## 3. Dateien auf den Server bringen

**Variante A: direkt von GitHub** (empfohlen, wenn der Server Internet hat)

```bash
sudo apt install -y git
git clone https://github.com/<organisation>/pamlite.git
cd pamlite
```

Bei einem privaten Repository fragt Git nach Benutzername und einem Personal Access Token.

**Variante B: vom eigenen PC kopieren**

Auf GitHub **Code → Download ZIP**, entpacken und den Ordner `pamlite-main` in `pamlite` umbenennen. In PowerShell in den Ordner wechseln, **in dem** der Ordner `pamlite` liegt (z. B. Downloads):

```powershell
cd $HOME\Downloads
scp -r pamlite sysadmin@192.168.10.20:
```

> ⚠️ **Den Doppelpunkt nach der IP nicht vergessen.** Ohne ihn kopiert Windows die Dateien nur lokal. Bei Erfolg zeigt `scp` für jede Datei eine Zeile mit `100%`.

Dann auf dem Server `cd ~/pamlite`. Alle folgenden Befehle laufen in diesem Ordner.

## 4. Guacamole installieren

Die Admin-Konten gebt ihr beim Aufruf an, mehrere mit Komma getrennt (`benutzername|Vollständiger Name`):

```bash
sudo PAMLITE_ADMINS="max.muster|Max Muster,erika.muster|Erika Muster" \
     TARGET_HOST=none bash scripts/install-guacamole.sh
```

`TARGET_HOST=none` heisst: Die RDP-Verbindung legt ihr später in der Weboberfläche an. Gibt es den Zielserver schon, könnt ihr stattdessen `TARGET_HOST=192.168.10.56` angeben.

Das Skript installiert Docker, Guacamole 1.6.0, PostgreSQL, die Admin-Konten, eine Firewall, ein tägliches Backup und den Befehl `guacctl`. Es dauert 5 bis 10 Minuten. Am Ende müssen alle Prüfungen grün sein.

**Typische Fehler:**

| Meldung | Lösung |
| --- | --- |
| `Docker Compose v2 fehlt.` | `sudo apt install -y docker-compose-v2` (auf manchen Versionen `docker-compose-plugin`), dann das Skript erneut starten |
| `No such file or directory` | Ihr seid nicht im Ordner `pamlite` oder die Datei wurde nicht kopiert, siehe Schritt 3 |
| `bereits installiert. Abbruch` | Das Skript schützt eine bestehende Installation. Für Reparaturen `fix-pamlite.sh` verwenden |

## 5. Zugangsdaten verteilen und erster Login

```bash
sudo cat /root/guacamole-zugangsdaten.txt
```

Startpasswörter persönlich oder über einen Passwort-Manager weitergeben, nicht per Chat oder Foto.

Im Browser `http://192.168.10.20:8080` öffnen und anmelden. Guacamole verlangt sofort ein neues Passwort. Wenn alle Admins drin sind, die Datei löschen:

```bash
sudo shred -u /root/guacamole-zugangsdaten.txt
```

## 6. Zwei-Faktor-Anmeldung aktivieren

```bash
sudo bash scripts/enable-mfa.sh
```

Beim nächsten Login erscheint nach dem Passwort ein QR-Code. Mit Microsoft Authenticator, Google Authenticator oder dem Passwort-Manager scannen und den 6-stelligen Code eingeben.

> ⚠️ **Erst einen Admin einrichten und testen, dann den zweiten.** So bleibt immer jemand drin, falls etwas schiefgeht.

## 7. Design und Sitzungsaufzeichnung

```bash
sudo mkdir -p /opt/guacamole/home/extensions
sudo cp branding/pamlite-branding.jar /opt/guacamole/home/extensions/
sudo bash scripts/pamlite-v8.sh
```

Das Skript baut ein:

- Sitzungsaufzeichnung mit Wiedergabe im Browser (Aufbewahrung 90 Tage)
- pamlite-Design für Anmeldung, Startseite und Einstellungen
- rechtlichen Hinweis auf der Anmeldeseite
- Favicon und Seitentitel «pamlite»
- Dark Mode (folgt der Einstellung des Betriebssystems)
- gestaltete MFA-Seite

Vorher sichert es Konfiguration und Datenbank. Startet Guacamole danach nicht korrekt, stellt es den alten Zustand automatisch wieder her. Am Ende zeigt es einen Prüfbericht mit ✔ und ✖. Alle Punkte müssen grün sein.

Danach im Browser `Ctrl+F5` drücken.

## 8. Windows-Zielserver vorbereiten

`windows/prepare-rdp-target.ps1` auf den Windows-Server kopieren. In einer PowerShell **als Administrator**:

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\prepare-rdp-target.ps1 -GuacamoleIP 192.168.10.20
```

Das Skript schaltet RDP mit NLA ein und erlaubt RDP **nur vom pamlite-Server**. Sollen sich weitere Windows-Konten anmelden, diese mit `-RdpUsers "konto1","konto2"` angeben.

Test vom pamlite-Server:

```bash
nc -zv 192.168.10.56 3389
```

Die Ausgabe muss `succeeded` enthalten.

## 9. Verbindung in pamlite anlegen

Oben rechts auf den Benutzernamen → **Einstellungen** → **Verbindungen** → **Neue Verbindung**:

| Feld | Wert |
| --- | --- |
| Name | z. B. `Domain Controller` |
| Standort | `ROOT` |
| Protokoll | `RDP` |
| Maximale Anzahl Verbindungen | `2` |
| Maximale Anzahl Verbindungen pro Benutzer | `1` |
| Guacamole Proxy Parameter (guacd) | **alles leer lassen** |
| Netzwerk → Hostname | `192.168.10.56` (IP, nicht den Servernamen) |
| Netzwerk → Port | `3389` |
| Authentifizierung → Benutzername / Passwort | Windows-Konto, oder leer lassen, dann fragt pamlite beim Verbinden |
| Authentifizierung → Domäne | leer, wenn es keine Domäne gibt |
| Sicherheitsmodus | `Beliebig` |
| Serverzertifikat ignorieren | ✅ ankreuzen |
| Tastaturlayout | `Swiss German (Qwertz)` |
| Zeitzone | `Europe/Zurich` |
| Grössenänderungs-Methode | `Display update` |

Speichern. Die Aufzeichnung wird innerhalb einer Minute automatisch eingeschaltet. Die Felder unter «Bildschirmaufzeichnung» nicht von Hand ändern.

> ⚠️ Ist ein Administrator-Passwort in der Verbindung hinterlegt, ist jede Person mit Zugriff auf die Verbindung sofort Administrator. Solche Verbindungen nur Admins zuweisen.

## 10. Firewall

Steht pamlite hinter einer eigenen Lab-Firewall, braucht es eine Port-Weiterleitung und eine Policy. Die Anleitung für die FortiGate steht in **[FIREWALL-FORTIGATE.md](FIREWALL-FORTIGATE.md)**.

## 11. Abschlusstest

- [ ] Anmeldung mit Passwort und MFA-Code funktioniert
- [ ] Rechtlicher Hinweis steht unter dem Anmelden-Knopf
- [ ] Im Browser-Tab steht «pamlite» mit grünem «p»
- [ ] Verbindung öffnen, Windows-Desktop erscheint
- [ ] Umlaute und `@` funktionieren in der Sitzung
- [ ] Sitzung schliessen, dann **Einstellungen → Verlauf**: beim Eintrag erscheint «Ansehen» und die Aufzeichnung lässt sich abspielen
- [ ] Windows auf «Dunkel» stellen: pamlite wechselt in den Dark Mode
- [ ] Zugriff aus dem Servernetz über die Firewall funktioniert

Probleme? → **[BETRIEB.md](BETRIEB.md#fehlerbehebung)**

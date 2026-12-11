# pamlite – Betrieb

## Benutzer verwalten

**Einstellungen → Benutzer → Neuer Benutzer**

- **Admin:** unter «Berechtigungen» alle Häkchen setzen.
- **Normaler Benutzer:** nur «Eigenes Passwort ändern» ankreuzen und unter «Gruppen» die Gruppe `RDP-Server01` wählen. Welche Verbindungen die Gruppe sieht, legt ihr unter **Einstellungen → Gruppen** fest.
- **Zugriff entziehen:** Benutzer öffnen → «Login deaktiviert» ankreuzen oder löschen.
- **Zeitlich begrenzen:** im Benutzer «Gültig ab / bis» und «Zugriff erlaubt von / bis» setzen, z. B. für externe Dienstleister.

### MFA zurücksetzen (Handy verloren)

Ein anderer Admin öffnet **Einstellungen → Benutzer → Konto** und entfernt das Häkchen bei der bestätigten TOTP-Registrierung. Beim nächsten Login erscheint wieder ein QR-Code.

## Sitzungsaufzeichnungen

- **Ansehen:** **Einstellungen → Verlauf** → beim Eintrag auf «Ansehen». Aufgezeichnet werden Sitzungen, die nach dem Einspielen von `pamlite-v8.sh` gestartet wurden.
- **Speicherort:** `/opt/guacamole/recordings` auf dem pamlite-Server.
- **Neue Verbindungen** werden innerhalb einer Minute automatisch für die Aufzeichnung eingerichtet (Cronjob `/etc/cron.d/pamlite-recording`).
- **Aufbewahrung:** 90 Tage, danach automatisch gelöscht. Ändern: in `scripts/pamlite-v8.sh` den Wert `REC_KEEP_DAYS` anpassen und das Skript erneut ausführen.
- **Speicherplatz prüfen:** `sudo du -sh /opt/guacamole/recordings`

## Verwaltungsbefehl `guacctl`

| Befehl | Zweck |
| --- | --- |
| `sudo guacctl status` | Zustand der Container |
| `sudo guacctl history` | Wer war wann auf welchem Server |
| `sudo guacctl logins` | Anmeldungen an pamlite |
| `sudo guacctl logs` | Live-Logs aller Container (`Ctrl+C` beendet) |
| `sudo guacctl logs-rdp` | Live-Logs der RDP-Verbindungen |
| `sudo guacctl backup` | Sofort ein Backup erstellen |
| `sudo guacctl restart` | Alles neu starten |

## Backups

- Täglich um 02:30 nach `/var/backups/guacamole`, Aufbewahrung 14 Tage.
- Gesichert werden Datenbank (Benutzer, Verbindungen, Verlauf, MFA) sowie `docker-compose.yml` und `.env`.
- Die Backups liegen auf demselben Server. Regelmässig auf ein anderes System kopieren.

**Wiederherstellen der Datenbank:**

```bash
cd /opt/guacamole
gunzip -c /var/backups/guacamole/guacamole-db_<DATUM>.sql.gz \
  | sudo docker compose exec -T postgres psql -U guacamole_user -d guacamole_db
```

## Design anpassen

Die Quellen liegen in `branding/src/` (CSS, JavaScript, Logo, Favicon, Übersetzungen). Nach einer Änderung:

```bash
bash branding/build.sh
sudo cp branding/pamlite-branding.jar /opt/guacamole/home/extensions/
cd /opt/guacamole && sudo docker compose restart guacamole
```

Im Browser `Ctrl+F5`.

> `pamlite-v8.sh` schreibt beim Ausführen das CSS und JavaScript aus dem Skript in die Erweiterung. Eigene Änderungen deshalb auch dort nachziehen oder nach `pamlite-v8.sh` erneut `build.sh` ausführen und kopieren.

## Guacamole aktualisieren

1. `sudo guacctl backup`
2. Release Notes auf guacamole.apache.org lesen. Manche Versionen brauchen ein Datenbank-Upgrade.
3. In `/opt/guacamole/docker-compose.yml` bei `guacd` und `guacamole` die neue Version eintragen (beide gleich) und in `branding/src/guac-manifest.json` `guacamoleVersion` anpassen.
4. ```bash
   cd /opt/guacamole
   sudo docker compose pull
   sudo docker compose up -d
   ```

## Fehlerbehebung

**Erste Hilfe bei fast allem:**

```bash
sudo bash scripts/fix-pamlite.sh
```

Das Skript schreibt die Compose-Datei sauber neu (MFA und Aufzeichnung bleiben aktiv), prüft alle Erweiterungen und verschiebt kaputte oder doppelte in einen Quarantäne-Ordner, startet alles neu und testet die Weboberfläche. Benutzer, Verbindungen und Datenbank bleiben unangetastet.

| Symptom | Ursache | Lösung |
| --- | --- | --- |
| `HTTP Status 404 – nicht gefunden` (Tomcat) | Kaputte oder doppelte Erweiterung im Ordner `extensions` | `sudo bash scripts/fix-pamlite.sh` |
| `yaml: line 2: mapping values are not allowed` | `docker-compose.yml` beschädigt (z. B. Befehl in nano eingefügt) | `sudo bash scripts/fix-pamlite.sh` |
| `$'\r': command not found` | Skript hat Windows-Zeilenenden | `sed -i 's/\r$//' scripts/*.sh` |
| `Permission denied` direkt nach `scp` / `ssh` | Passwort falsch (Tastaturlayout, Caps Lock) | Langsam erneut eingeben |
| `Permission denied` beim Start eines Skripts | Mit `./skript.sh` statt `bash skript.sh` gestartet | `sudo bash scripts/<skript>.sh` |
| MFA-Codes werden abgelehnt | Serverzeit falsch | `timedatectl` muss `System clock synchronized: yes` zeigen |
| Verbindung zum Zielserver schlägt fehl | RDP aus oder Windows-Firewall blockiert | `nc -zv <ziel-ip> 3389`, dann `prepare-rdp-target.ps1` |
| Verbindung bricht sofort ab, schwarzer Bildschirm | Zertifikat / Sicherheitsmodus | In der Verbindung «Serverzertifikat ignorieren» und Sicherheitsmodus «Beliebig» |
| Dritte Person kommt nicht auf den Windows-Server | Ohne RDS-Lizenzen max. 2 Sitzungen | RDS-CALs beschaffen oder absprechen |
| Kein «Ansehen» im Verlauf | Sitzung vor `pamlite-v8.sh` gestartet oder noch offen | Neue Sitzung starten und schliessen |
| Design wird nicht angezeigt | Browser-Cache | `Ctrl+F5` |

**Logs:**

```bash
cd /opt/guacamole
sudo docker compose logs --tail 100 guacamole | grep -iE "error|exception|severe"
sudo docker compose logs --tail 100 guacd
```

Protokolle der Skripte: `/var/log/guacamole-install.log`, `/var/log/pamlite-v8.log`

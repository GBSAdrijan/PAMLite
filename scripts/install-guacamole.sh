#!/usr/bin/env bash
# =============================================================================
#  install-guacamole.sh
#  Vollautomatische Installation von Apache Guacamole (RDP-Gateway)
#  auf Ubuntu Server 24.04 LTS mit Docker und PostgreSQL.
#
#  Was das Skript macht:
#    1. Prüfungen (root, Ubuntu-Version, Internet)
#    2. System aktualisieren, Zeitzone, benötigte Pakete
#    3. Docker + Compose installieren, Log-Rotation einrichten
#    4. Firewall (ufw) konfigurieren
#    5. Guacamole + guacd + PostgreSQL per Docker Compose aufsetzen
#    6. Admin-Benutzer anlegen (Vollzugriff inkl. Verlauf/Logs)
#    7. RDP-Verbindung zum Zielserver und Gruppe für spätere Benutzer anlegen
#    8. Standardkonto guacadmin deaktivieren
#    9. Tägliches Datenbank-Backup + Verwaltungsbefehl "guacctl"
#   10. Funktionstests und Zusammenfassung mit Zugangsdaten
#
#  Aufruf:
#    sudo bash install-guacamole.sh
#  oder ohne Rückfrage:
#    sudo TARGET_HOST=192.168.10.30 bash install-guacamole.sh
#  ohne Zielserver (Verbindung später in der Weboberfläche anlegen):
#    sudo TARGET_HOST=none bash install-guacamole.sh
# =============================================================================
set -Eeuo pipefail

# ------------------------------- Konfiguration -------------------------------
GUAC_VERSION="1.6.0"
POSTGRES_IMAGE="postgres:16"
INSTALL_DIR="/opt/guacamole"
TIMEZONE="Europe/Zurich"
WEB_PORT="8080"

TARGET_HOST="${TARGET_HOST:-}"                 # IP/Hostname des Windows-Servers
TARGET_PORT="3389"
TARGET_NAME="${TARGET_NAME:-Server01 (RDP)}"   # Anzeigename in Guacamole
MAX_CONNECTIONS="2"                            # Windows ohne RDS-CALs: max. 2
KEYBOARD_LAYOUT="de-ch-qwertz"
RDP_GROUP="RDP-Server01"                       # Gruppe für spätere Benutzer

# Admin-Benutzer: "benutzername|Vollständiger Name", mehrere mit Komma getrennt.
# Beim Aufruf überschreiben, z. B.:
#   sudo PAMLITE_ADMINS="max.muster|Max Muster,erika.muster|Erika Muster" bash install-guacamole.sh
PAMLITE_ADMINS="${PAMLITE_ADMINS:-max.muster|Max Muster,erika.muster|Erika Muster}"
IFS=',' read -r -a GUAC_ADMINS <<< "$PAMLITE_ADMINS"

BACKUP_DIR="/var/backups/guacamole"
BACKUP_KEEP_DAYS="14"
LOGFILE="/var/log/guacamole-install.log"
CRED_FILE="/root/guacamole-zugangsdaten.txt"
# -----------------------------------------------------------------------------

export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

C_GREEN=$'\e[1;32m'; C_YELLOW=$'\e[1;33m'; C_RED=$'\e[1;31m'; C_BLUE=$'\e[1;34m'; C_OFF=$'\e[0m'
step()  { echo; echo "${C_BLUE}==> $*${C_OFF}"; }
ok()    { echo "${C_GREEN}    ✔ $*${C_OFF}"; }
warn()  { echo "${C_YELLOW}    ⚠ $*${C_OFF}"; WARNINGS+=("$*"); }
die()   { echo "${C_RED}    ✖ $*${C_OFF}" >&2; exit 1; }
WARNINGS=()

trap 'echo "${C_RED}✖ Fehler in Zeile ${LINENO}: ${BASH_COMMAND}${C_OFF}" >&2; echo "Details im Log: ${LOGFILE}" >&2' ERR

# --------------------------------- Prüfungen ---------------------------------
[[ $EUID -eq 0 ]] || die "Bitte mit sudo ausführen: sudo bash $0"

touch "$LOGFILE"; chmod 600 "$LOGFILE"
exec > >(tee -a "$LOGFILE") 2>&1
echo "===== Installation gestartet: $(date) ====="

step "Voraussetzungen prüfen"
. /etc/os-release
if [[ "${ID:-}" != "ubuntu" ]]; then
  die "Dieses Skript ist für Ubuntu gedacht (gefunden: ${PRETTY_NAME:-unbekannt})."
fi
if [[ "${VERSION_ID:-}" != "24.04" ]]; then
  warn "Getestet für Ubuntu 24.04, gefunden: ${PRETTY_NAME}. Fahre trotzdem fort."
else
  ok "${PRETTY_NAME}"
fi

if [[ -d "${INSTALL_DIR}/data" ]]; then
  die "Guacamole ist unter ${INSTALL_DIR} bereits installiert. Abbruch, um nichts zu überschreiben."
fi

if ! curl -sS --max-time 10 -o /dev/null https://registry-1.docker.io/v2/; then
  die "Kein Internetzugang (Docker Hub nicht erreichbar)."
fi
ok "Internetzugang vorhanden"

if [[ -z "$TARGET_HOST" && -t 0 ]]; then
  read -rp "    IP/Hostname des Windows-Zielservers (leer = später hinzufügen): " TARGET_HOST
fi
[[ "$TARGET_HOST" == "none" ]] && TARGET_HOST=""
if [[ -n "$TARGET_HOST" ]]; then
  [[ "$TARGET_HOST" =~ ^[A-Za-z0-9.-]+$ ]] || die "Ungültiger Zielserver: '${TARGET_HOST}'"
  ok "Zielserver: ${TARGET_HOST}:${TARGET_PORT}"
else
  ok "Kein Zielserver angegeben – Verbindung wird später in der Weboberfläche angelegt"
fi

SERVER_IP="$(hostname -I | awk '{print $1}')"

# ----------------------------- System vorbereiten ----------------------------
step "System aktualisieren (kann einige Minuten dauern)"
apt-get update -qq
apt-get -y -qq -o Dpkg::Options::="--force-confold" full-upgrade
apt-get -y -qq install ca-certificates curl openssl ufw netcat-openbsd cron jq
ok "System aktuell"

step "Zeitzone setzen"
timedatectl set-timezone "$TIMEZONE"
timedatectl set-ntp true || true
ok "Zeitzone: $(timedatectl show -p Timezone --value)"

# ---------------------------------- Docker -----------------------------------
step "Docker installieren"
if ! command -v docker >/dev/null 2>&1; then
  apt-get -y -qq install docker.io docker-compose-v2
fi
mkdir -p /etc/docker
if [[ ! -f /etc/docker/daemon.json ]]; then
  cat > /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "20m", "max-file": "5" }
}
EOF
fi
systemctl enable --now docker >/dev/null
systemctl restart docker
docker compose version >/dev/null 2>&1 || die "Docker Compose v2 fehlt."
ok "$(docker --version)"
ok "$(docker compose version)"

# --------------------------------- Firewall ----------------------------------
step "Firewall konfigurieren"
ufw allow OpenSSH >/dev/null
ufw allow "${WEB_PORT}/tcp" >/dev/null
ufw --force enable >/dev/null
ok "ufw aktiv (SSH und Port ${WEB_PORT} offen)"
warn "Docker umgeht ufw für Container-Ports. Port ${WEB_PORT} darf an der Netzwerk-Firewall NICHT ins Internet freigegeben werden."

# ----------------------------- Guacamole-Dateien -----------------------------
step "Guacamole-Konfiguration erstellen"
mkdir -p "${INSTALL_DIR}/initdb"
cd "$INSTALL_DIR"

DB_PASSWORD="$(openssl rand -hex 24)"
cat > .env <<EOF
DB_PASSWORD=${DB_PASSWORD}
EOF
chmod 600 .env

cat > docker-compose.yml <<EOF
services:
  guacd:
    image: guacamole/guacd:${GUAC_VERSION}
    restart: unless-stopped

  postgres:
    image: ${POSTGRES_IMAGE}
    restart: unless-stopped
    environment:
      POSTGRES_DB: guacamole_db
      POSTGRES_USER: guacamole_user
      POSTGRES_PASSWORD: \${DB_PASSWORD}
    volumes:
      - ./initdb:/docker-entrypoint-initdb.d:ro
      - ./data:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U guacamole_user -d guacamole_db"]
      interval: 5s
      timeout: 5s
      retries: 30

  guacamole:
    image: guacamole/guacamole:${GUAC_VERSION}
    restart: unless-stopped
    depends_on:
      guacd:
        condition: service_started
      postgres:
        condition: service_healthy
    environment:
      GUACD_HOSTNAME: guacd
      POSTGRESQL_HOSTNAME: postgres
      POSTGRESQL_DATABASE: guacamole_db
      POSTGRESQL_USER: guacamole_user
      POSTGRESQL_PASSWORD: \${DB_PASSWORD}
      WEBAPP_CONTEXT: ROOT
    ports:
      - "${WEB_PORT}:8080"
EOF
chmod 640 docker-compose.yml
ok "docker-compose.yml geschrieben"

step "Docker-Images laden"
docker compose pull -q
ok "Images geladen"

step "Datenbank-Schema erzeugen"
docker run --rm "guacamole/guacamole:${GUAC_VERSION}" /opt/guacamole/bin/initdb.sh --postgresql > initdb/initdb.sql
grep -q "CREATE TABLE" initdb/initdb.sql || die "initdb.sql ist leer oder fehlerhaft."
chmod 644 initdb/initdb.sql
ok "Schema erzeugt ($(wc -l < initdb/initdb.sql) Zeilen)"

# ---------------------------------- Starten ----------------------------------
step "Container starten"
docker compose up -d
ok "Container gestartet"

psql_q() {
  docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -q -tA \
    -U guacamole_user -d guacamole_db "$@"
}

step "Auf Datenbank-Initialisierung warten"
for i in $(seq 1 90); do
  if docker compose logs postgres 2>/dev/null | grep -c "init process complete" >/dev/null \
     && [[ "$(psql_q -c "SELECT count(*) FROM guacamole_entity WHERE name='guacadmin'" 2>/dev/null || true)" == "1" ]]; then
    ok "Datenbank bereit"
    break
  fi
  [[ $i -eq 90 ]] && die "Datenbank wurde nicht rechtzeitig bereit. Siehe: docker compose logs postgres"
  sleep 2
done

# ------------------------------ Hilfsfunktionen ------------------------------
gen_password() { openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-20; }

# Guacamole-Hash: SHA-256(passwort + HEX(salt) in Grossbuchstaben)
hash_password() {
  local pw="$1" salt_hex
  salt_hex="$(openssl rand -hex 32 | tr 'a-f' 'A-F')"
  HASH_HEX="$(printf '%s%s' "$pw" "$salt_hex" | sha256sum | cut -d' ' -f1)"
  SALT_HEX="$salt_hex"
}

# ------------------------------- Admins anlegen ------------------------------
step "Admin-Benutzer anlegen"
declare -A PASSWORDS
ADMIN_NAMES=()
for entry in "${GUAC_ADMINS[@]}"; do
  uname="${entry%%|*}"
  fname="${entry#*|}"
  ADMIN_NAMES+=("$uname")
  pw="$(gen_password)"
  hash_password "$pw"
  PASSWORDS[$uname]="$pw"

  psql_q -v uname="$uname" -v fname="$fname" -v phash="$HASH_HEX" -v psalt="$SALT_HEX" <<'SQL'
BEGIN;
INSERT INTO guacamole_entity (name, type) VALUES (:'uname', 'USER');

INSERT INTO guacamole_user (entity_id, password_hash, password_salt, password_date, full_name, expired)
SELECT entity_id, decode(:'phash', 'hex'), decode(:'psalt', 'hex'), now(), :'fname', true
FROM guacamole_entity WHERE name = :'uname' AND type = 'USER';

-- Alle Systemberechtigungen (Administration, Verlauf/Audit, Benutzer, Verbindungen)
INSERT INTO guacamole_system_permission (entity_id, permission)
SELECT e.entity_id, p
FROM guacamole_entity e,
     unnest(enum_range(NULL::guacamole_system_permission_type)) AS p
WHERE e.name = :'uname' AND e.type = 'USER';

-- Volle Rechte auf das eigene Konto
INSERT INTO guacamole_user_permission (entity_id, affected_user_id, permission)
SELECT e.entity_id, u.user_id, p
FROM guacamole_entity e
JOIN guacamole_user u ON u.entity_id = e.entity_id,
     unnest(enum_range(NULL::guacamole_object_permission_type)) AS p
WHERE e.name = :'uname' AND e.type = 'USER';
COMMIT;
SQL
  ok "${fname} (${uname}) – Vollzugriff, Passwortwechsel bei erster Anmeldung"
done

# --------------------------- RDP-Verbindung anlegen --------------------------
step "Gruppe für spätere Benutzer anlegen"
psql_q -v grp="$RDP_GROUP" <<'SQL'
BEGIN;
INSERT INTO guacamole_entity (name, type) VALUES (:'grp', 'USER_GROUP');
INSERT INTO guacamole_user_group (entity_id)
SELECT entity_id FROM guacamole_entity WHERE name = :'grp' AND type = 'USER_GROUP';
COMMIT;
SQL
ok "Gruppe '${RDP_GROUP}' (für weitere Benutzer ohne Adminrechte)"

if [[ -n "$TARGET_HOST" ]]; then
step "RDP-Verbindung anlegen"
ADMIN_LIST="$(IFS=,; echo "${ADMIN_NAMES[*]}")"

psql_q -v cname="$TARGET_NAME" -v host="$TARGET_HOST" -v port="$TARGET_PORT" \
       -v maxc="$MAX_CONNECTIONS" -v kbd="$KEYBOARD_LAYOUT" -v tz="$TIMEZONE" \
       -v grp="$RDP_GROUP" -v admins="$ADMIN_LIST" <<'SQL'
BEGIN;
INSERT INTO guacamole_connection (connection_name, protocol, max_connections)
VALUES (:'cname', 'rdp', :'maxc'::int);

INSERT INTO guacamole_connection_parameter (connection_id, parameter_name, parameter_value)
SELECT c.connection_id, v.k, v.v
FROM guacamole_connection c,
     (VALUES ('hostname',              :'host'),
             ('port',                  :'port'),
             ('security',              'any'),
             ('ignore-cert',           'true'),
             ('server-layout',         :'kbd'),
             ('timezone',              :'tz'),
             ('resize-method',         'display-update'),
             ('enable-font-smoothing', 'true')) AS v(k, v)
WHERE c.connection_name = :'cname' AND c.parent_id IS NULL;

-- Admins: alle Rechte auf die Verbindung
INSERT INTO guacamole_connection_permission (entity_id, connection_id, permission)
SELECT e.entity_id, c.connection_id, p
FROM guacamole_entity e, guacamole_connection c,
     unnest(enum_range(NULL::guacamole_object_permission_type)) AS p
WHERE e.type = 'USER'
  AND e.name = ANY (string_to_array(:'admins', ','))
  AND c.connection_name = :'cname' AND c.parent_id IS NULL;

-- Gruppe für spätere normale Benutzer: nur Verbinden
INSERT INTO guacamole_connection_permission (entity_id, connection_id, permission)
SELECT e.entity_id, c.connection_id, 'READ'
FROM guacamole_entity e, guacamole_connection c
WHERE e.name = :'grp' AND e.type = 'USER_GROUP'
  AND c.connection_name = :'cname' AND c.parent_id IS NULL;
COMMIT;
SQL
ok "Verbindung '${TARGET_NAME}' → ${TARGET_HOST}:${TARGET_PORT}, Gruppe '${RDP_GROUP}' berechtigt"
else
  warn "Keine RDP-Verbindung angelegt. Später in der Weboberfläche: Einstellungen → Verbindungen → Neue Verbindung."
fi

# --------------------------- guacadmin deaktivieren --------------------------
step "Standardkonto guacadmin deaktivieren"
hash_password "$(gen_password)$(gen_password)"
psql_q -v phash="$HASH_HEX" -v psalt="$SALT_HEX" <<'SQL'
UPDATE guacamole_user
SET disabled = true,
    password_hash = decode(:'phash', 'hex'),
    password_salt = decode(:'psalt', 'hex'),
    password_date = now()
WHERE entity_id = (SELECT entity_id FROM guacamole_entity WHERE name = 'guacadmin' AND type = 'USER');
SQL
ok "guacadmin deaktiviert und mit Zufallspasswort versehen"

# ------------------------------ Backup + guacctl -----------------------------
step "Tägliches Backup einrichten"
mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"
cat > /usr/local/sbin/guacamole-backup <<EOF
#!/usr/bin/env bash
set -euo pipefail
cd "${INSTALL_DIR}"
TS="\$(date +%F_%H%M)"
docker compose exec -T postgres pg_dump -U guacamole_user guacamole_db | gzip > "${BACKUP_DIR}/guacamole-db_\${TS}.sql.gz"
tar -czf "${BACKUP_DIR}/guacamole-config_\${TS}.tar.gz" -C "${INSTALL_DIR}" docker-compose.yml .env
chmod 600 "${BACKUP_DIR}"/*
find "${BACKUP_DIR}" -type f -mtime +${BACKUP_KEEP_DAYS} -delete
echo "Backup erstellt: ${BACKUP_DIR}/guacamole-db_\${TS}.sql.gz"
EOF
chmod 700 /usr/local/sbin/guacamole-backup
cat > /etc/cron.d/guacamole-backup <<'EOF'
30 2 * * * root /usr/local/sbin/guacamole-backup >> /var/log/guacamole-backup.log 2>&1
EOF
/usr/local/sbin/guacamole-backup >/dev/null
ok "Täglich 02:30 nach ${BACKUP_DIR} (Aufbewahrung ${BACKUP_KEEP_DAYS} Tage), erstes Backup erstellt"

step "Verwaltungsbefehl guacctl installieren"
cat > /usr/local/sbin/guacctl <<EOF
#!/usr/bin/env bash
# guacctl – Verwaltung des Guacamole-Gateways
cd "${INSTALL_DIR}" || exit 1
case "\${1:-}" in
  status)   docker compose ps ;;
  logs)     docker compose logs --tail "\${2:-100}" -f ;;
  logs-rdp) docker compose logs --tail "\${2:-100}" -f guacd ;;
  logs-web) docker compose logs --tail "\${2:-100}" -f guacamole ;;
  restart)  docker compose restart ;;
  stop)     docker compose stop ;;
  start)    docker compose up -d ;;
  backup)   /usr/local/sbin/guacamole-backup ;;
  history)  docker compose exec -T postgres psql -U guacamole_user -d guacamole_db -c \\
              "SELECT username, connection_name, remote_host, start_date, end_date FROM guacamole_connection_history ORDER BY start_date DESC LIMIT \${2:-25};" ;;
  logins)   docker compose exec -T postgres psql -U guacamole_user -d guacamole_db -c \\
              "SELECT username, remote_host, start_date FROM guacamole_user_history ORDER BY start_date DESC LIMIT \${2:-25};" ;;
  *) echo "Verwendung: sudo guacctl {status|logs|logs-rdp|logs-web|history [n]|logins [n]|backup|restart|start|stop}" ;;
esac
EOF
chmod 750 /usr/local/sbin/guacctl
ok "sudo guacctl status | logs | history | logins | backup | restart"

# ------------------------------- Funktionstests ------------------------------
step "Funktionstests"
for i in $(seq 1 60); do
  curl -fsS -o /dev/null "http://localhost:${WEB_PORT}/" && break
  [[ $i -eq 60 ]] && die "Weboberfläche antwortet nicht. Siehe: sudo guacctl logs-web"
  sleep 2
done
ok "Weboberfläche erreichbar"

first_admin="${ADMIN_NAMES[0]}"
api_resp="$(curl -sS -X POST "http://localhost:${WEB_PORT}/api/tokens" \
  --data-urlencode "username=${first_admin}" \
  --data-urlencode "password=${PASSWORDS[$first_admin]}" || true)"
if grep -q "new-password" <<<"$api_resp"; then
  ok "Anmeldung von ${first_admin} funktioniert (Passwortwechsel wird verlangt)"
elif grep -q '"authToken"' <<<"$api_resp"; then
  ok "Anmeldung von ${first_admin} funktioniert"
else
  warn "Anmeldetest unklar. Antwort: $(head -c 200 <<<"$api_resp")"
fi

if [[ -z "$TARGET_HOST" ]]; then
  :
elif nc -z -w 5 "$TARGET_HOST" "$TARGET_PORT" 2>/dev/null; then
  ok "Zielserver ${TARGET_HOST}:${TARGET_PORT} erreichbar"
else
  warn "Zielserver ${TARGET_HOST}:${TARGET_PORT} NICHT erreichbar. RDP und Windows-Firewall prüfen (prepare-rdp-target.ps1)."
fi

# ---------------------------- Zugangsdaten sichern ---------------------------
umask 077
{
  echo "Apache Guacamole – Zugangsdaten (erstellt $(date '+%F %T'))"
  echo "=========================================================="
  echo "URL: http://${SERVER_IP}:${WEB_PORT}"
  echo
  for entry in "${GUAC_ADMINS[@]}"; do
    uname="${entry%%|*}"; fname="${entry#*|}"
    echo "${fname}"
    echo "  Benutzer:        ${uname}"
    echo "  Startpasswort:   ${PASSWORDS[$uname]}"
    echo
  done
  echo "Beim ersten Login muss ein neues Passwort gesetzt werden."
  echo "Danach meldet ihr euch auf dem Windows-Server mit eurem Windows-Konto an."
} > "$CRED_FILE"
chmod 600 "$CRED_FILE"

# ------------------------------- Zusammenfassung -----------------------------
echo
echo "${C_GREEN}==============================================================${C_OFF}"
echo "${C_GREEN}  Guacamole ${GUAC_VERSION} ist installiert und läuft.${C_OFF}"
echo "${C_GREEN}==============================================================${C_OFF}"
echo "  Weboberfläche:   http://${SERVER_IP}:${WEB_PORT}"
if [[ -n "$TARGET_HOST" ]]; then
  echo "  Verbindung:      ${TARGET_NAME} → ${TARGET_HOST}:${TARGET_PORT}"
else
  echo "  Verbindung:      noch keine (später in der Weboberfläche anlegen)"
fi
echo "  Installation:    ${INSTALL_DIR}"
echo "  Backups:         ${BACKUP_DIR} (täglich 02:30)"
echo "  Install-Log:     ${LOGFILE}"
echo "  Zugangsdaten:    ${CRED_FILE} (nur root lesbar)"
echo
echo "  Logs & Verlauf:  Weboberfläche → Einstellungen → Verlauf / Aktive Sitzungen"
echo "                   sudo guacctl history | logins | logs"
if [[ ${#WARNINGS[@]} -gt 0 ]]; then
  echo
  echo "${C_YELLOW}  Hinweise:${C_OFF}"
  for w in "${WARNINGS[@]}"; do echo "${C_YELLOW}   - ${w}${C_OFF}"; done
fi
echo
echo "  Zugangsdaten anzeigen (erscheinen nicht im Log):"
echo "    sudo cat ${CRED_FILE}"
echo "  Danach Passwörter weitergeben und die Datei löschen:"
echo "    sudo shred -u ${CRED_FILE}"
echo "===== Installation beendet: $(date) ====="

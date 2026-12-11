#!/usr/bin/env bash
# =============================================================================
#  pamlite-v8.sh
#
#   1. Sitzungsaufzeichnung mit Wiedergabe im Browser (Einstellungen → Verlauf)
#   2. Rechtlicher Hinweis auf der Anmeldeseite
#   3. Eigenes Favicon und Seitentitel
#   4. Dark Mode (folgt automatisch dem Betriebssystem)
#   5. Gestaltete MFA-Seite (QR-Code und Code-Eingabe)
#
#  - sichert vorher Compose-Datei, Branding-Datei und Datenbank
#  - prüft am Ende jede Funktion einzeln und zeigt einen Bericht
#  - stellt bei einem Fehler automatisch den vorherigen Zustand wieder her
#  - protokolliert alles nach /var/log/pamlite-v8.log
#
#  Aufruf: sudo bash pamlite-v8.sh
# =============================================================================
set -Eeuo pipefail

INSTALL_DIR="/opt/guacamole"
COMPOSE="${INSTALL_DIR}/docker-compose.yml"
EXT_DIR="${INSTALL_DIR}/home/extensions"
JAR="${EXT_DIR}/pamlite-branding.jar"
REC_DIR="${INSTALL_DIR}/recordings"
REC_IN="/var/lib/guacamole/recordings"
REC_KEEP_DAYS="90"
GUAC_VERSION="1.6.0"
WEB_PORT="8080"
LOG="/var/log/pamlite-v8.log"
TS="$(date +%F_%H%M%S)"
BACKUP_DIR="${INSTALL_DIR}/backup-v8-${TS}"
BACKED_UP=0

C_GREEN=$'\e[1;32m'; C_YELLOW=$'\e[1;33m'; C_RED=$'\e[1;31m'; C_BLUE=$'\e[1;34m'; C_OFF=$'\e[0m'
step() { echo; echo "${C_BLUE}==> $*${C_OFF}"; }
ok()   { echo "${C_GREEN}    ✔ $*${C_OFF}"; }
warn() { echo "${C_YELLOW}    ⚠ $*${C_OFF}"; }
fail() { echo "${C_RED}    ✖ $*${C_OFF}"; }

[[ $EUID -eq 0 ]] || { echo "Bitte mit sudo ausführen: sudo bash $0"; exit 1; }
touch "$LOG"; chmod 600 "$LOG"
exec > >(tee -a "$LOG") 2>&1
echo "===== pamlite v8 gestartet: $(date) ====="

http_code() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://localhost:${WEB_PORT}$1" 2>/dev/null || echo 000; }
wait_for_web() {
  for _ in $(seq 1 75); do
    [[ "$(http_code /)" == "200" ]] && return 0
    sleep 2
  done
  return 1
}
psql_q() {
  docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -q -tA \
    -U guacamole_user -d guacamole_db "$@"
}

rollback() {
  trap - ERR
  echo
  fail "Stelle den vorherigen Zustand wieder her …"
  cd "$INSTALL_DIR"
  cp -a "${BACKUP_DIR}/docker-compose.yml" "$COMPOSE"
  cp -a "${BACKUP_DIR}/pamlite-branding.jar" "$JAR"
  rm -f /etc/cron.d/pamlite-recording
  docker compose up -d --remove-orphans >/dev/null 2>&1 || true
  if wait_for_web; then
    warn "Vorheriger Zustand läuft wieder."
  else
    fail "Guacamole antwortet auch im alten Zustand nicht – bitte sudo bash fix-pamlite.sh ausführen."
  fi
  echo
  echo "  Letzte Meldungen von Guacamole:"
  docker compose logs --tail 300 guacamole 2>/dev/null | grep -iE "error|exception|severe|failed" | tail -n 12 || true
  echo
  echo "${C_YELLOW}  Bitte ein Foto dieser Ausgabe schicken. Vollständiges Protokoll: ${LOG}${C_OFF}"
  exit 1
}

on_err() {
  fail "Fehler in Zeile $1: $2"
  if (( BACKED_UP )); then rollback; fi
  echo "  Es wurde noch nichts verändert. Protokoll: ${LOG}"
  exit 1
}
trap 'on_err $LINENO "$BASH_COMMAND"' ERR

# ------------------------------------------------------------------ 1. Prüfen
step "1/7 Voraussetzungen prüfen"
[[ -d "$INSTALL_DIR" ]] || { fail "${INSTALL_DIR} fehlt."; exit 1; }
cd "$INSTALL_DIR"
[[ -f "$COMPOSE" ]] || { fail "docker-compose.yml fehlt – zuerst sudo bash fix-pamlite.sh ausführen."; exit 1; }
[[ -f .env ]] || { fail ".env fehlt."; exit 1; }
command -v python3 >/dev/null || { fail "python3 fehlt."; exit 1; }
docker compose ps --status running --services | grep -x postgres >/dev/null \
  || { fail "Die Datenbank läuft nicht – zuerst sudo bash fix-pamlite.sh ausführen."; exit 1; }
if [[ ! -f "$JAR" ]]; then
  fail "${JAR} fehlt – zuerst sudo bash fix-pamlite.sh mit der Branding-Datei ausführen."; exit 1
fi
python3 - "$JAR" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
missing = [n for n in ("images/logo.png", "translations/de.json", "translations/en.json") if n not in z.namelist()]
if missing:
    raise SystemExit("Branding-Datei unvollständig, es fehlt: " + ", ".join(missing))
PY
ok "Installation, Datenbank und Branding-Datei vorhanden"

# ---------------------------------------------------------------- 2. Sichern
step "2/7 Sicherung erstellen"
mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"
cp -a "$COMPOSE" "$JAR" "$BACKUP_DIR/"
docker compose exec -T postgres pg_dump -U guacamole_user guacamole_db | gzip > "${BACKUP_DIR}/datenbank.sql.gz"
[[ -s "${BACKUP_DIR}/datenbank.sql.gz" ]]
BACKED_UP=1
ok "Gesichert nach ${BACKUP_DIR}"

# ------------------------------------------------------ 3. Aufzeichnungsordner
step "3/7 Ordner für Sitzungsaufzeichnungen vorbereiten"
mkdir -p "$REC_DIR"
GUACD_UID="$(docker run --rm --entrypoint id "guacamole/guacd:${GUAC_VERSION}" -u 2>/dev/null | tr -dc '0-9' || true)"
GUAC_GID="$(docker run --rm --entrypoint id "guacamole/guacamole:${GUAC_VERSION}" -g 2>/dev/null | tr -dc '0-9' || true)"
[[ -n "$GUACD_UID" ]] || GUACD_UID=1000
[[ -n "$GUAC_GID" ]] || GUAC_GID=1001
chown "${GUACD_UID}:${GUAC_GID}" "$REC_DIR"
chmod 2770 "$REC_DIR"
ok "${REC_DIR} (guacd-Benutzer ${GUACD_UID}, guacamole-Gruppe ${GUAC_GID})"

# ---------------------------------------------------------- 4. Compose-Datei
step "4/7 docker-compose.yml aktualisieren"
TOTP_LINES=""
if grep -q 'TOTP_ENABLED' "${BACKUP_DIR}/docker-compose.yml"; then
  ISSUER="$(grep -oP 'TOTP_ISSUER:\s*"?\K[^"]+' "${BACKUP_DIR}/docker-compose.yml" || true)"
  TOTP_LINES=$'      TOTP_ENABLED: "true"\n      TOTP_ISSUER: "'"${ISSUER:-pamlite}"'"'
fi
{
  cat <<YML
services:
  guacd:
    image: guacamole/guacd:${GUAC_VERSION}
    restart: unless-stopped
    volumes:
      - ./recordings:${REC_IN}

  postgres:
    image: postgres:16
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
      GUACAMOLE_HOME: /etc/guacamole-custom
      RECORDING_SEARCH_PATH: ${REC_IN}
YML
  if [[ -n "$TOTP_LINES" ]]; then echo "$TOTP_LINES"; fi
  cat <<YML
    volumes:
      - ./home:/etc/guacamole-custom:ro
      - ./recordings:${REC_IN}:ro
    ports:
      - "${WEB_PORT}:8080"
YML
} > "$COMPOSE"
chmod 640 "$COMPOSE"
docker compose config -q
if [[ -n "$TOTP_LINES" ]]; then ok "MFA bleibt aktiv"; else warn "MFA war nicht aktiv – bleibt aus (enable-mfa.sh)"; fi
ok "Aufzeichnung und Wiedergabe eingetragen"

# ------------------------------------------------------- 5. Branding-Datei
step "5/7 Design, Hinweis, Favicon, Dark Mode und MFA-Seite einbauen"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "${WORK}/guac-manifest.json" <<'JSON'
{
  "guacamoleVersion": "1.6.0",
  "name": "pamlite Branding",
  "namespace": "pamlite-branding",
  "css": [ "pamlite.css" ],
  "js": [ "pamlite.js" ],
  "translations": [ "translations/de.json", "translations/en.json" ],
  "resources": {
    "images/logo.png": "image/png",
    "images/favicon.png": "image/png",
    "images/favicon-192.png": "image/png"
  }
}
JSON

cat > "${WORK}/pamlite.js" <<'JS'
/*
 * pamlite v8 – Zusatzfunktionen für die Guacamole-Oberfläche
 *  - eigenes Favicon und Seitentitel
 *  - Erkennung laufender Sitzungen (blendet den Kopfbereich aus)
 *  - Erkennung von Verbindungsgruppen für das Layout
 */
(function () {
    'use strict';

    var BASE = 'app/ext/pamlite-branding/images/';
    window.PAMLITE_VERSION = 'pamlite-v8';

    function setFavicon() {
        var head = document.head || document.getElementsByTagName('head')[0];
        if (!head) return;
        var links = head.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]');
        if (!links.length) {
            var l = document.createElement('link');
            l.rel = 'icon';
            head.appendChild(l);
            links = [l];
        }
        for (var i = 0; i < links.length; i++) {
            var link = links[i];
            var big = link.rel === 'apple-touch-icon' || /144|192/.test(link.getAttribute('sizes') || '');
            var want = BASE + (big ? 'favicon-192.png' : 'favicon.png');
            if (link.getAttribute('href') !== want) {
                link.setAttribute('href', want);
                link.setAttribute('type', 'image/png');
            }
        }
        if (/apache guacamole/i.test(document.title)) document.title = 'pamlite';
    }

    function markClient() {
        if (!document.body) return;
        var inClient = location.hash.indexOf('#/client/') === 0;
        if (document.body.classList.contains('pl-client') !== inClient)
            document.body.classList.toggle('pl-client', inClient);
    }

    function markGroups() {
        var items = document.querySelectorAll('.all-connections .list-item');
        for (var i = 0; i < items.length; i++) {
            var isGroup = !!items[i].querySelector('.list-item, .children');
            if (items[i].classList.contains('pl-group') !== isGroup)
                items[i].classList.toggle('pl-group', isGroup);
        }
    }

    var scheduled = false;
    function run() {
        scheduled = false;
        try { setFavicon(); } catch (e) { /* ignorieren */ }
        try { markClient(); } catch (e) { /* ignorieren */ }
        try { markGroups(); } catch (e) { /* ignorieren */ }
    }
    function schedule() {
        if (scheduled) return;
        scheduled = true;
        setTimeout(run, 60);
    }

    function start() {
        run();
        try {
            new MutationObserver(schedule).observe(document.documentElement,
                { childList: true, subtree: true });
        } catch (e) {
            setInterval(run, 1500);
        }
        window.addEventListener('hashchange', schedule);
    }

    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start);
    else start();
})();
JS

cat > "${WORK}/pamlite.css" <<'CSS'
/* pamlite – Branding für Apache Guacamole (v4) */

/* =====================================================================
   Anmeldeseite
   ===================================================================== */

.login-ui {
  background: #ffffff !important;
  font-family: "Open Sans", "Segoe UI", Arial, sans-serif !important;
  color: #222222;
}
.login-ui .login-dialog,
.login-ui .login-dialog form,
.login-ui .login-dialog .login-fields {
  background: transparent !important;
  border: none !important;
  box-shadow: none !important;
}
.login-ui .login-dialog {
  width: 100% !important;
  max-width: 22rem !important;
}
.login-ui .login-dialog .logo {
  background-image: url('app/ext/pamlite-branding/images/logo.png') !important;
  background-size: contain !important;
  background-repeat: no-repeat !important;
  background-position: center !important;
  width: 17rem !important;
  height: 5.5rem !important;
  max-width: 100%;
  margin: 0 auto 3.5rem auto !important;
}
.login-ui .login-dialog .version {
  display: none !important;
}
.login-ui .login-fields .labeled-field {
  position: relative !important;
  width: 15rem !important;
  height: 2.6rem !important;
  margin: 0 auto 1.8rem auto !important;
  padding: 0 !important;
}
.login-ui .login-fields .labeled-field .form-field,
.login-ui .login-fields .labeled-field .form-field > * {
  margin: 0 !important;
  padding: 0 !important;
}
.login-ui .login-fields .labeled-field input {
  box-sizing: border-box !important;
  width: 100% !important;
  height: 2.6rem !important;
  margin: 0 !important;
  padding: 0 !important;
  border: none !important;
  border-bottom: 3px solid #2dc75c !important;
  border-radius: 0 !important;
  background: transparent !important;
  box-shadow: none !important;
  outline: none !important;
  text-align: center !important;
  font-family: inherit !important;
  font-size: 1.25rem !important;
  line-height: 2.4rem !important;
  color: #222222 !important;
}
.login-ui .login-fields .labeled-field input:focus {
  border-bottom-color: #1c5e20 !important;
}
.login-ui .login-fields .labeled-field .field-header {
  position: absolute !important;
  top: 0 !important;
  left: 0 !important;
  right: 0 !important;
  height: 2.4rem !important;
  margin: 0 !important;
  padding: 0 !important;
  text-align: center !important;
  font-size: 1.25rem !important;
  line-height: 2.4rem !important;
  color: #222222 !important;
  opacity: 1 !important;
  pointer-events: none !important;
  z-index: 1;
}
.login-ui .login-fields .labeled-field:focus-within .field-header,
.login-ui .login-fields .labeled-field:not(.empty) .field-header {
  visibility: hidden !important;
}
.login-ui .login-dialog .buttons {
  text-align: center !important;
  margin-top: 2.2rem !important;
  padding: 0 !important;
}
.login-ui .login-dialog .buttons input[type="submit"] {
  display: block !important;
  width: 15rem !important;
  margin: 0 auto !important;
  padding: 0.65rem 0 !important;
  background: #1c5e20 !important;
  border: none !important;
  border-radius: 6px !important;
  box-shadow: none !important;
  color: #ffffff !important;
  font-family: inherit !important;
  font-size: 1rem !important;
  font-weight: 600 !important;
  letter-spacing: 0.02em;
  cursor: pointer;
}
.login-ui .login-dialog .buttons input[type="submit"]:hover {
  background: #419b44 !important;
}
.login-ui.initial .login-dialog .buttons input.continue-login,
.login-ui.continuation .login-dialog .buttons input.login {
  display: none !important;
}
.login-ui.error p.login-error {
  color: #c62828 !important;
  text-align: center !important;
}
/* =====================================================================
   Nach dem Login – pamlite Design v8
   ===================================================================== */
:root {
  --pl-900:#0b2410; --pl-800:#123a18; --pl-700:#1c5e20; --pl-600:#2a7a31;
  --pl-500:#419b44; --pl-400:#2dc75c; --pl-100:#e6f6ea; --pl-50:#f3faf5;
  --pl-bg:#f4f6f5; --pl-card:#ffffff; --pl-text:#122016; --pl-muted:#64746a;
  --pl-line:#e3e9e5;
  --pl-shadow:0 1px 2px rgba(10,30,15,.05),0 8px 24px rgba(10,30,15,.07);
  --pl-shadow-lg:0 2px 6px rgba(10,30,15,.06),0 22px 48px rgba(10,40,18,.16);
  --pl-font:"Segoe UI Variable Display","Segoe UI",system-ui,-apple-system,"Helvetica Neue",Arial,sans-serif;
}
@keyframes pl-rise { from { opacity:0; transform:translateY(10px); } to { opacity:1; transform:none; } }

.login-ui { z-index:10000 !important; }

/* ---------- Grundfläche mit dunkelgrünem Kopfbereich ---------- */
body {
  background:
    radial-gradient(700px 320px at 88% -60px, rgba(45,199,92,.35), transparent 70%),
    radial-gradient(600px 300px at 10% 0, rgba(65,155,68,.25), transparent 70%),
    linear-gradient(160deg, var(--pl-900) 0%, var(--pl-800) 45%, var(--pl-700) 100%) top / 100% 330px no-repeat,
    var(--pl-bg) !important;
  color: var(--pl-text) !important;
  font-family: var(--pl-font) !important;
  -webkit-font-smoothing: antialiased;
  min-height: 100vh;
}

/* Titel im Kopfbereich */
body::before {
  content: "Privileged Access Gateway";
  display: block;
  padding: 108px 2.75rem 8px 2.75rem;
  color: #ffffff;
  font-size: 2rem;
  font-weight: 700;
  letter-spacing: -.02em;
  line-height: 1.5;
}
/* Logo-Plakette oben links */
body::after {
  content: "";
  position: absolute;
  top: 22px; left: 2.75rem;
  width: 148px; height: 46px;
  border-radius: 12px;
  background: #ffffff url('app/ext/pamlite-branding/images/logo.png') no-repeat center / auto 26px;
  box-shadow: 0 6px 20px rgba(0,0,0,.18);
  z-index: 5;
}

/* Nicht in der RDP-Sitzung anzeigen */
body:has(.client-view), body:has(guac-client) { background: #000 !important; }
body:has(.client-view)::before, body:has(guac-client)::before,
body:has(.client-view)::after,  body:has(guac-client)::after { display: none !important; }

/* ---------- Benutzermenü oben rechts (Glas-Optik) ---------- */
body:not(:has(.client-view)):not(:has(guac-client)) .header .user-menu {
  position: absolute !important; top: 24px; right: 2.75rem; z-index: 6;
}
body:not(:has(.client-view)):not(:has(guac-client)) .user-menu .menu-dropdown {
  background-color: rgba(255,255,255,.10) !important;
  border: 1px solid rgba(255,255,255,.28) !important;
  border-radius: 999px !important;
  backdrop-filter: blur(10px);
  box-shadow: none !important;
  transition: background-color .15s ease;
}
body:not(:has(.client-view)):not(:has(guac-client)) .user-menu .menu-dropdown:hover {
  background-color: rgba(255,255,255,.20) !important;
}
body:not(:has(.client-view)):not(:has(guac-client)) .user-menu .menu-dropdown .menu-title {
  color: #ffffff !important; font-weight: 600 !important;
  padding: .55em 2.3em .55em 2.5em !important;
}
.menu-dropdown .menu-contents {
  margin-top: 10px !important;
  background-color: #fff !important;
  border: 1px solid var(--pl-line) !important;
  border-radius: 14px !important;
  box-shadow: var(--pl-shadow-lg) !important;
  overflow: hidden; padding: 6px !important;
}
.menu-dropdown .menu-contents li a {
  color: var(--pl-text) !important; border-radius: 9px;
  padding: .6em 1em .6em 2.7em !important;
  background-position: .85em center !important;
}
.menu-dropdown .menu-contents li a:hover {
  background-color: var(--pl-100) !important; color: var(--pl-700) !important;
}

/* ---------- Abschnitts-Überschriften ---------- */
.header {
  background: transparent !important; border: none !important; box-shadow: none !important;
  padding: 1.75rem 2.75rem .9rem 2.75rem !important;
  display: flex; align-items: center; justify-content: space-between;
}
.header h2 {
  margin: 0 !important; color: rgba(255,255,255,.75) !important;
  font-size: .8rem !important; font-weight: 700 !important;
  text-transform: uppercase !important; letter-spacing: .14em !important;
}
/* Überschriften unterhalb des Kopfbereichs dunkel */
.recent-connections + .header h2,
.page-list ~ .header h2,
.settings .header h2 {
  color: var(--pl-muted) !important;
}

/* ---------- Suchfeld ---------- */
.filter input, input.search-string {
  min-width: 18rem;
  border: 1px solid var(--pl-line) !important;
  border-radius: 12px !important;
  padding: .7em 1em .7em 2.4em !important;
  background-color: var(--pl-card) !important; color: var(--pl-text) !important;
  box-shadow: var(--pl-shadow) !important;
  outline: none !important; font: inherit !important; font-size: .95rem !important;
}
.filter input:focus, input.search-string:focus {
  border-color: var(--pl-400) !important;
  box-shadow: 0 0 0 4px rgba(45,199,92,.18) !important;
}

/* ---------- Zuletzt verwendet: grosse Karten ---------- */
.recent-connections {
  display: grid !important;
  grid-template-columns: repeat(auto-fill, minmax(280px, 1fr));
  gap: 1.5rem;
  padding: .25rem 2.75rem 1rem 2.75rem !important;
  border: none !important; text-align: left !important;
}
.recent-connections .connection {
  display: flex !important; flex-direction: column;
  width: auto !important; margin: 0 !important; padding: 10px !important;
  background-color: var(--pl-card) !important;
  border: 1px solid rgba(255,255,255,.6) !important;
  border-radius: 20px !important;
  box-shadow: var(--pl-shadow-lg) !important;
  transition: transform .2s ease, box-shadow .2s ease;
  animation: pl-rise .35s ease both;
  cursor: pointer;
}
.recent-connections .connection:nth-child(2) { animation-delay: .05s; }
.recent-connections .connection:nth-child(3) { animation-delay: .10s; }
.recent-connections .connection:nth-child(4) { animation-delay: .15s; }
.recent-connections .connection:hover {
  transform: translateY(-6px);
  box-shadow: 0 0 0 2px var(--pl-400), var(--pl-shadow-lg) !important;
}
.recent-connections .connection .thumbnail {
  position: relative;
  width: 100% !important; height: auto !important; aspect-ratio: 16 / 10;
  margin: 0 !important; padding: 0 !important;
  display: block !important;
  border-radius: 14px; overflow: hidden;
  background-color: #0d1a11 !important;
}
.recent-connections .connection .thumbnail img,
.recent-connections .connection .thumbnail canvas {
  display: block; width: 100% !important; height: 100% !important;
  object-fit: cover; border: none !important; box-shadow: none !important;
  transition: transform .35s ease;
}
.recent-connections .connection:hover .thumbnail img,
.recent-connections .connection:hover .thumbnail canvas { transform: scale(1.04); }
.recent-connections .connection .caption {
  display: flex !important; align-items: center; justify-content: space-between;
  padding: .9rem .5rem .35rem .5rem !important; text-align: left !important;
}
.recent-connections .connection .caption .name {
  color: var(--pl-text) !important; font-size: 1.05rem !important; font-weight: 650 !important;
}
.recent-connections .connection .caption::after {
  content: "Öffnen";
  font-size: .78rem; font-weight: 700;
  color: var(--pl-700); background: var(--pl-100);
  padding: .35em .8em; border-radius: 999px;
  transition: background .15s ease, color .15s ease;
}
.recent-connections .connection:hover .caption::after { background: var(--pl-700); color: #fff; }

/* ---------- Alle Verbindungen: Kachel-Raster ---------- */
.all-connections { padding: .25rem 2.75rem 3.5rem 2.75rem !important; border: none !important; }
/* Die ganze Kachel ist die Karte (inkl. Zusatzinfo «In Benutzung …») */
.all-connections .list-item {
  display: inline-block !important; vertical-align: top;
  width: 300px; max-width: 100%; box-sizing: border-box;
  margin: 0 1rem 1rem 0 !important;
  padding: 1rem 1.1rem !important;
  background-color: var(--pl-card) !important;
  border: 1px solid var(--pl-line) !important;
  border-radius: 16px !important;
  box-shadow: var(--pl-shadow) !important;
  transition: transform .18s ease, box-shadow .18s ease, border-color .18s ease;
  animation: pl-rise .35s ease both;
  cursor: pointer;
}
.all-connections .list-item:hover {
  transform: translateY(-3px);
  border-color: rgba(45,199,92,.7) !important;
  box-shadow: var(--pl-shadow-lg) !important;
}
/* Innere Elemente neutral */
.all-connections .list-item .caption,
.all-connections .list-item .caption > *,
.all-connections .list-item .connection {
  background: transparent !important; border: none !important; box-shadow: none !important;
  margin: 0 !important; padding: 0 !important;
}
/* Icon und Name nebeneinander – egal wie tief verschachtelt */
.all-connections .list-item :has(> .icon) {
  display: flex !important; flex-wrap: wrap; align-items: center; column-gap: .9rem; row-gap: 0;
  text-decoration: none !important;
}
.all-connections .list-item .icon {
  flex: 0 0 46px;
  width: 46px !important; height: 46px !important; margin: 0 !important;
  border-radius: 12px;
  background-color: var(--pl-100) !important;
  background-position: center !important; background-size: 22px 22px !important;
  background-repeat: no-repeat !important;
}
.all-connections .list-item .name {
  display: flex !important; flex-direction: column;
  flex: 1 1 0; min-width: 0;
  color: var(--pl-text) !important; font-size: 1rem !important; font-weight: 650 !important;
  line-height: 1.3; margin: 0 !important;
  white-space: normal;
}
.all-connections .list-item .name::after {
  content: "Klicken zum Verbinden";
  font-size: .8rem; font-weight: 400; color: var(--pl-muted);
  margin-top: .1rem;
}
.all-connections .list-item:hover .name::after { content: "Jetzt verbinden →"; color: var(--pl-600); }

/* Zusatzinfo «In Benutzung durch … Benutzer» unter dem Namen */
.all-connections .list-item .caption ~ *,
.all-connections .list-item .connection ~ *,
.all-connections .list-item .name ~ * {
  flex-basis: 100%;
  display: block;
  margin: .35rem 0 0 calc(46px + .9rem) !important;
  font-size: .8rem !important; font-style: normal !important; font-weight: 600 !important;
  color: var(--pl-600) !important;
}
.all-connections .list-item .caption ~ .ng-hide,
.all-connections .list-item .connection ~ .ng-hide,
.all-connections .list-item .name ~ .ng-hide { display: none !important; }

/* ---------- Schaltflächen ---------- */
button, a.button, input[type="submit"], input[type="button"] {
  background-color: var(--pl-700) !important; color: #fff !important;
  border: none !important; border-radius: 10px !important;
  box-shadow: 0 1px 2px rgba(10,30,15,.15), inset 0 1px 0 rgba(255,255,255,.12) !important;
  font-family: inherit !important; font-weight: 600 !important;
  padding: .6em 1.25em !important; cursor: pointer;
  transition: background-color .12s ease, transform .12s ease;
}
button:hover, a.button:hover, input[type="submit"]:hover, input[type="button"]:hover {
  background-color: var(--pl-600) !important;
}
button:active, a.button:active, input[type="submit"]:active { transform: translateY(1px); }
button.danger, a.button.danger, input[type="submit"].danger { background-color: #c62828 !important; }
button.danger:hover, a.button.danger:hover { background-color: #e53935 !important; }
button:disabled, input[type="submit"]:disabled { background-color: #a9b8ad !important; cursor: default; }
.login-ui .login-dialog .buttons input[type="submit"] { background-color: #1c5e20 !important; border-radius: 8px !important; }
.login-ui .login-dialog .buttons input[type="submit"]:hover { background-color: #419b44 !important; }

/* ---------- Einstellungen ---------- */
.page-list { padding: 0 2.75rem !important; }
.page-list ul {
  display: inline-flex !important; gap: 4px; flex-wrap: wrap;
  padding: 5px !important; margin: 0 0 1.5rem 0 !important;
  background-color: rgba(255,255,255,.12) !important;
  border: 1px solid rgba(255,255,255,.22) !important;
  border-radius: 14px !important;
  backdrop-filter: blur(10px);
}
.page-list li { list-style: none; }
.page-list li a {
  display: block; color: rgba(255,255,255,.85) !important;
  background-color: transparent !important; border: none !important;
  border-radius: 10px !important; padding: .6em 1.1em !important;
  font-weight: 600 !important; text-decoration: none !important;
  transition: background-color .12s ease, color .12s ease;
}
.page-list li a:hover { background-color: rgba(255,255,255,.12) !important; color: #fff !important; }
.page-list li a.current { background-color: #fff !important; color: var(--pl-700) !important; }

.settings, .manage-connection, .manage-user, .manage-user-group {
  margin: 0 2.75rem 3rem 2.75rem !important;
  padding: 1.5rem 1.75rem !important;
  background-color: var(--pl-card) !important;
  border: 1px solid var(--pl-line) !important;
  border-radius: 20px !important;
  box-shadow: var(--pl-shadow-lg) !important;
  animation: pl-rise .3s ease both;
}
table.sorted {
  width: 100%;
  background-color: var(--pl-card) !important; border: 1px solid var(--pl-line) !important;
  border-radius: 14px !important; border-collapse: separate !important;
  border-spacing: 0 !important; overflow: hidden;
}
table.sorted th {
  background-color: var(--pl-50) !important; color: var(--pl-muted) !important;
  font-size: .75rem !important; font-weight: 700 !important;
  text-transform: uppercase; letter-spacing: .08em;
  border: none !important; border-bottom: 1px solid var(--pl-line) !important;
  padding: .85em 1.1em !important; text-align: left;
}
table.sorted td {
  border: none !important; border-top: 1px solid var(--pl-line) !important;
  padding: .8em 1.1em !important;
}
table.sorted tr:first-child td { border-top: none !important; }
table.sorted tbody tr { transition: background-color .1s ease; }
table.sorted tbody tr:hover td { background-color: var(--pl-50) !important; }

.form-field input[type="text"], .form-field input[type="password"],
.form-field input[type="number"], .form-field input[type="email"],
.form-field select, .form-field textarea {
  border: 1px solid var(--pl-line); border-radius: 10px;
  padding: .5em .8em; background-color: var(--pl-card); color: var(--pl-text); font-family: inherit;
  transition: border-color .12s ease, box-shadow .12s ease;
}
.form-field input:focus, .form-field select:focus, .form-field textarea:focus {
  border-color: var(--pl-400); box-shadow: 0 0 0 4px rgba(45,199,92,.16); outline: none;
}
.form .caption, .form-group > .caption {
  color: var(--pl-700) !important; font-weight: 700 !important;
}
input[type="checkbox"], input[type="radio"] { accent-color: var(--pl-500); }
a { color: var(--pl-700); }
a:hover { color: var(--pl-500); }

/* ---------- Dialoge ---------- */
.notification {
  border: none !important; border-radius: 18px !important; overflow: hidden;
  box-shadow: 0 30px 70px rgba(10,30,15,.30) !important;
}
.notification .title-bar { background-color: var(--pl-700) !important; color: #fff !important; }

/* ---------- Scrollbalken ---------- */
::-webkit-scrollbar { width: 10px; height: 10px; }
::-webkit-scrollbar-thumb { background: #c5d3c9; border-radius: 10px; border: 2px solid var(--pl-bg); }
::-webkit-scrollbar-thumb:hover { background: #a3b8aa; }

/* ---------- Kleine Bildschirme ---------- */
@media (max-width: 700px) {
  body::before { font-size: 1.4rem; padding: 96px 1.25rem 8px 1.25rem; }
  body::after { left: 1.25rem; }
  .header, .recent-connections, .all-connections, .page-list { padding-left: 1.25rem !important; padding-right: 1.25rem !important; }
  .all-connections .list-item { width: 100%; margin-right: 0 !important; }
  body:not(:has(.client-view)):not(:has(guac-client)) .header .user-menu { right: 1.25rem; }
}

/* =====================================================================
   pamlite v8 – Zusatzfunktionen
   ===================================================================== */

/* ---------- Rechtlicher Hinweis auf der Anmeldeseite ---------- */
.login-ui .login-dialog::after {
  content: "\1F512\00A0 Nur für berechtigte Personen. Alle Zugriffe werden protokolliert und Sitzungen aufgezeichnet.";
  display: block;
  max-width: 19rem;
  margin: 2.75rem auto 0 auto;
  padding-top: 1.1rem;
  border-top: 1px solid #e3e9e5;
  color: #6b7a6b;
  font-size: .78rem;
  line-height: 1.55;
  text-align: center;
}

/* ---------- MFA-Seite (Code-Eingabe und QR-Code) ---------- */
.login-ui.continuation .login-dialog { max-width: 27rem !important; }
.login-ui.continuation .login-dialog .logo {
  height: 4rem !important; margin-bottom: 1.75rem !important;
}
.login-ui.continuation .login-fields::before {
  content: "Zwei-Faktor-Anmeldung";
  display: block; text-align: center;
  margin: 0 0 1.25rem 0;
  color: #17231a; font-size: 1.2rem; font-weight: 700; letter-spacing: -.01em;
}
.login-ui.continuation .login-fields .labeled-field {
  height: auto !important; width: 100% !important; max-width: 24rem !important;
}
.login-ui.continuation .login-fields .labeled-field .field-header {
  position: static !important; height: auto !important;
  line-height: 1.4 !important; margin: 0 0 .6rem 0 !important;
  font-size: .72rem !important; font-weight: 700 !important;
  text-transform: uppercase; letter-spacing: .12em;
  color: #6b7a6b !important; visibility: visible !important;
}
.login-ui.continuation .login-fields .labeled-field input {
  display: block !important; width: 12rem !important; margin: .4rem auto 0 auto !important;
  font-size: 1.4rem !important; font-weight: 700 !important;
  letter-spacing: .35em !important; text-indent: .35em;
}
.totp-enroll, .totp-enroll p {
  text-align: center !important; color: #4f5f54 !important;
  font-size: .88rem !important; line-height: 1.55 !important;
}
.totp-enroll p { margin: .25rem 0 1rem 0 !important; }
.totp-qr-code {
  display: block !important; width: max-content;
  margin: .25rem auto 1rem auto !important; padding: 14px !important;
  background: #ffffff !important;
  border: 1px solid #e3e9e5 !important; border-radius: 20px !important;
  box-shadow: 0 0 0 6px rgba(45,199,92,.10), 0 12px 30px rgba(16,40,20,.12) !important;
}
.totp-qr-code img, img.totp-qr-code {
  display: block; width: 190px !important; height: 190px !important;
  image-rendering: pixelated;
}
img.totp-qr-code { padding: 12px !important; box-sizing: content-box; }
.totp-details-header, .totp-details-toggle, .totp-show-details, .totp-hide-details {
  font-size: .8rem !important; font-weight: 600; color: #2a7a31 !important; cursor: pointer;
}
.totp-details {
  margin: .5rem auto 1rem auto !important; font-size: .76rem !important;
  border-collapse: collapse; background: #f6faf7; border-radius: 10px; overflow: hidden;
}
.totp-details th { text-align: right; padding: .3rem .7rem; color: #6b7a6b; font-weight: 600; }
.totp-details td {
  text-align: left; padding: .3rem .7rem; word-break: break-all;
  font-family: ui-monospace, "Cascadia Mono", Consolas, monospace;
}

/* ---------- Gruppen in «Alle Verbindungen» ---------- */
.all-connections .list-item.pl-group {
  display: block !important; width: auto !important;
  margin: 0 0 1.75rem 0 !important; padding: 0 !important;
  background: transparent !important; border: none !important; box-shadow: none !important;
  animation: none; cursor: default; transform: none !important;
}
.all-connections .list-item.pl-group:hover { transform: none !important; box-shadow: none !important; }
.all-connections .list-item.pl-group .caption ~ :has(.list-item),
.all-connections .list-item.pl-group .connection ~ :has(.list-item) {
  margin: 1rem 0 0 0 !important; font: inherit !important; color: inherit !important;
  flex-basis: auto;
}
.all-connections .list-item.pl-group .name::after { display: none; }
.all-connections .list-item.pl-group .list-item:not(.pl-group) .name::after { display: block; }
.all-connections .list-item.pl-group > * > :has(> .icon) .name,
.all-connections .list-item.pl-group > :has(> .icon) .name {
  font-size: 1.05rem !important;
}

/* ---------- Laufende Sitzung ---------- */
body.pl-client { background: #000 !important; }
body.pl-client::before, body.pl-client::after { display: none !important; }

/* =====================================================================
   Dark Mode – folgt automatisch der Einstellung des Betriebssystems
   ===================================================================== */
@media (prefers-color-scheme: dark) {
  :root {
    --pl-bg:#0c1310; --pl-card:#141e18; --pl-text:#e4ede6; --pl-muted:#91a297;
    --pl-line:#233029; --pl-100:#1b3022; --pl-50:#17231b;
    --pl-shadow:0 1px 2px rgba(0,0,0,.45),0 8px 24px rgba(0,0,0,.35);
    --pl-shadow-lg:0 2px 6px rgba(0,0,0,.5),0 22px 48px rgba(0,0,0,.55);
  }
  html, body { color-scheme: dark; }
  body {
    background:
      radial-gradient(700px 320px at 88% -60px, rgba(45,199,92,.22), transparent 70%),
      radial-gradient(600px 300px at 10% 0, rgba(65,155,68,.16), transparent 70%),
      linear-gradient(160deg, #06150a 0%, #0c2611 45%, #123c18 100%) top / 100% 330px no-repeat,
      var(--pl-bg) !important;
  }
  .settings, .manage-connection, .manage-user, .manage-user-group,
  .settings *, .manage-connection *, .manage-user *, .manage-user-group * {
    border-color: var(--pl-line);
  }
  .settings, .manage-connection, .manage-user, .manage-user-group { color: var(--pl-text) !important; }
  .all-connections .list-item .icon { background-color: #cfe9d6 !important; }
  .notification { background-color: var(--pl-card) !important; color: var(--pl-text) !important; }
  .recent-connections .connection { border-color: var(--pl-line) !important; }
  .recent-connections .connection .caption::after { background: #1b3022; color: #7ee39c; }
  .recent-connections .connection:hover .caption::after { background: #2dc75c; color: #06150a; }
  .all-connections .list-item .caption ~ *,
  .all-connections .list-item .connection ~ *,
  .all-connections .list-item .name ~ * { color: #7ee39c !important; }
  .all-connections .list-item:hover .name::after { color: #7ee39c; }
  .page-list li a.current { color: #0c2611 !important; }
  a { color: #7ee39c; }

  /* Anmeldeseite dunkel */
  .login-ui { background: #0c1310 !important; color: #e4ede6 !important; }
  .login-ui .login-dialog .logo {
    box-sizing: content-box !important;
    width: 13rem !important; height: 3.6rem !important;
    padding: .9rem 1.4rem !important;
    background-color: #ffffff !important;
    background-origin: content-box !important;
    border-radius: 16px !important;
  }
  .login-ui .login-fields .labeled-field input,
  .login-ui .login-fields .labeled-field .field-header { color: #e4ede6 !important; }
  .login-ui .login-fields .labeled-field input:focus { border-bottom-color: #7ee39c !important; }
  .login-ui .login-dialog::after { border-top-color: #233029; color: #91a297; }
  .login-ui.continuation .login-fields::before { color: #e4ede6; }
  .login-ui.continuation .login-fields .labeled-field .field-header { color: #91a297 !important; }
  .totp-enroll, .totp-enroll p { color: #b9c7bd !important; }
  .totp-details { background: #17231b; }
  .totp-details td { color: #e4ede6; }
}
CSS

echo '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' | base64 -d > "${WORK}/favicon.png"
echo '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' | base64 -d > "${WORK}/favicon-192.png"

python3 - "$JAR" "$WORK" <<'PY'
import sys, os, json, zipfile
jar, work = sys.argv[1], sys.argv[2]
json.load(open(os.path.join(work, "guac-manifest.json")))
new = {
    "guac-manifest.json": "guac-manifest.json",
    "pamlite.css": "pamlite.css",
    "pamlite.js": "pamlite.js",
    "images/favicon.png": "favicon.png",
    "images/favicon-192.png": "favicon-192.png",
}
tmp = jar + ".new"
with zipfile.ZipFile(jar) as zin, zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zout:
    for item in zin.infolist():
        if item.filename not in new:
            zout.writestr(item, zin.read(item.filename))
    for arc, src in new.items():
        zout.write(os.path.join(work, src), arc)
with zipfile.ZipFile(tmp) as z:
    assert z.testzip() is None
    m = json.loads(z.read("guac-manifest.json"))
    for f in m["css"] + m["js"] + m["translations"] + list(m["resources"]):
        assert f in z.namelist(), f
os.replace(tmp, jar)
PY
chown root:root "$JAR"; chmod 644 "$JAR"
# Sonst nichts im Erweiterungsordner (doppelte Erweiterungen verhindern den Start)
find "$EXT_DIR" -mindepth 1 -maxdepth 1 ! -name 'pamlite-branding.jar' -exec mv -t "$BACKUP_DIR" {} + 2>/dev/null || true
ok "Branding-Datei aktualisiert ($(stat -c %s "$JAR") Bytes)"

# ----------------------------------------------------------------- 6. Start
step "6/7 Guacamole neu starten"
docker compose up -d --force-recreate --remove-orphans guacd guacamole
if ! wait_for_web; then
  fail "Guacamole antwortet nach dem Neustart nicht."
  rollback
fi
ok "Guacamole läuft"

# Schreib- und Lesetest für die Aufzeichnungen
if ! docker compose exec -T guacd sh -c "touch ${REC_IN}/.pl-test && rm -f ${REC_IN}/.pl-test" 2>/dev/null; then
  warn "guacd kann nicht schreiben – setze offenere Rechte"
  chmod 2777 "$REC_DIR"
fi

# Aufzeichnung für alle Verbindungen + Automatik für neue Verbindungen
cat > /usr/local/sbin/pamlite-enforce-recording <<'SH'
#!/usr/bin/env bash
# Stellt sicher, dass jede Verbindung aufgezeichnet wird (läuft jede Minute per Cron)
cd /opt/guacamole || exit 1
docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -q -tA -U guacamole_user -d guacamole_db <<'SQL'
INSERT INTO guacamole_connection_parameter (connection_id, parameter_name, parameter_value)
SELECT c.connection_id, v.k, v.v
FROM guacamole_connection c,
     (VALUES ('recording-path', '${HISTORY_PATH}/${HISTORY_UUID}'),
             ('create-recording-path', 'true')) AS v(k, v)
ON CONFLICT (connection_id, parameter_name) DO UPDATE
  SET parameter_value = EXCLUDED.parameter_value
  WHERE guacamole_connection_parameter.parameter_value IS DISTINCT FROM EXCLUDED.parameter_value;
DELETE FROM guacamole_connection_parameter
 WHERE parameter_name IN ('recording-name', 'recording-exclude-output');
SQL
SH
chmod 700 /usr/local/sbin/pamlite-enforce-recording
/usr/local/sbin/pamlite-enforce-recording || warn "Aufzeichnungs-Parameter konnten nicht gesetzt werden"
cat > /etc/cron.d/pamlite-recording <<CRON
# pamlite: neue Verbindungen automatisch aufzeichnen
* * * * * root /usr/local/sbin/pamlite-enforce-recording >/dev/null 2>&1
# pamlite: Aufzeichnungen nach ${REC_KEEP_DAYS} Tagen löschen
15 3 * * * root find ${REC_DIR} -mindepth 1 -maxdepth 1 -mtime +${REC_KEEP_DAYS} -exec rm -rf {} + >/dev/null 2>&1
CRON
chmod 644 /etc/cron.d/pamlite-recording
rm -f /etc/cron.d/pamlite-recording.old 2>/dev/null || true

# ------------------------------------------------------------------ 7. Prüfen
step "7/7 Jede Funktion einzeln prüfen"
sleep 3
LOGS="$(docker compose logs guacamole 2>/dev/null || true)"
PASS=0; TOTAL=0
check() {  # check "Beschreibung" Befehl…
  local desc="$1"; shift
  TOTAL=$((TOTAL + 1))
  if "$@" >/dev/null 2>&1; then ok "$desc"; PASS=$((PASS + 1)); else fail "$desc"; fi
}
log_has()   { grep -qiE "$1" <<<"$LOGS"; }
url_has()   { local b; b="$(curl -s --max-time 10 "http://localhost:${WEB_PORT}$1" || true)"; grep -q -- "$2" <<<"$b"; }
# Sucht in allen CSS- bzw. JS-Dateien, die die Startseite einbindet
asset_has() {
  local ext="$1" pat="$2" u
  for u in /app.$ext $(curl -s --max-time 10 "http://localhost:${WEB_PORT}/" \
           | grep -oE '(href|src)="[^"]+\.'"$ext"'[^"]*"' | sed -E 's/^(href|src)="//; s/"$//'); do
    local body; body="$(curl -s --max-time 10 "http://localhost:${WEB_PORT}/${u#/}" || true)"
    grep -q -- "$pat" <<<"$body" && return 0
  done
  return 1
}
url_ok()    { [[ "$(http_code "$1")" == "200" ]]; }
rec_params(){ [[ "$(psql_q -c "SELECT count(*) FROM guacamole_connection c WHERE NOT EXISTS (SELECT 1 FROM guacamole_connection_parameter p WHERE p.connection_id=c.connection_id AND p.parameter_name='recording-path')")" == "0" ]]; }
guacd_rw()  { docker compose exec -T guacd sh -c "touch ${REC_IN}/.pl-test && rm -f ${REC_IN}/.pl-test"; }
guac_ro()   { docker compose exec -T guacamole ls "${REC_IN}"; }

check "Branding-Erweiterung geladen"                  log_has 'pamlite Branding.*loaded'
check "Neues Design wird ausgeliefert"                 asset_has css '--pl-900'
check "Rechtlicher Hinweis ist im Design enthalten"   asset_has css 'berechtigte Personen'
check "Dark Mode ist im Design enthalten"             asset_has css 'prefers-color-scheme'
check "MFA-Gestaltung ist im Design enthalten"        asset_has css 'Zwei-Faktor-Anmeldung'
check "Favicon-Skript wird ausgeliefert"              asset_has js 'pamlite-v8'
check "Favicon-Bild erreichbar"                       url_ok /app/ext/pamlite-branding/images/favicon.png
check "Wiedergabe-Erweiterung geladen"                log_has 'recording.*storage.*loaded|Session Recording Storage.*loaded'
check "guacd darf Aufzeichnungen schreiben"           guacd_rw
check "Guacamole darf Aufzeichnungen lesen"           guac_ro
check "Alle Verbindungen werden aufgezeichnet"        rec_params
if [[ -n "$TOTP_LINES" ]]; then
  check "MFA-Erweiterung geladen"                     log_has 'TOTP.*loaded'
fi

echo
if (( PASS == TOTAL )); then
  echo "${C_GREEN}==============================================================${C_OFF}"
  echo "${C_GREEN}  Alles erfolgreich: ${PASS} von ${TOTAL} Prüfungen bestanden.${C_OFF}"
  echo "${C_GREEN}==============================================================${C_OFF}"
else
  echo "${C_YELLOW}==============================================================${C_OFF}"
  echo "${C_YELLOW}  ${PASS} von ${TOTAL} Prüfungen bestanden.${C_OFF}"
  echo "${C_YELLOW}  Bitte ein Foto dieser Ausgabe schicken.${C_OFF}"
  echo "${C_YELLOW}==============================================================${C_OFF}"
fi
cat <<TXT

  So seht ihr die Funktionen im Browser (vorher Ctrl+F5):
   - Hinweis:      unten auf der Anmeldeseite
   - Favicon:      grünes «p» im Browser-Tab
   - MFA-Seite:    nach Benutzername und Passwort
   - Dark Mode:    Windows → Einstellungen → Personalisierung → Farben → «Dunkel»
   - Aufzeichnung: neue Sitzung starten und wieder schliessen, dann
                   Einstellungen → Verlauf → beim Eintrag auf «Ansehen» klicken

  Sicherung: ${BACKUP_DIR}
  Protokoll: ${LOG}
TXT
echo "===== pamlite v8 beendet: $(date) ====="

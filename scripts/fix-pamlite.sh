#!/usr/bin/env bash
# =============================================================================
#  fix-pamlite.sh – Fehlerbehebung für pamlite / Apache Guacamole
#
#  Was das Skript macht:
#    1. Prüft Grundlagen (root, Installationsordner, .env, Speicherplatz)
#    2. Schreibt die docker-compose.yml sauber neu (MFA bleibt erhalten)
#    3. Prüft alle Erweiterungen (.jar): kaputte, zu grosse oder doppelte
#       Dateien werden in einen Quarantäne-Ordner verschoben
#    4. Sucht eine gültige Branding-Datei auch im Home-Verzeichnis
#    5. Entfernt kaputte Riesen-Dateien (*.jar > 50 MB) aus den Home-Ordnern
#    6. Setzt Berechtigungen, startet alles neu und testet die Webseite
#    7. Läuft Guacamole mit Branding nicht, wird es ohne Branding gestartet
#
#  Aufruf:
#    sudo bash fix-pamlite.sh
#  oder mit einer bestimmten Branding-Datei:
#    sudo bash fix-pamlite.sh /home/sysadmin/pamlie-branding-neu.jar
# =============================================================================
set -Eeuo pipefail

INSTALL_DIR="/opt/guacamole"
EXT_DIR="${INSTALL_DIR}/home/extensions"
QUAR_DIR="${INSTALL_DIR}/quarantine/$(date +%F_%H%M%S)"
COMPOSE="${INSTALL_DIR}/docker-compose.yml"
GUAC_VERSION="1.6.0"
WEB_PORT="8080"
MAX_JAR_BYTES=$((5 * 1024 * 1024))
USER_JAR="${1:-}"

C_GREEN=$'\e[1;32m'; C_YELLOW=$'\e[1;33m'; C_RED=$'\e[1;31m'; C_BLUE=$'\e[1;34m'; C_OFF=$'\e[0m'
step() { echo; echo "${C_BLUE}==> $*${C_OFF}"; }
ok()   { echo "${C_GREEN}    ✔ $*${C_OFF}"; }
warn() { echo "${C_YELLOW}    ⚠ $*${C_OFF}"; }
die()  { echo "${C_RED}    ✖ $*${C_OFF}" >&2; exit 1; }

quarantine() {
  mkdir -p "$QUAR_DIR"
  mv -f "$1" "$QUAR_DIR/"
  warn "In Quarantäne verschoben: $(basename "$1") ($2)"
}

# Prüft eine .jar-Datei. Ausgabe: "OK <namespace>" oder "BAD <grund>"
check_jar() {
  python3 - "$1" "$MAX_JAR_BYTES" <<'PY'
import sys, os, json, zipfile
path, maxb = sys.argv[1], int(sys.argv[2])
try:
    size = os.path.getsize(path)
    if size > maxb:
        print(f"BAD zu gross ({size // 1024 // 1024} MB)"); sys.exit()
    if not zipfile.is_zipfile(path):
        print("BAD keine gültige JAR/ZIP-Datei"); sys.exit()
    with zipfile.ZipFile(path) as z:
        bad = z.testzip()
        if bad:
            print(f"BAD beschädigt ({bad})"); sys.exit()
        if "guac-manifest.json" not in z.namelist():
            print("BAD guac-manifest.json fehlt"); sys.exit()
        m = json.loads(z.read("guac-manifest.json"))
        ns = m.get("namespace")
        if not ns:
            print("BAD Namespace fehlt"); sys.exit()
        for key in ("css", "js", "translations"):
            for f in m.get(key, []):
                if f not in z.namelist():
                    print(f"BAD Datei fehlt: {f}"); sys.exit()
        for f in m.get("resources", {}):
            if f not in z.namelist():
                print(f"BAD Datei fehlt: {f}"); sys.exit()
        for f in m.get("translations", []):
            json.loads(z.read(f))
        print(f"OK {ns}")
except Exception as e:
    print(f"BAD {type(e).__name__}: {e}")
PY
}

http_status() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://localhost:${WEB_PORT}/" || echo "000"; }

wait_for_web() {
  local code="000"
  for _ in $(seq 1 45); do
    code="$(http_status)"
    [[ "$code" == "200" ]] && { echo "$code"; return 0; }
    sleep 2
  done
  echo "$code"; return 1
}

# ------------------------------------------------------------------ 1. Basis
step "Grundlagen prüfen"
[[ $EUID -eq 0 ]] || die "Bitte mit sudo ausführen: sudo bash $0"
[[ -d "$INSTALL_DIR" ]] || die "${INSTALL_DIR} existiert nicht."
cd "$INSTALL_DIR"
[[ -f .env ]] || die ".env fehlt – ohne das Datenbank-Passwort kann nichts repariert werden."
grep -q '^DB_PASSWORD=' .env || die ".env enthält kein DB_PASSWORD."
command -v docker >/dev/null || die "Docker ist nicht installiert."
docker compose version >/dev/null 2>&1 || die "Docker Compose fehlt: sudo apt install -y docker-compose-v2"
command -v python3 >/dev/null || apt-get install -y -qq python3
chmod 600 .env
ok "Installation, .env und Docker vorhanden"

FREE_GB=$(df -BG --output=avail / | tail -1 | tr -dc '0-9')
if (( FREE_GB < 3 )); then
  warn "Nur noch ${FREE_GB} GB frei auf / – das kann Probleme verursachen."
else
  ok "Freier Speicher: ${FREE_GB} GB"
fi

# ------------------------------------------------ 2. Riesen-Dateien entfernen
step "Kaputte Riesen-Dateien in Home-Ordnern entfernen"
found_big=0
while IFS= read -r -d '' f; do
  sz=$(du -h "$f" | cut -f1)
  rm -f "$f"; found_big=1
  warn "Gelöscht: $f (${sz})"
done < <(find /home /root -maxdepth 2 -type f -name '*.jar' -size +50M -print0 2>/dev/null)
(( found_big == 0 )) && ok "Keine gefunden"

# --------------------------------------------- 3. docker-compose.yml erneuern
step "docker-compose.yml sauber neu schreiben"
TOTP_BLOCK=""
if [[ -f "$COMPOSE" ]] && grep -q 'TOTP_ENABLED' "$COMPOSE"; then
  ISSUER="$(grep -oP 'TOTP_ISSUER:\s*"?\K[^"]+' "$COMPOSE" || echo pamlite)"
  TOTP_BLOCK=$'      TOTP_ENABLED: "true"\n      TOTP_ISSUER: "'"${ISSUER:-pamlite}"'"'
  ok "MFA war aktiv – bleibt aktiv"
fi
REC_ON=0
if [[ -d "${INSTALL_DIR}/recordings" ]] || { [[ -f "$COMPOSE" ]] && grep -q 'RECORDING_SEARCH_PATH' "$COMPOSE"; }; then
  REC_ON=1
  mkdir -p "${INSTALL_DIR}/recordings"
  ok "Sitzungsaufzeichnung war aktiv – bleibt aktiv"
fi
[[ -f "$COMPOSE" ]] && cp -a "$COMPOSE" "${COMPOSE}.bak-$(date +%F_%H%M%S)"

{
cat <<EOF
services:
  guacd:
    image: guacamole/guacd:${GUAC_VERSION}
    restart: unless-stopped
EOF
(( REC_ON )) && printf '    volumes:\n      - ./recordings:/var/lib/guacamole/recordings\n'
cat <<EOF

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
EOF
(( REC_ON )) && echo "      RECORDING_SEARCH_PATH: /var/lib/guacamole/recordings"
[[ -n "$TOTP_BLOCK" ]] && echo "$TOTP_BLOCK"
cat <<EOF
    volumes:
      - ./home:/etc/guacamole-custom:ro
EOF
(( REC_ON )) && echo "      - ./recordings:/var/lib/guacamole/recordings:ro"
cat <<EOF
    ports:
      - "${WEB_PORT}:8080"
EOF
} > "$COMPOSE"
chmod 640 "$COMPOSE"
docker compose config -q || die "Neue docker-compose.yml ist ungültig (sollte nicht passieren)."
ok "docker-compose.yml neu geschrieben und geprüft (Sicherung der alten Datei liegt daneben)"

# ------------------------------------------------ 4. Erweiterungen prüfen
step "Erweiterungen prüfen"
mkdir -p "$EXT_DIR"
chmod 755 "${INSTALL_DIR}/home" "$EXT_DIR"

# Nicht-JAR-Dateien entfernen
while IFS= read -r -d '' f; do
  quarantine "$f" "keine .jar-Datei"
done < <(find "$EXT_DIR" -mindepth 1 -maxdepth 1 ! -name '*.jar' -print0)

# Alle JARs prüfen
declare -A NS_FILE
while IFS= read -r -d '' f; do
  res="$(check_jar "$f")"
  if [[ "$res" == OK* ]]; then
    ns="${res#OK }"
    if [[ -n "${NS_FILE[$ns]:-}" ]]; then
      # Doppelter Namespace: neuere Datei behalten
      if [[ "$f" -nt "${NS_FILE[$ns]}" ]]; then
        quarantine "${NS_FILE[$ns]}" "doppelt ($ns), ältere Version"
        NS_FILE[$ns]="$f"
      else
        quarantine "$f" "doppelt ($ns), ältere Version"
      fi
    else
      NS_FILE[$ns]="$f"
    fi
  else
    quarantine "$f" "${res#BAD }"
  fi
done < <(find "$EXT_DIR" -maxdepth 1 -type f -name '*.jar' -print0)

# Gültige Branding-Datei einsetzen (Argument oder Home-Verzeichnis)
CANDIDATES=()
[[ -n "$USER_JAR" ]] && CANDIDATES+=("$USER_JAR")
while IFS= read -r -d '' f; do CANDIDATES+=("$f"); done \
  < <(find /home /root -maxdepth 2 -type f -name '*.jar' -newer "$INSTALL_DIR/.env" -print0 2>/dev/null)

for c in "${CANDIDATES[@]}"; do
  [[ -f "$c" ]] || continue
  res="$(check_jar "$c")"
  [[ "$res" == "OK pamlite-branding" ]] || { [[ "$c" == "$USER_JAR" ]] && warn "Angegebene Datei ungültig: ${res#BAD }"; continue; }
  cur="${NS_FILE[pamlite-branding]:-}"
  if [[ -z "$cur" || "$c" -nt "$cur" || "$c" == "$USER_JAR" ]]; then
    [[ -n "$cur" ]] && quarantine "$cur" "durch neuere Version ersetzt"
    mv -f "$c" "${EXT_DIR}/pamlite-branding.jar"
    NS_FILE[pamlite-branding]="${EXT_DIR}/pamlite-branding.jar"
    ok "Neue Branding-Datei übernommen: $(basename "$c")"
  fi
done

# Branding-Datei einheitlich benennen
cur="${NS_FILE[pamlite-branding]:-}"
if [[ -n "$cur" && "$cur" != "${EXT_DIR}/pamlite-branding.jar" ]]; then
  mv -f "$cur" "${EXT_DIR}/pamlite-branding.jar"
fi

chown root:root "$EXT_DIR"/*.jar 2>/dev/null || true
chmod 644 "$EXT_DIR"/*.jar 2>/dev/null || true

if ls "$EXT_DIR"/*.jar >/dev/null 2>&1; then
  for f in "$EXT_DIR"/*.jar; do ok "Aktiv: $(basename "$f") ($(stat -c %s "$f") Bytes)"; done
else
  warn "Keine gültige Erweiterung vorhanden – Guacamole startet ohne Branding"
fi

# --------------------------------------------------- 5. Neustart und Test
step "Container neu starten"
docker compose up -d --force-recreate --remove-orphans
ok "Container gestartet"

step "Webseite testen"
if code="$(wait_for_web)"; then
  ok "Webseite antwortet mit HTTP ${code}"
else
  warn "Webseite antwortet mit HTTP ${code}"
  if [[ -f "${EXT_DIR}/pamlite-branding.jar" ]]; then
    warn "Teste ohne Branding …"
    quarantine "${EXT_DIR}/pamlite-branding.jar" "verhindert den Start"
    docker compose restart guacamole
    if code="$(wait_for_web)"; then
      ok "Ohne Branding läuft Guacamole (HTTP ${code}). Die Branding-Datei war das Problem."
    else
      warn "Auch ohne Branding HTTP ${code}."
    fi
  fi
fi

# ------------------------------------------------------------ 6. Übersicht
step "Status"
docker compose ps --format 'table {{.Service}}\t{{.State}}\t{{.Status}}'

FINAL="$(http_status)"
echo
if [[ "$FINAL" == "200" ]]; then
  echo "${C_GREEN}==============================================================${C_OFF}"
  echo "${C_GREEN}  pamlite läuft: http://$(hostname -I | awk '{print $1}'):${WEB_PORT}/${C_OFF}"
  echo "${C_GREEN}==============================================================${C_OFF}"
  echo "  Im Browser mit Ctrl+F5 neu laden."
else
  echo "${C_RED}==============================================================${C_OFF}"
  echo "${C_RED}  Guacamole antwortet noch nicht korrekt (HTTP ${FINAL}).${C_OFF}"
  echo "${C_RED}==============================================================${C_OFF}"
  echo "  Letzte Fehler aus dem Log:"
  docker compose logs --tail 200 guacamole 2>/dev/null \
    | grep -iE "error|exception|severe" | tail -n 15 || echo "  (keine Fehlerzeilen gefunden)"
  echo
  echo "  Bitte ein Foto dieser Ausgabe schicken."
fi
[[ -d "$QUAR_DIR" ]] && echo "  Aussortierte Dateien: ${QUAR_DIR}"

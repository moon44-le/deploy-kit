#!/usr/bin/env bash
# GitHub-Secrets und -Variablen einer Umgebung in einem Projekt setzen.
#
#   make secrets REPO=<konto>/<projekt> ENV=staging      (bzw. ENV=prod)
#
# Vorhandenes wird nur nach Rückfrage ersetzt (Enter überspringt), Fehlendes abgefragt. Die Werte gehen
# über stdin direkt an GitHub: keine Datei, nichts in der Prozessliste. Alle Eingaben werden getrimmt,
# Passwörter verdeckt und doppelt eingegeben.
#
# Anmeldung: fine-grained Token nur für das Zielprojekt, Repository permissions „Secrets“ und „Variables“
# auf „Read and write“. Er wird verdeckt abgefragt und gilt nur für diesen Lauf. Bewusst kein
# `gh auth login`: gh hat im Schlüsselbund nur einen Platz je Konto, ein Schreib-Token würde dort den
# Nur-Lese-Token der Projekte ersetzen.

set -euo pipefail

GH=${GH:-gh}
REPO=${1:-}

case "${2:-}" in
    staging) PREFIX=STAGING; LABEL="Staging" ;;
    prod)    PREFIX=PROD;    LABEL="Produktion" ;;
    *)       PREFIX='' ;;
esac
if [ -z "$PREFIX" ] || ! [[ $REPO =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]]; then
    echo "Aufruf: $0 <konto>/<projekt> staging|prod" >&2; exit 2
fi
[ -t 0 ] || { echo "✗ Bitte in einem Terminal ausführen (Eingaben nötig)." >&2; exit 1; }

# Leerzeichen, Tabs und Zeilenumbrüche am Rand entfernen – sie rutschen beim Einfügen leicht mit.
trim() {
    local s=$1
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# input VAR plain|hidden "Prompt" – alle Eingaben laufen hierüber.
input() {
    local __val
    if [ "$2" = hidden ]; then
        read -rs -p "$3" __val; echo
    else
        read -r -p "$3" __val
    fi
    printf -v "$1" '%s' "$(trim "$__val")"
}

if [ -z "${GH_TOKEN:-}" ]; then
    input GH_TOKEN hidden "GitHub-Token für $REPO (verdeckt, wird nicht gespeichert): "
fi
export GH_TOKEN

# Vorhandene Namen (Werte von Secrets zeigt GitHub nie an).
no_access() { echo "✗ Kein Zugriff auf $REPO – Token prüfen (Secrets und Variables: Read and write)." >&2; exit 1; }
names=$($GH secret list -R "$REPO" --json name --jq '.[].name') || no_access
vars=$($GH variable list -R "$REPO" --json name --jq '.[].name') || no_access
has()     { grep -qxF -- "$1" <<<"$names"; }
has_var() { grep -qxF -- "$1" <<<"$vars"; }

CHANGED=()
put_secret() { printf '%s' "$2" | $GH secret set "$1" -R "$REPO" >/dev/null; CHANGED+=("$1"); echo "    ✓ $1 gesetzt"; }

# Vorhandenes ersetzen (0) oder überspringen (1).
replace_or_skip() {
    local a
    while :; do
        input a plain "  $1 existiert bereits – (e)rsetzen oder (ü)berspringen? [ü]: "
        case "${a,,}" in
            ""|ü|u|s) echo "    • übersprungen"; return 1 ;;
            e|r)      return 0 ;;
            *)        echo "    ✗ Bitte e oder ü eingeben." ;;
        esac
    done
}

# ask NAME "Beschreibung" required|optional plain|hidden [Prüfregex] [Hinweis zur Regel]
# Fragt ab und setzt das Secret. Der neue Wert steht danach in $VALUE (leer = nicht geändert).
ask() {
    local name="${PREFIX}_$1" desc=$2 need=$3 mode=$4 re=${5:-} rule=${6:-} again
    VALUE=""
    if has "$name"; then
        replace_or_skip "$name" || return 0
        need=required            # wer ersetzen will, gibt auch einen Wert ein
    fi
    local hint="fehlt"; [ "$need" = optional ] && hint="optional, Enter = leer lassen"
    while :; do
        input VALUE "$mode" "  $name ($desc) [$hint]: "
        if [ -z "$VALUE" ]; then
            [ "$need" = optional ] && return 0
            echo "    ✗ Bitte einen Wert eingeben."; continue
        fi
        if [ -n "$re" ] && ! [[ $VALUE =~ $re ]]; then
            echo "    ✗ $rule"; continue
        fi
        if [ "$mode" = hidden ]; then
            input again hidden "  $name wiederholen: "
            [ "$VALUE" = "$again" ] || { echo "    ✗ Eingaben stimmen nicht überein."; continue; }
        fi
        put_secret "$name" "$VALUE"
        return 0
    done
}

# Host-Schlüssel holen, Fingerabdruck bestätigen lassen, setzen.
set_known_hosts() {
    local host=$1 keys ok
    keys=$(ssh-keyscan -p 22 "$host" 2>/dev/null || true)
    [ -n "$keys" ] || { echo "    ✗ ssh-keyscan $host lieferte nichts – Hostname prüfen und erneut starten." >&2; exit 1; }
    echo "    Host-Schlüssel von $host (mit dem SFTP-Client bzw. dem IONOS-Panel vergleichen):"
    ssh-keygen -lf - <<<"$keys" | sed 's/^/      /'
    input ok plain "    Übernehmen? [j/N] "
    [ "${ok,,}" = j ] || { echo "    ✗ Abgebrochen – Host-Schlüssel nicht gesetzt." >&2; exit 1; }
    put_secret "${PREFIX}_SFTP_KNOWN_HOSTS" "$keys"
}

echo
echo "$REPO, $LABEL (Präfix ${PREFIX}_) – SFTP"
HOST_RE='^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'
ask SFTP_HOST "z. B. access-xxxx.webspace-host.com" required plain "$HOST_RE" "nur der Hostname, ohne sftp:// und Pfad"
NEW_HOST=$VALUE
ask SFTP_USER "SFTP-Benutzer der Umgebung" required plain
ask SFTP_PASSWORD "Passwort, verdeckt" required hidden
ask SFTP_PATH "Projektordner, wie ihn der SFTP-Benutzer sieht, oder . für sein Startverzeichnis" \
    required plain '^(/|\.$)' "beginnt mit / oder ist nur ein Punkt"

KH="${PREFIX}_SFTP_KNOWN_HOSTS"
if [ -n "$NEW_HOST" ]; then
    set_known_hosts "$NEW_HOST"      # neuer Host → ein alter Schlüssel passt nicht mehr
elif ! has "$KH" || replace_or_skip "$KH"; then
    h=""
    while :; do
        input h plain "  Hostname für ssh-keyscan (wie ${PREFIX}_SFTP_HOST): "
        [[ $h =~ $HOST_RE ]] && break
        echo "    ✗ nur der Hostname, ohne sftp:// und Pfad"
    done
    set_known_hosts "$h"
fi

if [ "$PREFIX" = STAGING ]; then
    echo
    echo "Schlüssel-Link (schützt Staging vor Fremden)"
    ask ACCESS_KEY "z. B. aus: openssl rand -hex 24" optional hidden '^[A-Za-z0-9]{16,}$' \
        "nur Buchstaben und Ziffern, mindestens 16 Zeichen"
fi

# Zuletzt: Die Variable schaltet die Umgebung frei.
echo
echo "Adresse (Variable, nicht geheim; schaltet das Deployment frei)"
URLVAR="${PREFIX}_APP_URL"
if ! has_var "$URLVAR" || replace_or_skip "$URLVAR"; then
    while :; do
        input url plain "  $URLVAR (https://…, ohne / am Ende; Enter = noch nicht freischalten): "
        [ -z "$url" ] && break
        if [[ $url =~ ^https://[^/[:space:]]+$ ]]; then
            printf '%s' "$url" | $GH variable set "$URLVAR" -R "$REPO" >/dev/null
            CHANGED+=("$URLVAR"); echo "    ✓ $URLVAR gesetzt"; break
        fi
        echo "    ✗ Form: https://host ohne Pfad und ohne / am Ende"
    done
fi

echo
if [ ${#CHANGED[@]} -eq 0 ]; then
    echo "• Nichts geändert."
else
    echo "✓ Gesetzt: ${CHANGED[*]}"
    echo "  Wirksam beim nächsten Deployment."
fi

#!/usr/bin/env bash
# Mac-Fassung des Produktiv-Trackers signieren, beglaubigen (notarisieren) und ins Release legen.
#
# Jan, 28.11.2026: „Hier am Mac mini“ – der Developer-ID-Schlüssel bleibt im Schlüsselbund des Mac mini,
# GitHub baut weiter unsigniert. Dieses Skript holt die Mac-Fassung aus dem Release „latest“, signiert sie
# (Hardened Runtime, Zeitstempel), reicht sie bei Apple zur Beglaubigung ein, heftet das Ticket an und
# ersetzt die Datei im Release. Die Build-Nummer (version-mac.json) bleibt gleich.
#
# Aufruf:  macos/signieren.sh            nur, wenn die Release-Fassung noch nicht beglaubigt ist
#          macos/signieren.sh --immer    auch eine schon beglaubigte neu machen
#          macos/signieren.sh --pruefen  nur, wenn GitHub die Mac-Datei neu hochgeladen hat (LaunchAgent)
#
# Eingerichtet als LaunchAgent de.hartkaemper.tracker-signieren (stündlich). Der Dienst startet eine KOPIE
# unter ~/.local/share/tracker-signieren/ (der Schreibtisch ist für Hintergrunddienste gesperrt) – nach
# Änderungen hier: cp macos/signieren.sh macos/entitlements.plist ~/.local/share/tracker-signieren/
#
# Zugang zur Beglaubigung wie beim ETM-Mac-Programm: App-Store-Connect-Schlüssel aus dem Tresor
# (landkarte tresor holen apple-notarisierung-p8-DWL37J9N5Z), nur für diesen Lauf in eine 600-Datei.
set -euo pipefail

REPO="pvwerk/produktiv-tracker"
DATEI="Produktivitaets-Tracker-mac.zip"
APPNAME="Produktivitaets-Tracker.app"
KEY_ID="DWL37J9N5Z"
ISSUER="2c6e8db4-06e2-4047-b0c2-17ed0b3d9631"
HIER="$(cd "$(dirname "$0")" && pwd)"
IMMER=0; [[ "${1:-}" == "--immer" ]] && IMMER=1
PRUEFEN=0; [[ "${1:-}" == "--pruefen" ]] && PRUEFEN=1
# 28.11.2026 (Jans Freigabe): stündlich per LaunchAgent de.hartkaemper.tracker-signieren mit --pruefen.
# Dann wird nur geladen, wenn GitHub die Mac-Datei seit dem letzten Lauf ersetzt hat (Asset-ID ändert sich
# bei jedem Hochladen) – sonst 38 MB je Stunde umsonst.
STAND="$HOME/.local/share/tracker-signieren.stand"
asset_id() {
  gh api "repos/$REPO/releases/tags/latest" --jq ".assets[] | select(.name==\"$DATEI\") | .id"
}
if (( PRUEFEN )); then
  AKTUELL="$(asset_id)"
  if [[ -n "$AKTUELL" && -f "$STAND" && "$(cat "$STAND")" == "$AKTUELL" ]]; then
    exit 0
  fi
fi
fehler() { melden "Tracker-Signatur fehlgeschlagen" "macos/signieren.sh brach ab (Zeile $1) – Protokoll ~/.local/share/tracker-signieren.log" >/dev/null 2>&1 || true; }
trap 'fehler $LINENO' ERR

ARBEIT="$(mktemp -d -t tracker-signieren)"
NOTAR="$ARBEIT/notar.p8"
trap 'rm -rf "$ARBEIT"' EXIT

SIGNATUR="$(security find-identity -v -p codesigning 2>/dev/null \
  | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Developer ID Application: .*/\1/p' | head -1)"
[[ -n "$SIGNATUR" ]] || { echo "Keine „Developer ID Application“-Identität im Schlüsselbund." >&2; exit 1; }

echo "▸ Release-Fassung holen"
gh release download latest --repo "$REPO" --pattern "$DATEI" --dir "$ARBEIT" --clobber
ditto -x -k "$ARBEIT/$DATEI" "$ARBEIT/app"
APP="$ARBEIT/app/$APPNAME"
[[ -d "$APP" ]] || { echo "$APPNAME nicht im Archiv." >&2; exit 1; }

if (( ! IMMER )) && spctl --assess --type execute "$APP" 2>/dev/null; then
  echo "Schon signiert und beglaubigt – nichts zu tun."
  mkdir -p "$(dirname "$STAND")"; asset_id > "$STAND"
  exit 0
fi

echo "▸ Signieren (innen nach außen, Hardened Runtime, Zeitstempel)"
# Erst alle eingebetteten Bibliotheken/Programme, dann das Paket selbst – --deep allein signiert
# PyInstaller-Inhalte nicht zuverlässig mit den Entitlements.
find "$APP/Contents" -type f \( -name "*.dylib" -o -name "*.so" -o -perm -u+x \) ! -path "*/MacOS/*" -print0 \
  | while IFS= read -r -d '' f; do
      if file "$f" | grep -q "Mach-O"; then
        codesign --force --timestamp --options runtime --sign "$SIGNATUR" "$f" >/dev/null
      fi
    done
codesign --force --timestamp --options runtime --entitlements "$HIER/entitlements.plist" --sign "$SIGNATUR" "$APP"
codesign --verify --deep --strict "$APP"

echo "▸ Selbsttest der signierten App"
PT_SELBSTTEST=1 "$APP/Contents/MacOS/Produktivitaets-Tracker"

echo "▸ Beglaubigen bei Apple"
( umask 077; landkarte tresor holen "apple-notarisierung-p8-$KEY_ID" > "$NOTAR" 2>/dev/null )
[[ -s "$NOTAR" ]] || { echo "Tresor-Eintrag apple-notarisierung-p8-$KEY_ID fehlt." >&2; exit 1; }
ditto -c -k --keepParent "$APP" "$ARBEIT/einreichen.zip"
xcrun notarytool submit "$ARBEIT/einreichen.zip" --key "$NOTAR" --key-id "$KEY_ID" --issuer "$ISSUER" --wait
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose "$APP"

echo "▸ Ins Release legen"
rm -f "$ARBEIT/$DATEI"
ditto -c -k --keepParent "$APP" "$ARBEIT/$DATEI"
gh release upload latest "$ARBEIT/$DATEI" --repo "$REPO" --clobber
mkdir -p "$(dirname "$STAND")"; asset_id > "$STAND"
echo "Fertig: $DATEI im Release „latest“ ist signiert und beglaubigt ($(date '+%d.%m.%Y %H:%M'))."
melden "Tracker signiert" "Neue Mac-Fassung des Produktiv-Trackers ist signiert und beglaubigt." >/dev/null 2>&1 || true

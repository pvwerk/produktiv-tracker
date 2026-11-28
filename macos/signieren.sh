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
echo "Fertig: $DATEI im Release „latest“ ist signiert und beglaubigt."

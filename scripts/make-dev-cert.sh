#!/bin/bash
# Create ONE stable self-signed code-signing identity for OpenDiskLens development.
#
# Why this is not optional: TCC keys the Full Disk Access grant to the app's code
# signature. Ad-hoc signing (`codesign -s -`) has no stable designated
# requirement — the cdhash changes on every build, so macOS sees a different
# program each time and the grant stops working, while System Settings keeps
# showing the toggle ON. A self-signed certificate that never changes gives a
# stable identity, so the grant is made once and keeps working.
#
# This is a LOCAL DEVELOPMENT credential. It is not trusted by anyone else's Mac
# and is useless for distribution — that needs a paid Developer ID.
#
# To remove it later:
#   security delete-identity -c "OpenDiskLens Dev" ~/Library/Keychains/login.keychain-db
set -euo pipefail

CN="OpenDiskLens Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

# NOTE: check without -v. A self-signed certificate is reported as
# CSSMERR_TP_NOT_TRUSTED and is therefore absent from "valid identities only" —
# but codesign still signs with it happily, which is all we need. Trusting it
# would require an admin password and buys us nothing: nobody else's Mac will
# ever trust it anyway.
if security find-identity -p codesigning | grep -q "$CN"; then
  echo "identity \"$CN\" already exists — nothing to do"
  security find-identity -p codesigning | grep "$CN" | sed 's/^/  /'
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# codeSigning EKU is what makes codesign accept the identity. LibreSSL's -addext
# support is inconsistent across versions, so the extensions go in a config file.
cat > "$WORK/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions    = ext
prompt             = no

[ dn ]
CN = $CN

[ ext ]
basicConstraints = critical,CA:false
keyUsage         = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

echo "generating a 2048-bit key and a 10-year self-signed certificate..."
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -config "$WORK/cert.cnf" \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null

openssl pkcs12 -export -legacy \
  -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -name "$CN" -out "$WORK/identity.p12" -passout pass:opendisklens 2>/dev/null \
  || openssl pkcs12 -export \
       -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
       -name "$CN" -out "$WORK/identity.p12" -passout pass:opendisklens

# -T /usr/bin/codesign pre-authorizes codesign to use the key, which avoids a
# keychain prompt on every single build.
echo "importing into the login keychain..."
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P opendisklens \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null

echo
if security find-identity -p codesigning | grep -q "$CN"; then
  echo "created:"
  security find-identity -p codesigning | grep "$CN" | sed 's/^/  /'
  echo
  echo "CSSMERR_TP_NOT_TRUSTED above is expected and harmless — see the note in this script."
  echo "scripts/bundle.sh now picks this identity up automatically."
  echo "macOS may ask once for permission to use the key — choose Always Allow."
else
  echo "the identity was imported but codesign does not list it as usable." >&2
  echo "Fall back to Keychain Access > Certificate Assistant > Create a Certificate," >&2
  echo "with Certificate Type: Code Signing." >&2
  exit 1
fi

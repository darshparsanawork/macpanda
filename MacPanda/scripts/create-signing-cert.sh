#!/usr/bin/env bash
# Creates (once) a self-signed code-signing identity for MacPanda in its OWN keychain
# (your login keychain is untouched). A stable signature means macOS keeps the
# Screen Recording permission across rebuilds and updates.
#
#   MACPANDA_P12=path/to/id.p12 MACPANDA_P12_PASSWORD=… → import that identity instead (used by CI,
#   so official releases and local builds can share one identity).
#
# Undo: security delete-keychain ~/Library/Keychains/macpanda-signing.keychain-db
set -euo pipefail

NAME="MacPanda Signing"
KC="$HOME/Library/Keychains/macpanda-signing.keychain-db"
KC_PASS="macpanda-local"   # protects only this throwaway signing keychain
STORE="$HOME/Library/Application Support/MacPanda"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

if [[ -f "$KC" ]] && security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  echo "✓ Signing identity already exists in $KC"; exit 0
fi

P12="${MACPANDA_P12:-}"
P12_PASS="${MACPANDA_P12_PASSWORD:-macpanda}"
if [[ -z "$P12" ]]; then
  cat > "$TMP/cfg" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cfg" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" >/dev/null 2>&1
  FLAGS=()
  openssl pkcs12 -help 2>&1 | grep -q -- "-legacy" && FLAGS=(-legacy)
  mkdir -p "$STORE"
  P12="$STORE/signing.p12"
  openssl pkcs12 -export ${FLAGS[@]+"${FLAGS[@]}"} -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$NAME" -out "$P12" -passout pass:"$P12_PASS"
  chmod 600 "$P12"
fi

[[ -f "$KC" ]] || security create-keychain -p "$KC_PASS" "$KC"
security set-keychain-settings "$KC"                 # never auto-lock
security unlock-keychain -p "$KC_PASS" "$KC"
security import "$P12" -k "$KC" -P "$P12_PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KC" >/dev/null

echo "✓ Created signing identity \"$NAME\" in $KC"

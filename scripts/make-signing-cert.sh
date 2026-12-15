#!/bin/bash
# Creates a local code-signing certificate for AgentHUD, kept in its own keychain
# (~/Library/Keychains/agenthud-signing.keychain-db, password in ~/.claude/agent-hud/signing-keychain.pass).
# With it, macOS keeps AgentHUD's Accessibility permission across rebuilds (ad-hoc builds lose it every time).
# The certificate only signs AgentHUD on this Mac; it is not trusted for anything else.
set -euo pipefail
KC=~/Library/Keychains/agenthud-signing.keychain-db
PWF=~/.claude/agent-hud/signing-keychain.pass
NAME="AgentHUD Local Signing"
# Always use macOS's own OpenSSL: Homebrew's OpenSSL 3+ writes .p12 files that `security import` rejects
# ("MAC verification failed during PKCS12 import").
openssl() { /usr/bin/openssl "$@"; }
mkdir -p ~/.claude/agent-hud
if [ -f "$KC" ] && [ -f "$PWF" ] && security find-identity -p codesigning "$KC" | grep -q "$NAME"; then
  echo "Signing certificate already set up."; exit 0
fi
umask 077
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
[ -f "$PWF" ] || openssl rand -hex 24 > "$PWF"
KPW=$(cat "$PWF")
[ -f "$KC" ] || security create-keychain -p "$KPW" "$KC"
security set-keychain-settings "$KC"
security unlock-keychain -p "$KPW" "$KC"
cat > "$T/cert.cnf" <<CNF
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
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/key.pem" -out "$T/cert.pem" -days 3650 -config "$T/cert.cnf" 2>/dev/null
P12=$(openssl rand -hex 16)
openssl pkcs12 -export -inkey "$T/key.pem" -in "$T/cert.pem" -name "$NAME" -out "$T/id.p12" -passout pass:"$P12"
security import "$T/id.p12" -k "$KC" -P "$P12" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KPW" "$KC" >/dev/null
echo "Created \"$NAME\" in $KC"

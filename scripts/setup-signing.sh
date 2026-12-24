#!/usr/bin/env bash
# Create a local code-signing identity, so that the Accessibility permission survives rebuilds.
# It is no certificate authority, is not trusted by the system and cannot be used for distribution.
# Remove it with: security delete-identity -c "Openfall Local Signing"
set -euo pipefail
name="Openfall Local Signing"
keychain="$(security default-keychain -d user | sed 's/^ *"//; s/" *$//')"
if security find-identity -p codesigning "$keychain" | grep -Fq "\"$name\""; then
	echo "$name already exists"
	exit 0
fi
umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
# The system's LibreSSL writes a bundle that the keychain can read.
/usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 3650 -config "$work/cert.cnf" \
	-keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
/usr/bin/openssl rand -hex 24 > "$work/pass"
/usr/bin/openssl pkcs12 -export -in "$work/cert.pem" -inkey "$work/key.pem" -name "$name" \
	-out "$work/id.p12" -passout "file:$work/pass"
security import "$work/id.p12" -k "$keychain" -f pkcs12 -P "$(cat "$work/pass")" -T /usr/bin/codesign
echo "Created $name"

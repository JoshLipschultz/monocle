#!/bin/bash
# Creates a self-signed code-signing identity for Monocle, once, so every build is signed by the
# same certificate and macOS keeps Monocle's permissions (Accessibility, Finder automation,
# folders) across rebuilds. Run it yourself, once; make_app.sh then signs with it by default.
#
#   scripts/make_signing_identity.sh             create it
#   scripts/make_signing_identity.sh --dry-run   print every step it would run, change nothing
#
# What it does:
#   1. makes a certificate "Monocle Local Signing" (RSA 2048, 10 years, code signing only) and
#      its key with openssl, in a temporary folder that is deleted afterwards;
#   2. imports both into the login keychain, letting codesign use the key;
#   3. trusts the certificate for code signing (macOS asks for your login password);
#   4. writes its SHA-1 to app/.signing-identity (local, not in version control).
# If the keychain already holds a valid identity of that name, it only writes its SHA-1.
# The first build after this may ask whether codesign may use the key: choose Always Allow.
#
# Options: --name NAME (default "Monocle Local Signing"), --config FILE (default
# app/.signing-identity), --keychain FILE (default the login keychain).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="Monocle Local Signing"
CONFIG="$ROOT/.signing-identity"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
DRY_RUN=0
OPENSSL="${MONOCLE_OPENSSL:-/usr/bin/openssl}"
SECURITY="${MONOCLE_SECURITY:-/usr/bin/security}"
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --name) shift; NAME="$1" ;;
        --config) shift; CONFIG="$1" ;;
        --keychain) shift; KEYCHAIN="$1" ;;
        -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "make_signing_identity.sh: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done

# Runs a step, or in a dry run only prints it.
run() {
    if [ "$DRY_RUN" = 1 ]; then
        printf '+'; printf ' %s' "$@"; printf '\n'
    else
        "$@"
    fi
}

if [ "$DRY_RUN" = 1 ]; then
    echo "dry run: nothing is created, imported, trusted or written"
    WORK="<tmp>"
else
    # An identity of this name that is already valid is reused, not duplicated.
    # The listing is captured first and searched after: no early-closing pipe under pipefail.
    IDENTITIES="$("$SECURITY" find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
    EXISTING="$(printf '%s\n' "$IDENTITIES" | awk -v name="\"$NAME\"" 'index($0, name) { print $2; exit }')"
    if [ -n "$EXISTING" ]; then
        echo "$EXISTING" > "$CONFIG"
        echo "\"$NAME\" is already in the keychain: $EXISTING (written to $CONFIG)"
        exit 0
    fi
    WORK="$(mktemp -d)"
    trap 'rm -rf "$WORK"' EXIT
fi

# The p12 only carries the key from openssl to the keychain; its password lives for this run.
# (uuidgen, not tr < /dev/urandom | head: that pipe ends in SIGPIPE, which pipefail turns into an exit.)
if [ "$DRY_RUN" = 1 ]; then PASS="<random>"; else PASS="$(/usr/bin/uuidgen)"; fi

if [ "$DRY_RUN" = 1 ]; then
    echo "+ write $WORK/cert.cnf (CN=$NAME; basicConstraints CA:false; keyUsage digitalSignature; extendedKeyUsage codeSigning)"
else
    cat > "$WORK/cert.cnf" <<CNF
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
subjectKeyIdentifier = hash
CNF
fi

run "$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/cert.cnf" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem"
# OpenSSL 3 (Homebrew's, through MONOCLE_OPENSSL) writes AES/PBKDF2 PKCS#12 by default, which
# `security import` rejects as "MAC verification failed"; -legacy writes the 3DES/SHA-1 form it
# reads. The system's /usr/bin/openssl (LibreSSL) writes that form already and has no -legacy.
# Asking the version runs nothing that changes anything, so the dry run asks too.
P12_LEGACY=()
if "$OPENSSL" version 2>/dev/null | grep -q '^OpenSSL 3'; then P12_LEGACY=(-legacy); fi
run "$OPENSSL" pkcs12 -export ${P12_LEGACY[@]+"${P12_LEGACY[@]}"} -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/identity.p12" -passout "pass:$PASS"
run "$SECURITY" import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign
run "$SECURITY" add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

if [ "$DRY_RUN" = 1 ]; then
    echo "+ read the certificate's SHA-1: $OPENSSL x509 -in $WORK/cert.pem -noout -fingerprint -sha1"
    echo "+ check that '$SECURITY find-identity -v -p codesigning' lists it"
    echo "+ write the SHA-1 to $CONFIG"
    exit 0
fi

SHA="$("$OPENSSL" x509 -in "$WORK/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"
IDENTITIES="$("$SECURITY" find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
if ! printf '%s\n' "$IDENTITIES" | grep -qiF -- "$SHA"; then
    echo "make_signing_identity.sh: the certificate was imported but is not a valid code-signing identity yet." >&2
    echo "Open Keychain Access, find \"$NAME\" and set Code Signing to Always Trust, then run this again." >&2
    exit 1
fi
echo "$SHA" > "$CONFIG"
echo "created \"$NAME\": $SHA (written to $CONFIG; make_app.sh now signs with it)"

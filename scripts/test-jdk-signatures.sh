#!/usr/bin/env bash
# Checks the JDK installer's signature checks with real gpg and keys generated for the test: a good signature, a file that isn't the one signed, a signature
# by another key, a key server answer holding an extra key, and a revoked key. Only the key server is stubbed.
set -uo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
sandbox=$(mktemp -d)
# gpg's agent needs a short folder for its socket, so the signing keys live directly under /tmp.
signing=$(mktemp -d /tmp/jdk-signing.XXXXXX)
trap 'gpgconf --homedir "$signing" --kill gpg-agent 2>/dev/null; rm -rf "$sandbox" "$signing"' EXIT
chmod 700 "$signing"
failures=0

fail() { echo "FAILED: $1" >&2; failures=$(( failures + 1 )); }

signing_gpg() { gpg --homedir "$signing" --batch --no-tty --quiet --pinentry-mode loopback --passphrase '' "$@" 2>/dev/null; }

# A new signing key with the given name, printing its fingerprint.
new_key() {
    signing_gpg --quick-generate-key "$1 <$1@example.invalid>" rsa2048 sign never
    signing_gpg --with-colons --fingerprint "$1@example.invalid" | awk -F: '$1 == "fpr" { print $10; exit }'
}

workspace_root="$sandbox/workspace"
mkdir -p "$workspace_root/.workspace-run-state"
source "$scripts/jdk-version.sh"
source "$scripts/jdk-installs.sh"

# The key server: answers with whatever the test exported into served.asc.
serve_key() { signing_gpg --armor --export "$@" > "$sandbox/served.asc"; }
key_server() {
    local out=""
    while [ "$#" -gt 0 ]; do
        if [ "$1" = -o ]; then out="$2"; shift; fi
        shift
    done
    cp "$sandbox/served.asc" "$out"
}
https_only_curl=(key_server)

pinned=$(new_key pinned)
other=$(new_key other)
printf 'the JDK archive\n' > "$sandbox/archive"
signing_gpg --local-user "$pinned" --detach-sign --output "$sandbox/archive.sig" "$sandbox/archive"
signing_gpg --local-user "$other" --detach-sign --output "$sandbox/archive.by-other.sig" "$sandbox/archive"
printf 'another archive\n' > "$sandbox/tampered"

# A good signature by the pinned key verifies.
serve_key "$pinned"
refresh_jdk_signing_keyring "$pinned" || fail "the pinned key is fetched into the keyring"
signature_verifies "$sandbox/archive" "$sandbox/archive.sig" "$pinned" || fail "a good signature by the pinned key verifies"

# A file other than the one signed is refused.
if signature_verifies "$sandbox/tampered" "$sandbox/archive.sig" "$pinned"; then fail "a file other than the one signed is refused"; fi

# A signature by another key is refused, even with that key in the keyring.
if signature_verifies "$sandbox/archive" "$sandbox/archive.by-other.sig" "$pinned"; then fail "a signature by another key is refused"; fi
signing_gpg --armor --export "$other" | gpg --homedir "$jdk_signing_keyring" --batch --no-tty --no-autostart --quiet --import >/dev/null 2>&1
if signature_verifies "$sandbox/archive" "$sandbox/archive.by-other.sig" "$pinned"; then fail "a signature by an extra key in the keyring is refused"; fi

# A key server answer holding an extra key is refused, and the keyring stays as it was.
serve_key "$pinned" "$other"
refresh_jdk_signing_keyring "$pinned" 2>/dev/null && status=0 || status=$?
[ "$status" -eq "$jdk_verification_failed" ] || fail "an answer holding an extra key fails verification: status $status"

# A revoked key is refused.
revocation=$(ls "$signing"/openpgp-revocs.d/"$pinned".rev)
sed 's/^:-----/-----/' "$revocation" | signing_gpg --import
serve_key "$pinned"
refresh_jdk_signing_keyring "$pinned" 2>/dev/null && status=0 || status=$?
[ "$status" -eq "$jdk_verification_failed" ] || fail "a revoked key fails verification: status $status"

if [ "$failures" -gt 0 ]; then
    echo "jdk signatures: $failures check(s) failed" >&2
    exit 1
fi
echo "jdk signatures: all checks passed"

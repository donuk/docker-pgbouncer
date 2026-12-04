#!/bin/sh
# Builds TLS files from environment variables so that no certificates need to be
# mounted or baked into the image.
#
#   SERVER_TLS_CA_PEM / SERVER_TLS_CA_URL / SERVER_TLS_CA_SHA256
#       CAs used to verify the backend database server (server_tls_ca_file).
#   CLIENT_TLS_CERT_PEM + CLIENT_TLS_KEY_PEM
#       Certificate and key PgBouncer presents to clients (client_tls_cert_file,
#       client_tls_key_file).
#   CLIENT_TLS_CA_PEM / CLIENT_TLS_CA_URL / CLIENT_TLS_CA_SHA256
#       CAs used to verify client certificates (client_tls_ca_file).
#
# The resulting options are appended to $ENTRYPOINT_OVERRIDES. This script runs
# after 10-env-options.sh so that it can see the sslmode settings that script
# collected when deciding whether to warn. Any problem aborts startup rather than
# running with a different trust setup from the one that was asked for.
set -e

SERVER_CA_FILE="/etc/pgbouncer/server-ca.pem"
CLIENT_CERT_FILE="/etc/pgbouncer/client.crt"
CLIENT_KEY_FILE="/etc/pgbouncer/client.key"
CLIENT_CA_FILE="/etc/pgbouncer/client-ca.pem"

fail() {
    echo "tls: $*" >&2
    exit 1
}

# Write PEM text from an env var to a file. Some env sources can't hold newlines
# and use a literal \n instead, so accept that too.
pem_to_file() {
    case "$1" in
        *'
'*) printf '%s\n' "$1" > "$2" ;;
        *) printf '%b\n' "$1" > "$2" ;;
    esac
}

# Abort if an env source and an explicit PGBOUNCER_* file option are both given.
check_no_file_option() {
    eval "explicit=\${$1:-}"
    [ -z "$explicit" ] || fail "$1 conflicts with $2; set only one"
}

# True if option $1 will end up set to one of the modes in $2: the last value in
# the overrides file wins, otherwise whatever pgbouncer.ini already has.
option_is() {
    value=$(grep "^$1=" "$ENTRYPOINT_OVERRIDES" | tail -n 1 | cut -d = -f 2-) || true
    if [ -z "$value" ]; then
        value=$(grep -Ei "^[[:space:]]*$1[[:space:]]*=" "$ENTRYPOINT_INI" | tail -n 1 |
            sed 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*$//') || true
    fi
    printf '%s\n' "$value" | grep -Eqi "^($2)\$"
}

# Assemble a CA bundle from <PREFIX>_TLS_CA_PEM (inline PEM, may hold several
# certificates) and <PREFIX>_TLS_CA_URL (whitespace separated URLs, each pinned
# by the SHA-256 at the same position in <PREFIX>_TLS_CA_SHA256), and install it
# at $3.
build_ca_bundle() {
    prefix=$1
    label=$2
    dest=$3
    eval "ca_pem=\${${prefix}_TLS_CA_PEM:-}"
    eval "ca_url=\${${prefix}_TLS_CA_URL:-}"
    eval "ca_sha=\${${prefix}_TLS_CA_SHA256:-}"
    bundle=$(mktemp)

    if [ -n "$ca_pem" ]; then
        pem_to_file "$ca_pem" "$bundle"
    fi

    if [ -n "$ca_url" ]; then
        [ -n "$ca_sha" ] || fail "${prefix}_TLS_CA_URL requires ${prefix}_TLS_CA_SHA256"
        set -f
        set -- $ca_url
        sums=$(printf '%s\n' $ca_sha)
        set +f
        [ "$#" -eq "$(printf '%s\n' "$sums" | wc -l)" ] ||
            fail "${prefix}_TLS_CA_URL and ${prefix}_TLS_CA_SHA256 must list the same number of entries"

        i=0
        for url in "$@"; do
            i=$((i + 1))
            expected=$(printf '%s\n' "$sums" | sed -n "${i}p" | tr 'A-F' 'a-f')
            case "$expected" in
                *[!0-9a-f]* | "") fail "${prefix}_TLS_CA_SHA256 entry $i is not a hex SHA-256" ;;
            esac
            [ "${#expected}" -eq 64 ] || fail "${prefix}_TLS_CA_SHA256 entry $i is not a hex SHA-256"

            part=$(mktemp)
            curl --fail --silent --show-error --location --retry 3 --max-time 60 \
                --output "$part" "$url" || fail "could not download $url"
            actual=$(sha256sum "$part" | cut -d ' ' -f 1)
            [ "$actual" = "$expected" ] ||
                fail "checksum mismatch for $url (expected $expected, got $actual)"
            cat "$part" >> "$bundle"
            echo >> "$bundle"
            rm -f "$part"
        done
    fi

    count=$(openssl crl2pkcs7 -nocrl -certfile "$bundle" 2>/dev/null |
        openssl pkcs7 -print_certs -noout 2>/dev/null | grep -c '^subject=') || true
    [ "${count:-0}" -gt 0 ] || fail "no valid PEM certificates found in the configured $label CA sources"

    mv "$bundle" "$dest"
    chmod 644 "$dest"
    echo "Installed $count $label CA certificate(s) at $dest"
}

# Install CLIENT_TLS_CERT_PEM / CLIENT_TLS_KEY_PEM. The two must be supplied
# together and must belong to each other.
install_client_keypair() {
    [ -n "${CLIENT_TLS_CERT_PEM:-}" ] && [ -n "${CLIENT_TLS_KEY_PEM:-}" ] ||
        fail "CLIENT_TLS_CERT_PEM and CLIENT_TLS_KEY_PEM must be set together"

    cert=$(mktemp)
    key=$(mktemp)
    pem_to_file "$CLIENT_TLS_CERT_PEM" "$cert"
    pem_to_file "$CLIENT_TLS_KEY_PEM" "$key"

    cert_pub=$(openssl x509 -in "$cert" -noout -pubkey 2>/dev/null) ||
        fail "CLIENT_TLS_CERT_PEM does not contain a valid PEM certificate"
    key_pub=$(openssl pkey -in "$key" -passin pass: -pubout 2>/dev/null </dev/null) ||
        fail "CLIENT_TLS_KEY_PEM is not a valid unencrypted PEM private key"
    [ "$cert_pub" = "$key_pub" ] ||
        fail "CLIENT_TLS_KEY_PEM does not match CLIENT_TLS_CERT_PEM"

    mv "$cert" "$CLIENT_CERT_FILE"
    mv "$key" "$CLIENT_KEY_FILE"
    chmod 644 "$CLIENT_CERT_FILE"
    chmod 600 "$CLIENT_KEY_FILE"
    echo "Installed client TLS certificate and key at $CLIENT_CERT_FILE, $CLIENT_KEY_FILE"
}

# Install whatever is configured and append the matching options to the
# overrides file.
tls_install() {
    tls_overrides=$ENTRYPOINT_OVERRIDES

    if [ -n "${SERVER_TLS_CA_PEM:-}" ] || [ -n "${SERVER_TLS_CA_URL:-}" ]; then
        check_no_file_option PGBOUNCER_SERVER_TLS_CA_FILE "SERVER_TLS_CA_PEM / SERVER_TLS_CA_URL"
        build_ca_bundle SERVER server "$SERVER_CA_FILE"
        server_ca_configured=1
        echo "server_tls_ca_file=$SERVER_CA_FILE" >> "$tls_overrides"
    fi

    if [ -n "${CLIENT_TLS_CERT_PEM:-}" ] || [ -n "${CLIENT_TLS_KEY_PEM:-}" ]; then
        check_no_file_option PGBOUNCER_CLIENT_TLS_CERT_FILE "CLIENT_TLS_CERT_PEM"
        check_no_file_option PGBOUNCER_CLIENT_TLS_KEY_FILE "CLIENT_TLS_KEY_PEM"
        install_client_keypair
        client_keypair_configured=1
        echo "client_tls_cert_file=$CLIENT_CERT_FILE" >> "$tls_overrides"
        echo "client_tls_key_file=$CLIENT_KEY_FILE" >> "$tls_overrides"
    fi

    if [ -n "${CLIENT_TLS_CA_PEM:-}" ] || [ -n "${CLIENT_TLS_CA_URL:-}" ]; then
        check_no_file_option PGBOUNCER_CLIENT_TLS_CA_FILE "CLIENT_TLS_CA_PEM / CLIENT_TLS_CA_URL"
        build_ca_bundle CLIENT client "$CLIENT_CA_FILE"
        client_ca_configured=1
        echo "client_tls_ca_file=$CLIENT_CA_FILE" >> "$tls_overrides"
    fi
}

# Warn when a CA or certificate is installed but sslmode means it isn't used to
# protect or verify anything.
tls_warn() {
    if [ -n "$server_ca_configured" ] && ! option_is server_tls_sslmode 'verify-ca|verify-full'; then
        echo "tls: warning: a server CA is installed but server_tls_sslmode is not verify-ca/verify-full, so the server certificate is not being verified" >&2
    fi

    if [ -n "$client_keypair_configured" ] && ! option_is client_tls_sslmode 'require|verify-ca|verify-full'; then
        echo "tls: warning: a client TLS certificate is installed but client_tls_sslmode is not require/verify-ca/verify-full, so clients are not required to use TLS" >&2
    fi

    if [ -n "$client_ca_configured" ] && ! option_is client_tls_sslmode 'verify-ca|verify-full'; then
        echo "tls: warning: a client CA is installed but client_tls_sslmode is not verify-ca/verify-full, so client certificates are not being verified" >&2
    fi
}

tls_install
tls_warn

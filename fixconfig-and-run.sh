#!/bin/sh
set -e

PGBOUNCER_INI="/etc/pgbouncer/pgbouncer.ini"

SERVER_CA_FILE="/etc/pgbouncer/server-ca.pem"

overrides=$(mktemp)
tmpfile=$(mktemp)

fail() {
    echo "fixconfig: $*" >&2
    exit 1
}

# Assemble a CA bundle for verifying backend servers from SERVER_TLS_CA_PEM
# (inline PEM, may hold several certificates) and SERVER_TLS_CA_URL (whitespace
# separated URLs, each pinned by the SHA-256 at the same position in
# SERVER_TLS_CA_SHA256). Any failure aborts startup rather than running with a
# trust store that differs from what was asked for.
build_server_ca() {
    bundle=$(mktemp)

    if [ -n "${SERVER_TLS_CA_PEM:-}" ]; then
        case "$SERVER_TLS_CA_PEM" in
            *'
'*) printf '%s\n' "$SERVER_TLS_CA_PEM" >> "$bundle" ;;
            # Some env sources can't hold newlines and use a literal \n instead
            *) printf '%b\n' "$SERVER_TLS_CA_PEM" >> "$bundle" ;;
        esac
    fi

    if [ -n "${SERVER_TLS_CA_URL:-}" ]; then
        [ -n "${SERVER_TLS_CA_SHA256:-}" ] || fail "SERVER_TLS_CA_URL requires SERVER_TLS_CA_SHA256"
        set -f
        set -- $SERVER_TLS_CA_URL
        sums=$(printf '%s\n' $SERVER_TLS_CA_SHA256)
        set +f
        [ "$#" -eq "$(printf '%s\n' "$sums" | wc -l)" ] ||
            fail "SERVER_TLS_CA_URL and SERVER_TLS_CA_SHA256 must list the same number of entries"

        i=0
        for url in "$@"; do
            i=$((i + 1))
            expected=$(printf '%s\n' "$sums" | sed -n "${i}p" | tr 'A-F' 'a-f')
            case "$expected" in
                *[!0-9a-f]* | "") fail "SERVER_TLS_CA_SHA256 entry $i is not a hex SHA-256" ;;
            esac
            [ "${#expected}" -eq 64 ] || fail "SERVER_TLS_CA_SHA256 entry $i is not a hex SHA-256"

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
    [ "${count:-0}" -gt 0 ] || fail "no valid PEM certificates found in the configured server CA sources"

    mv "$bundle" "$SERVER_CA_FILE"
    chmod 644 "$SERVER_CA_FILE"
    echo "Installed $count server CA certificate(s) at $SERVER_CA_FILE"
}

# Collect settings as "option=value" lines; when an option appears twice the
# later line wins. LISTEN_ADDR / LISTEN_PORT are the legacy names (with
# defaults), PGBOUNCER_<OPTION> maps to the [pgbouncer] option of the same name.
echo "listen_addr=${LISTEN_ADDR:-0.0.0.0}" > "$overrides"
echo "listen_port=${LISTEN_PORT:-6432}" >> "$overrides"

if [ -n "${SERVER_TLS_CA_PEM:-}" ] || [ -n "${SERVER_TLS_CA_URL:-}" ]; then
    [ -z "${PGBOUNCER_SERVER_TLS_CA_FILE:-}" ] ||
        fail "PGBOUNCER_SERVER_TLS_CA_FILE conflicts with SERVER_TLS_CA_PEM / SERVER_TLS_CA_URL; set only one"
    build_server_ca
    server_ca_configured=1
    echo "server_tls_ca_file=$SERVER_CA_FILE" >> "$overrides"
fi

env | while IFS= read -r entry; do
    name="${entry%%=*}"
    value="${entry#*=}"
    case "$name" in
        # Injected by Kubernetes for a Service called "pgbouncer"; not options
        PGBOUNCER_PORT | PGBOUNCER_PORT_* | PGBOUNCER_SERVICE_HOST | PGBOUNCER_SERVICE_PORT | PGBOUNCER_SERVICE_PORT_*)
            continue
            ;;
        PGBOUNCER_?*)
            option=$(printf '%s' "${name#PGBOUNCER_}" | tr 'A-Z' 'a-z')
            case "$option" in
                *[!a-z0-9_]*) continue ;;
            esac
            echo "$option=$value" >> "$overrides"
            ;;
    esac
done

# Drop any existing definition of an overridden option from [pgbouncer] and
# write the new values straight after the section header (adding the section
# if the file has none). Other sections are left untouched.
awk -v overrides="$overrides" '
function emit(   i) {
    for (i = 1; i <= n; i++) print order[i] " = " value[order[i]]
}
BEGIN {
    while ((getline line < overrides) > 0) {
        i = index(line, "=")
        key = substr(line, 1, i - 1)
        if (!(key in value)) order[++n] = key
        value[key] = substr(line, i + 1)
    }
    close(overrides)
}
/^[ \t]*\[.*\][ \t]*$/ {
    section = $0
    gsub(/[ \t\[\]]/, "", section)
    in_pgbouncer = (tolower(section) == "pgbouncer")
    print
    if (in_pgbouncer && !done) {
        emit()
        done = 1
    }
    next
}
in_pgbouncer && match($0, /^[ \t]*[A-Za-z0-9_.]+[ \t]*=/) {
    key = substr($0, 1, RLENGTH - 1)
    gsub(/[ \t]/, "", key)
    if (tolower(key) in value) next
}
{ print }
END {
    if (!done) {
        print "[pgbouncer]"
        emit()
    }
}
' "$PGBOUNCER_INI" > "$tmpfile"

rm -f "$overrides"
mv "$tmpfile" "$PGBOUNCER_INI"
chown pgbouncer:pgbouncer "$PGBOUNCER_INI"

if [ -n "$server_ca_configured" ] && ! grep -Eqi '^[[:space:]]*server_tls_sslmode[[:space:]]*=[[:space:]]*verify-(ca|full)' "$PGBOUNCER_INI"; then
    echo "fixconfig: warning: a server CA is installed but server_tls_sslmode is not verify-ca/verify-full, so the server certificate is not being verified" >&2
fi

cat /etc/pgbouncer/pgbouncer.ini | sed '/^\s*$/ d; /^\s*;/ d;'
echo "Running $@"
# Now run the original command (pass all arguments through)
exec "$@"

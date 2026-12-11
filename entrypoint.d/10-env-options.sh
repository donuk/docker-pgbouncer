#!/bin/sh
# Turn environment variables into pgbouncer.ini options by appending
# "option=value" lines to the overrides file. When an option appears twice the
# later line wins. LISTEN_ADDR / LISTEN_PORT are the legacy names (with
# defaults), PGBOUNCER_<OPTION> maps to the [pgbouncer] option of the same name.
set -e

echo "listen_addr=${LISTEN_ADDR:-0.0.0.0}" >> "$ENTRYPOINT_OVERRIDES"
echo "listen_port=${LISTEN_PORT:-6432}" >> "$ENTRYPOINT_OVERRIDES"

# No pidfile by default. pgbouncer runs as PID 1 in the container, so a pidfile
# left behind by an unclean shutdown makes the next start think that PID is
# still alive - it is the new entrypoint itself. Set PGBOUNCER_PIDFILE if you
# need one.
echo "pidfile=${PGBOUNCER_PIDFILE:-}" >> "$ENTRYPOINT_OVERRIDES"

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
            echo "$option=$value" >> "$ENTRYPOINT_OVERRIDES"
            ;;
    esac
done

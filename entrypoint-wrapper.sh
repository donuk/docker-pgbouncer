#!/bin/sh
set -e

# Run the original entrypoint first, with a no-op command so that it returns here
# after applying its own settings (database, auth_type, userlist). Our steps must
# come after it: it rewrites auth_type from AUTH_TYPE, which would otherwise
# discard PGBOUNCER_AUTH_TYPE.
/entrypoint.sh true

# Run every executable /entrypoint.d/*.sh in name order. Scripts configure
# PgBouncer by appending "option=value" lines to $ENTRYPOINT_OVERRIDES (later
# lines win); 90-apply-overrides.sh writes them into $ENTRYPOINT_INI. A script
# that exits non-zero aborts startup.
#
# These variables deliberately don't start with PGBOUNCER_, which is reserved
# for pgbouncer.ini options.
ENTRYPOINT_INI="/etc/pgbouncer/pgbouncer.ini"
ENTRYPOINT_OVERRIDES=$(mktemp)
export ENTRYPOINT_INI ENTRYPOINT_OVERRIDES

for script in /entrypoint.d/*.sh; do
    [ -f "$script" ] || continue
    if [ ! -x "$script" ]; then
        echo "Ignoring $script: not executable" >&2
        continue
    fi
    "$script" || {
        echo "$script failed with status $?" >&2
        exit 1
    }
done

rm -f "$ENTRYPOINT_OVERRIDES"

echo "Running $@"
exec "$@"

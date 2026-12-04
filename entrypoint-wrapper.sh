#!/bin/sh
set -e

# Pass all arguments along to the original entrypoint, but force the command to /run-entrypoint-d.sh
exec /entrypoint.sh /run-entrypoint-d.sh "$@"

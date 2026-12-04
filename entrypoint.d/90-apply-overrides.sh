#!/bin/sh
# Drop any existing definition of an overridden option from [pgbouncer] and
# write the new values straight after the section header (adding the section
# if the file has none). Other sections are left untouched.
set -e

tmpfile=$(mktemp)

awk -v overrides="$ENTRYPOINT_OVERRIDES" '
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
' "$ENTRYPOINT_INI" > "$tmpfile"

mv "$tmpfile" "$ENTRYPOINT_INI"
chown pgbouncer:pgbouncer "$ENTRYPOINT_INI"

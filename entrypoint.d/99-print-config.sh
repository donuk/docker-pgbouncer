#!/bin/sh
set -e

sed '/^\s*$/ d; /^\s*;/ d;' "$ENTRYPOINT_INI"

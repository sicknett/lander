#!/bin/sh
# Starts Lander as its own user. Started as root (the default), it first makes sure the data
# folder belongs to that user: a folder Docker or a NAS made for a bind mount is owned by root,
# and Lander could not write to it. PUID and PGID choose another user and group (as many NAS
# apps expect); the default is 10001.
set -eu

DATA="${LANDER_DATA:-/data}"
PUID="${PUID:-10001}"
PGID="${PGID:-$PUID}"

if [ "$(id -u)" = "0" ]; then
    mkdir -p "$DATA"
    # Only when something there is not already the user's, so a large folder is not walked at
    # every start.
    if [ -n "$(find "$DATA" \( ! -user "$PUID" -o ! -group "$PGID" \) -print -quit 2>/dev/null)" ]; then
        chown -R "$PUID:$PGID" "$DATA"
    fi
    exec setpriv --reuid="$PUID" --regid="$PGID" --clear-groups /usr/local/bin/lander "$@"
fi

exec /usr/local/bin/lander "$@"

#!/bin/sh
set -e

PUID=${PUID:-1000}
PGID=${PGID:-1000}
UMASK=${UMASK:-002}

# Apply umask for shared homelab volume writes (002 ensures group-writable rw-rw-r-- / rwxrwxr-x)
umask "$UMASK"

# If running as root, manage user/group IDs and drop privileges via su-exec
if [ "$(id -u)" = '0' ]; then
    # Configure shelfd group
    if ! getent group shelfd >/dev/null 2>&1; then
        groupadd -g "$PGID" shelfd 2>/dev/null || addgroup -g "$PGID" shelfd 2>/dev/null || true
    else
        groupmod -o -g "$PGID" shelfd 2>/dev/null || true
    fi

    # Configure shelfd user
    if ! getent passwd shelfd >/dev/null 2>&1; then
        useradd -u "$PUID" -g "$PGID" -d /data -s /bin/sh shelfd 2>/dev/null || \
        adduser -u "$PUID" -G shelfd -h /data -s /bin/sh -D shelfd 2>/dev/null || true
    else
        usermod -o -u "$PUID" -g "$PGID" shelfd 2>/dev/null || true
    fi

    # Ensure internal data directories exist and are owned by shelfd
    mkdir -p /data/covers /data/plugins /data/models /data/backups
    if [ -d "/usr/share/shelfd/builtin-plugins" ]; then
        for pdir in /usr/share/shelfd/builtin-plugins/*; do
            [ -d "$pdir" ] || continue
            pname=$(basename "$pdir")
            if [ ! -d "/data/plugins/$pname" ]; then
                cp -R "$pdir" "/data/plugins/$pname"
            elif [ -f "/data/plugins/$pname/.shelfd-user-managed" ]; then
                echo "[shelfd] Preserving user-managed plugin '$pname'"
            else
                if [ -f "$pdir/plugin.json" ]; then
                    cp -f "$pdir/plugin.json" "/data/plugins/$pname/plugin.json"
                fi
                if [ -d "$pdir/dist" ]; then
                    rm -rf "/data/plugins/$pname/dist"
                    cp -R "$pdir/dist" "/data/plugins/$pname/dist"
                fi
            fi
        done
    fi
    chown -R "$PUID:$PGID" /data

    # Audiobookshelf Sanctity (@librarian):
    # NEVER recursively chown /library! In multi-gigabyte or terabyte shared homelab setups,
    # recursive chowning causes long startup delays and unwanted inode touches.
    if [ -d "/library" ] && [ ! -w "/library" ]; then
        echo "[shelfd] Warning: /library is not writable by UID $PUID"
    fi

    if command -v gosu >/dev/null 2>&1; then
        exec gosu "$PUID:$PGID" "$@"
    elif command -v su-exec >/dev/null 2>&1; then
        exec su-exec "$PUID:$PGID" "$@"
    else
        exec "$@"
    fi
fi

# Already non-root
exec "$@"


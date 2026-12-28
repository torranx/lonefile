#!/bin/bash
# Runs a command with LONEFILE_NET set to a mounted network drive, served by this Mac to itself, then removes it.
# Usage: scripts/with-network-drive.sh <command> [arguments]
set -uo pipefail
T=$(cd "$(mktemp -d)" && pwd -P); M=/usr/libexec/apache2; PORT=18080
mkdir "$T/root" "$T/db" "$T/mnt"
{
  echo "ServerRoot \"$T\""; echo "ServerName localhost"; echo "Listen 127.0.0.1:$PORT"; echo "PidFile \"$T/httpd.pid\""; echo "Mutex file:$T default"
  # Otherwise Apache hangs up on an idle connection just as macOS writes to it, and macOS drops the drive.
  echo "KeepAliveTimeout 600"; echo "MaxKeepAliveRequests 0"
  for m in mpm_prefork authz_core authz_host unixd dav dav_fs mime setenvif; do [ -f "$M/mod_$m.so" ] && echo "LoadModule ${m}_module $M/mod_$m.so"; done
  echo "TypesConfig /private/etc/apache2/mime.types"; echo "DocumentRoot \"$T/root\""; echo "ErrorLog \"$T/error.log\""; echo "DavLockDB \"$T/db/lock\""
  echo "<Directory \"$T/root\">"; echo "Dav On"; echo "Require local"; echo "AllowOverride None"; echo "</Directory>"
} > "$T/httpd.conf"
cleanup() {
  /sbin/umount "$T/mnt" 2>/dev/null || /sbin/umount -f "$T/mnt" 2>/dev/null
  [ -f "$T/httpd.pid" ] && kill -9 -- "-$(cat "$T/httpd.pid")" 2>/dev/null
  # Never delete through a drive that's still mounted.
  if mount | grep -qF " on $T/mnt "; then echo "couldn't unmount $T/mnt"; else rm -rf "$T"; fi
}
trap cleanup EXIT
/usr/sbin/httpd -f "$T/httpd.conf" || exit 1
sleep 1
perl -e 'alarm 20; exec @ARGV' /sbin/mount_webdav -S -v OCNET "http://127.0.0.1:$PORT/" "$T/mnt" || { echo "couldn't mount the network drive"; cat "$T/error.log"; exit 1; }
LONEFILE_NET="$T/mnt" "$@"

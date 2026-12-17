#!/bin/bash

#
# Icinga 2 config generator, called by gen_config.sh
#
# The new configuration is validated first. If it is invalid, the previous one is kept, so a problem
# on the Icinga 2 side never affects the running Icinga 2 or the other services.
#

set -e

test -f /var/run/nms-services/icinga2.disabled && exit 0

CONF_DIR=/etc/icinga2
WEB_DIR=/etc/icingaweb2
STAGING=$(mktemp -d /tmp/icinga2.XXXXXX)
trap 'rm -rf "$STAGING"' EXIT

cd /usr/local/bin/config_generator

mkdir -p "$STAGING/nms/custom"
cp "$CONF_DIR/icinga2.conf" "$STAGING/"
cp "$CONF_DIR/nms/runtime.conf" "$STAGING/nms/"
cp /config/icinga2.conf.d/*.conf "$STAGING/nms/custom/" 2>/dev/null || true
./nag2icinga2.pl config > "$STAGING/nms/objects.conf"
./nag2icinga2.pl roles > "$STAGING/roles.ini"

# The daemon runs as nagios
chown -R nagios:nagios "$STAGING"
chmod -R u=rwX,go= "$STAGING"

if ! icinga2 daemon -C -c "$STAGING/icinga2.conf" > "$STAGING/check.log" 2>&1; then
	cat "$STAGING/check.log"
	echo "ERROR: The generated Icinga 2 configuration is invalid, the previous one is kept."
	exit 1
fi

rm -rf "$CONF_DIR/nms/custom"
mv "$STAGING/nms/custom" "$CONF_DIR/nms/custom"
mv "$STAGING/nms/objects.conf" "$CONF_DIR/nms/objects.conf"

mkdir -p "$WEB_DIR"
install -o www-data -g www-data -m 640 "$STAGING/roles.ini" "$WEB_DIR/roles.ini"

# Reload keeps the check states and the scheduling
if pidof runsvdir >/dev/null && test -d /etc/service/icinga2; then
	sv hup icinga2
fi

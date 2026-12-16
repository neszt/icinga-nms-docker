#!/bin/bash

#
# Logging: startup output gets the [init] prefix, runit log services prefix the service output
#

exec 3>&1 4>&2 > >(exec /bin/sed -u 's/^/[init] /') 2>&1
INIT_LOG_PID=$!
# Flush the prefixed startup output if the script exits early.
trap 'exec 1>&3 2>&4; wait "$INIT_LOG_PID" 2>/dev/null' EXIT

#
# Default config, sample files, account: admin / admin
#

test -f /config/nag.xml || cp -a /usr/local/config.sample/* /config/

SERVICE_STATE_DIR=/var/run/nms-services
mkdir -p "$SERVICE_STATE_DIR"
for service in icinga smokeping smokeping-rawlog-exporter munin prometheus grafana; do
	rm -f "${SERVICE_STATE_DIR}/${service}.disabled"
done

#
# Icinga
#

echo "Setting up Icinga .."

chown nagios:adm /var/log/icinga
touch /var/log/icinga/icinga.log
chmod 644 /var/log/icinga/icinga.log
mkdir -p /var/lib/icinga/rw # && mkfifo -m 777 /var/lib/icinga/rw/icinga.cmd
chown -R nagios:www-data /var/cache/icinga && chmod 2750 /var/cache/icinga
mkdir -p /var/lib/icinga/spool/checkresults && chown -R nagios: /var/lib/icinga
mkdir -p /var/log/icinga/archives && chown nagios:adm /var/log/icinga/archives

cp -a /config/icinga_plugins/* /usr/local/sbin/ >/dev/null 2>/dev/null || true
sed -i "s,__ICINGA_EXTINFO__,$ICINGA_EXTINFO,g" /etc/nagios-plugins/config/mattermost.cfg

if [ -z "${ICINGA_EXTINFO}" ]; then
    echo "ICINGA_EXTINFO is empty. Icinga disabled."
	touch "${SERVICE_STATE_DIR}/icinga.disabled"
    rm -rf /etc/service/icinga
fi

#
# SSH / SSL
#

KEY_DIR=/root/.ssh
mkdir -p $KEY_DIR
echo -e $SSH_RSA_KEY_BASE > $KEY_DIR/id_rsa_base
echo -e $SSH_RSA_KEY_BASE_PUB > $KEY_DIR/id_rsa_base.pub
chmod 600 $KEY_DIR/id_rsa*
sed -i 's/^CipherString = DEFAULT@SECLEVEL=2/CipherString = DEFAULT@SECLEVEL=1/' /etc/ssl/openssl.cnf
echo "Host *" >> $KEY_DIR/config
echo "  IdentityFile ~/.ssh/id_rsa_base" >> $KEY_DIR/config

#
# Smokeping
#

echo "Setting up Smokeping .."

chown -R smokeping: /var/lib/smokeping
sed -i '/^cgiurl/d' /etc/smokeping/config.d/General
echo cgiurl = $SMOKEPING_URL \# Autgenereated >> /etc/smokeping/config.d/General
mkdir -p /var/run/smokeping /var/lib/smokeping/__cgi && chown smokeping: /var/lib/smokeping/__cgi

if [ -n "${SMOKEPING_RAWLOG}" ]; then
    echo " - SMOKEPING_RAWLOG: yes [daily rawlog enabled]"
else
    echo " - SMOKEPING_RAWLOG: no [no rawlog enabled]"
    touch "${SERVICE_STATE_DIR}/smokeping-rawlog-exporter.disabled"
    rm -rf /etc/service/smokeping-rawlog-exporter
fi

SMOKEPING_DEBUG_VALUE=$(printf '%s' "${SMOKEPING_DEBUG-yes}" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
case "${SMOKEPING_DEBUG_VALUE}" in
    yes|true|1|on)
        echo " - SMOKEPING_DEBUG: yes [smokeping debugging enabled]"
        export SMOKEPING_DEBUG=yes
        ;;
    no|false|0|off|'')
        echo " - SMOKEPING_DEBUG: no [smokeping debugging disabled]"
        export SMOKEPING_DEBUG=no
        ;;
    *)
        echo " - SMOKEPING_DEBUG: invalid [${SMOKEPING_DEBUG_VALUE}] [container startup failed]" >&2
        exit 64
        ;;
esac

if [ -z "${SMOKEPING_URL}" ]; then
    echo "SMOKEPING_URL is empty. Smokeping disabled."
	touch "${SERVICE_STATE_DIR}/smokeping.disabled"
    rm -rf /etc/service/smokeping
fi

#
# Munin
#

echo "Setting up Munin .."

mkdir -p /var/lib/munin /var/lib/munin/cgi-tmp/munin-cgi-graph
chown -R munin: /var/lib/munin
chown -R www-data: /var/lib/munin/cgi-tmp

if [ -z "${MUNIN_URL}" ]; then
    echo "MUNIN_URL is empty. Munin disabled."
	touch "${SERVICE_STATE_DIR}/munin.disabled"
    rm -rf /etc/cron.d/munin
fi

#
# Prometheus / Grafana
#

echo "Setting up Prometheus and Grafana .."

mkdir -p /var/lib/prometheus /var/lib/grafana /var/log/grafana
chown -R prometheus:prometheus /var/lib/prometheus
chown -R grafana:grafana /var/lib/grafana /var/log/grafana

case "${PROMETHEUS_ENABLED-yes}" in
    yes|true|1|on) ;;
    *)
        echo "PROMETHEUS_ENABLED is [${PROMETHEUS_ENABLED}]. Prometheus disabled."
        touch "${SERVICE_STATE_DIR}/prometheus.disabled"
        rm -rf /etc/service/prometheus
        ;;
esac

case "${GRAFANA_ENABLED-yes}" in
    yes|true|1|on) ;;
    *)
        echo "GRAFANA_ENABLED is [${GRAFANA_ENABLED}]. Grafana disabled."
        touch "${SERVICE_STATE_DIR}/grafana.disabled"
        rm -rf /etc/service/grafana
        ;;
esac

if [ -n "${NMS_URL}" ]; then
    nms_host="${NMS_URL#*://}"
    nms_host="${nms_host%%/*}"
    export GF_SERVER_PROTOCOL=http
    export GF_SERVER_DOMAIN="${nms_host}"
    export GF_SERVER_ROOT_URL="${NMS_URL%/}/grafana/"
    export GF_SERVER_SERVE_FROM_SUB_PATH=true
fi

#
# Timezone
#

echo "Setting up timezone .."

test -f /usr/share/zoneinfo/${TIMEZONE} && ln -sf /usr/share/zoneinfo/${TIMEZONE} /etc/localtime || echo Timezone error - Invalid TIMEZONE: [${TIMEZONE}]
dpkg-reconfigure --frontend noninteractive tzdata

#
# Php-fpm
#

mkdir -p --mode=07500 /run/php
chown www-data:www-data /run/php

#
# Git
#

git config --global pull.rebase false

#
# Prepare
#

cd /config && touch nag.xml && gen_config.sh 1

#
# Hosts
#

cat hosts 2>/dev/null >> /etc/hosts

#
# Autopull
#

CRON_FILE="/etc/cron.d/autopull"

if [ -z "${GIT_AUTOPULL_SCHEDULE}" ]; then
    echo "GIT_AUTOPULL_SCHEDULE is empty. Function disabled."
    rm -rf ${CRON_FILE}
else
    echo "GIT_AUTOPULL_SCHEDULE is set to [ ${GIT_AUTOPULL_SCHEDULE} ]. Function enabled."
	sed -i "s|__GIT_AUTOPULL_SCHEDULE__|${GIT_AUTOPULL_SCHEDULE}|" ${CRON_FILE}
fi

#
# Runit
#

# Restore the original output: the runit log services and the autopull job add their own prefixes.
trap - EXIT
exec 1>&3 2>&4 3>&- 4>&-

# Only stderr is prefixed here: it carries the messages of runsvdir and runsv, while stdout is
# inherited by the log services, which have already prefixed the service output.
runsvdir /etc/service 2> >(exec /bin/sed -u 's/^/[runit] /') &
RUNSVDIR_PID=$!

RAWLOG_IMPORTER_PID=
if [ -n "${SMOKEPING_RAWLOG}" ]; then
    (
        /usr/bin/python3 /usr/local/bin/smokeping_rawlog_importer.py ||
            echo "WARNING: SmokePing rawlog history import failed; continuing with live samples."
    ) > >(exec /bin/sed -u 's/^/[smokeping-rawlog-importer] /') 2>&1 &
    RAWLOG_IMPORTER_PID=$!
fi

shutdown() {
    trap - TERM INT
    if [ -n "${RAWLOG_IMPORTER_PID}" ] && kill -0 "$RAWLOG_IMPORTER_PID" 2>/dev/null; then
        kill -TERM "$RAWLOG_IMPORTER_PID" 2>/dev/null || true
        wait "$RAWLOG_IMPORTER_PID" 2>/dev/null || true
    fi
    kill -HUP "$RUNSVDIR_PID" 2>/dev/null || true
    wait "$RUNSVDIR_PID" 2>/dev/null || true
    for service in /etc/service/*; do
        test -d "$service" || continue
        sv -w 30 exit "$service" 2>&1 | /bin/sed -u 's/^/[init] /' || true
    done
    exit 0
}

trap shutdown TERM INT
wait "$RUNSVDIR_PID"

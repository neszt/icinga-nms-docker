FROM debian:bookworm

LABEL maintainer="Neszt Tibor <tibor@neszt.hu>"
LABEL org.opencontainers.image.source https://github.com/neszt/icinga-nms-docker

ENV ACEJS=v1.45.2
ENV ICINGA2_VERSION=2.16.7
ENV ICINGAWEB2_VERSION=2.14.1
ENV ICINGADB_WEB_VERSION=1.5.2
ENV CHECK_SSL_CERT_VERSION=v2.103.6
ENV CHECK_RBL_VERSION=v1.8.1
ENV CHECK_LIBRENMS_ALERTS_VERSION=1.0.1
ENV CHECK_IPMI_SENSOR_VERSION=v3.14
ENV CHECK_TRUENAS_EXTENDED_PLAY_VERSION=ebae18bc20fbebd512294fbdbf3fb8b2b64794c9
ENV CHECK_SIP_VERSION=aa441910e624260c047b7dce9cd09c01bc57980d
ENV GRAFANA_DASHBOARD_URL=https://grafana.com/api/dashboards/24467/revisions/1/download
ENV GRAFANA_NODE_EXPORTER_DASHBOARD_URL=https://grafana.com/api/dashboards/1860/revisions/46/download

RUN export DEBIAN_FRONTEND=noninteractive && \
	# buster needed for older icinga
	echo deb http://archive.debian.org/debian buster main >> /etc/apt/sources.list && \
	apt-get update && \
	apt-get install -y --no-install-recommends ca-certificates curl gnupg && \
	mkdir -p /etc/apt/keyrings && \
	curl -fsSL https://apt.grafana.com/gpg.key | gpg --dearmor -o /etc/apt/keyrings/grafana.gpg && \
	echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" > /etc/apt/sources.list.d/grafana.list && \
	apt-get update && apt-get -y dist-upgrade && \
	apt-get install -y --install-recommends vim telnet tcpdump less acl runit cron git nginx icinga nagios-nrpe-plugin curl smokeping munin fcgiwrap spawn-fcgi php-fpm make xalan xsltproc python3 python3-urllib3 python3-requests libxml2-utils libxml-simple-perl libjson-xs-perl libnet-openssh-perl libdbi-perl libdbd-pg-perl libfrontier-rpc-perl liburi-encode-perl libdata-uuid-perl libcapture-tiny-perl libdata-validate-domain-perl libdata-validate-ip-perl libnet-dns-perl libnet-ip-perl libmonitoring-plugin-perl libcpanel-json-xs-perl libswitch-perl libcrypt-des-perl libcrypt-rijndael-perl libdigest-hmac-perl bc freeipmi-tools nagios-plugins-contrib sipsak && \
	apt-get install -y --no-install-recommends prometheus grafana && \
	# icinga2 and its web interface, served by nginx and php-fpm
	curl -fsSL https://packages.icinga.com/icinga.key | gpg --dearmor -o /etc/apt/keyrings/icinga.gpg && \
	echo "deb [signed-by=/etc/apt/keyrings/icinga.gpg] https://packages.icinga.com/debian icinga-bookworm main" > /etc/apt/sources.list.d/icinga.list && \
	apt-get update && \
	apt-get install -y --no-install-recommends "icinga2-bin=${ICINGA2_VERSION}-*" "icinga2-common=${ICINGA2_VERSION}-*" "icingaweb2=${ICINGAWEB2_VERSION}-*" "icingaweb2-common=${ICINGAWEB2_VERSION}-*" "icingacli=${ICINGAWEB2_VERSION}-*" "php-icinga=${ICINGAWEB2_VERSION}-*" "icingadb-web=${ICINGADB_WEB_VERSION}-*" && \
	mkdir -p /usr/local/share/grafana/dashboards && \
	curl -fL --retry 3 "${GRAFANA_DASHBOARD_URL}" -o /usr/local/share/grafana/dashboards/linux-servers.json && \
	curl -fL --retry 3 "${GRAFANA_NODE_EXPORTER_DASHBOARD_URL}" -o /usr/local/share/grafana/dashboards/node-exporter-full.json && \
	# ace.js min
	curl -fL https://raw.githubusercontent.com/ajaxorg/ace-builds/refs/tags/${ACEJS}/src-min/ace.js > /var/www/html/ace.js && \
	# nagios-plugins-contrib upgrades
	curl -fL https://raw.githubusercontent.com/matteocorti/check_ssl_cert/${CHECK_SSL_CERT_VERSION}/check_ssl_cert > /usr/lib/nagios/plugins/check_ssl_cert && \
	curl -fL https://raw.githubusercontent.com/matteocorti/check_rbl/${CHECK_RBL_VERSION}/check_rbl | sed '1 s/^.*$/#!\/usr\/bin\/perl/' > /usr/lib/nagios/plugins/check_rbl && \
	curl -fL https://raw.githubusercontent.com/thomas-krenn/check_ipmi_sensor_v3/${CHECK_IPMI_SENSOR_VERSION}/check_ipmi_sensor > /usr/lib/nagios/plugins/check_ipmi_sensor && \
	# outer check scripts
	curl -fL https://raw.githubusercontent.com/neszt/check-librenms-alerts/${CHECK_LIBRENMS_ALERTS_VERSION}/check_librenms_alerts.pl > /usr/local/bin/check_librenms_alerts.pl && chmod +x /usr/local/bin/check_librenms_alerts.pl && \
	curl -fL https://raw.githubusercontent.com/StewLG/check_truenas_extended_play/${CHECK_TRUENAS_EXTENDED_PLAY_VERSION}/check_truenas_extended_play.py > /usr/local/bin/check_truenas_extended_play.py && chmod +x /usr/local/bin/check_truenas_extended_play.py && \
	curl -fL https://raw.githubusercontent.com/bashtoni/nagios-check-sip/${CHECK_SIP_VERSION}/check_sip > /usr/local/bin/check_sip && chmod +x /usr/local/bin/check_sip && \
	sed -i '2i\# nagios: -epn' /usr/local/bin/check_sip && \
	sed -i 's|/usr/lib64/nagios/plugins|/usr/lib/nagios/plugins|g' /usr/local/bin/check_sip && \
	# conf php-fpm to not clear env variables
	sed -i '/clear_env/s/^;//' /etc/php/8.2/fpm/pool.d/www.conf && \
	# conf php-fpm to enable root user and group
	sed -i '/^user/s/www-data/root/' /etc/php/8.2/fpm/pool.d/www.conf && \
	sed -i '/^group/s/www-data/root/' /etc/php/8.2/fpm/pool.d/www.conf && \
	# remove nginx default site
	rm /etc/nginx/sites-enabled/default && \
	# icinga
	sed -i 's/^check_external_commands.*$/check_external_commands=1/' /etc/icinga/icinga.cfg && \
	touch /var/cache/icinga/objects.cache && chown nagios:www-data /var/cache/icinga/objects.cache && chmod 766 /var/cache/icinga/objects.cache && \
	find /etc/icinga/objects/*.cfg | grep -Ev "contacts|timeperiods" | xargs rm && \
	# include our custom smokeping config
	echo "@include /etc/smokeping/config.d/Nagios" >> /etc/smokeping/config && \
	# fix smokeping SSH probe code
	sed -i 's/^.*SERVER_SOFTWARE.*$/if (0) {/' /usr/share/perl5/Smokeping/probes/SSH.pm && \
	# munin
	mkdir -p /var/run/munin && chown munin:root /var/run/munin && \
	sed -i '/^#graph_strategy/a graph_strategy cgi' /etc/munin/munin.conf && \
	sed -i 's/^background/# backround/;s/^setsid 1/setsid 0/' /etc/munin/munin-node.conf && \
	# munin-node bug: Can't connect to TCP port 4949 on :: [Invalid argument]
	sed -i 's/^host \*/host 0.0.0.0/' /etc/munin/munin-node.conf && \
	# fontconfig cache permission fix
	chmod -R 777 /var/cache/fontconfig && \
	# Clean apt cache
	apt-get clean && \
	rm -rf /var/lib/apt/lists/* && \
	# Clean doc and manpages
	rm -rf /usr/share/doc /usr/share/man && \
	# Clean message translations, no locale is generated in the image
	find /usr/share/locale -mindepth 1 -maxdepth 1 -type d -exec rm -rf {} + && \
	# Clean raw timezone sources of the prometheus web console dependency, only the bundled .js files are used
	rm -rf /usr/share/javascript/moment-timezone/data && \
	# Clean the bundled plugin copy made by the grafana postinst, grafana loads them from its homepath
	rm -rf /var/lib/grafana/plugins-bundled && \
	# Clean unused grafana datasources, only prometheus is provisioned (keep in sync with disable_plugins in grafana.ini)
	for plugin in cloudwatch elasticsearch grafana-azure-monitor-datasource grafana-postgresql-datasource grafana-pyroscope-datasource influxdb jaeger loki mssql mysql opentsdb stackdriver tempo zipkin; do \
		rm -rf "/usr/share/grafana/data/plugins-bundled/${plugin}" || exit 1; \
	done && \
	# Clean grafana docs and source maps, but keep the maps of the plugins: they are listed in the signed plugin manifests
	rm -rf /usr/share/grafana/docs && \
	find /usr/share/grafana/public -type f -name '*.map' -delete && \
	# Remove debug info from the grafana binary
	strip /usr/share/grafana/bin/grafana && \
	# COPY content / fix, see: https://github.com/docker/buildx/issues/150
	rm -rf /etc/service

# Icinga Web 2 module downloaded by run.sh if ICINGA2_STATUSMAP_ENABLED is set. Do not add it to the image: it is
# GPLv2 only, while Icinga Web 2 is GPLv3. The version is a commit hash or a tag.
ENV ICINGAWEB2_STATUSMAP_URL=https://github.com/neszt/icingaweb2-module-statusmap-classic.git
ENV ICINGAWEB2_STATUSMAP_VERSION=535e32baf245b4f39df91c0745348a34a3d55f75

COPY content /

CMD ["/run.sh"]

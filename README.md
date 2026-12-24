# Icinga NMS

This is Icinga dockerized with smokeping, munin, Prometheus, and Grafana. All configuration is controlled by a single (nag.xml) file.

## FEATURES

 * notepad like web editor for configuration with xml syntax highlighting
 * nag.xml -> generate all configuration automatically (icinga, icinga2, smokeping, munin, Prometheus, Grafana)
 * many icinga plugins already added
 * custom smokeping config allowed
 * custom icinga plugins allowed
 * mattermost notification
 * sms notification

## INSTALL
```bash
$ git clone https://github.com/neszt/icinga-nms-docker.git
```

### docker-compose

Docker Compose 1.28.0 or newer is required, even if Icinga 2 is disabled. The `docker-compose` package of Debian 11 (1.25.0) is too old, it fails with `Unsupported config option ... 'profiles'`.

```bash
$ cd deploy/docker-compose
$ mkdir data
$ cp -va ../../content/usr/local/config.sample data/config
$ cp .env.sample .env
# edit .env and data/config/* files correctly
$ ./start.sh
```

The Compose file supplies defaults when variables are omitted: image `latest`,
host port `9990`, `ICINGA_FORCE_PING4=0`, the sample NMS URLs, `TIMEZONE=UTC`,
enabled Prometheus/Grafana services, exporter port `9100`, and Prometheus
retention `30d`. Git configuration synchronization and SMS notifications are
disabled when their values are empty. Set the corresponding values in `.env`
when using those features.

### Available Multi-Arch Images

The images are built for 64-bit systems only: `linux/amd64` and `linux/arm64`.

[CI/CD](https://github.com/neszt/icinga-nms-docker/actions) will automatically build, test and push new images to container registries. Currently, the following registries are supported:

- [DockerHub](https://hub.docker.com/r/neszt/icinga-nms-docker)
- [GitHub Container Registry](https://github.com/users/neszt/packages/container/package/icinga-nms-docker)

## HOWTO USE

### Modify network hosts, services, topolgy
* just edit nag.xml (on server side or at NMS\_URL)
* hosts with an IP address in nag.xml are also added to the container's /etc/hosts

### Commands

The Debian packages of the image install a lot of commands in `/etc/nagios-plugins/config/`, for example `check_ssh` or `check_http`. The commands of this repository have the `nms_` prefix and are in the `nms_*.cfg` files of the same directory, so they can not conflict with the packaged ones. Icinga 1 does not start if a command name is defined twice, so use another prefix for the commands in `icinga_plugins_config/`.

The commands of this repository had no prefix earlier. The old names in `nag.xml` are renamed automatically when the configuration is generated, for example at container start, and the original file is kept as `nag.xml.before-nms-prefix`. This is temporary and will be removed. The files in `icinga.conf.d/` and `icinga_plugins_config/` are not modified, but the old names in them are written to the container log. `snmp_users` and the other packaged commands keep their names. The `_custom` postfix was removed: `check_snmp_uptime_custom` is now `nms_check_snmp_uptime`.

### SSH check with key-only login

`nms_check_ssh_only_key` runs `check_ssh`, and is also `CRITICAL` if the server offers password login (`password` or `keyboard-interactive`). Use it instead of `check_ssh`, or `nms_check_ssh_only_key_port!2222` instead of `check_ssh_port!2222`:

```xml
<service name="ssh" command="nms_check_ssh_only_key" desc="ssh service" unknown="no"/>
```

No password or key is sent, the server is only asked for the accepted login methods of the `root` user. The state is `UNKNOWN` if they cannot be read. The user can be changed with the `-u` option of `check_ssh_only_key.pl` in a custom command.

MikroTik RouterOS older than 7.23 offers password login even if it is disabled, so use `check_ssh` for these devices.

### Prometheus and Grafana

Add a service named `prometheus`, `node_exporter`, or `exporter` to a host or host template. The first numeric argument in its command is used as the exporter port; without one, port `9100` is used.

```xml
<service name="node_exporter" command="nms_check_prometheus!9100" unknown="no"/>
```

The container runs a local Prometheus instance, scrapes the matching `/metrics` endpoints every 15 seconds, and provisions one Grafana Prometheus datasource and two dashboards for every matching host. It also provisions a generated `Node Exporter Full - Fleet` dashboard that repeats the original panels for all selected instances and uses a shared Prometheus datasource. The per-host dashboards are organized into the `NMSv1` and `NMS - Node Exporter Full` Grafana folders; the Fleet dashboard is in `NMS - Node Exporter Fleet`. The existing dashboard is named `NMSv1`; the [Node Exporter Full](https://grafana.com/grafana/dashboards/1860-node-exporter-full/) dashboard is also available and is used as the default Grafana home dashboard. Generated dashboard UIDs use a 24-character host hash and must remain within Grafana's 40-character UID limit; the generator validates this automatically. The default retention is 30 days and can be changed with `PROMETHEUS_RETENTION_TIME` using Prometheus duration units such as `30d` or `1y`. The dashboards are downloaded during the image build from [Grafana dashboard 24467](https://grafana.com/api/dashboards/24467/revisions/1/download) and [Grafana dashboard 1860](https://grafana.com/api/dashboards/1860/revisions/46/download).

The optional service attribute `active` defaults to `yes` and can be omitted; configuration reformatting does not add `active="yes"` back to the XML. In the generated Icinga configuration, `active="no"` keeps the service definition but disables its active checks (`active_checks_enabled 0`); it does not remove the service, so passive checks and notifications remain possible. The `active` attribute is currently used only by the Icinga generator: Munin and SmokePing generation is based on service names/commands, while Prometheus and Grafana generation detects exporter services, so `active="no"` does not suppress those generated targets.

The optional service attributes `warnings` and `unknown` work the same way: both default to `yes`, and configuration reformatting removes the `yes` values from the XML. `warnings="no"` and `unknown="no"` disable the notifications of the `WARNING` and `UNKNOWN` states of the service.

Prometheus and Grafana can be enabled independently with `PROMETHEUS_ENABLED` and `GRAFANA_ENABLED`. Both default to `yes`; set either value to `no` or leave it empty to remove that service from runit at container startup.

When a service is disabled, its web endpoints redirect to an internal service-disabled page instead of returning a backend error. The internal nginx uses relative redirects, so reverse proxies preserve the externally visible protocol, hostname, and port.

Grafana is available at `${NMS_URL}/grafana/`. The internal Grafana upstream remains HTTP; the externally visible protocol and hostname are derived from `NMS_URL`, so an HTTPS `NMS_URL` must be used together with the TLS-terminating nginx proxy. nginx protects Grafana with the existing `htpasswd.users` Basic Auth file and forwards the authenticated username to Grafana's auth proxy. Grafana creates that user automatically with the Viewer role.

To keep the image small, the bundled Grafana datasource plugins other than Prometheus (Loki, InfluxDB, MySQL, PostgreSQL, Elasticsearch, CloudWatch, etc.) are removed during the build and disabled in `content/etc/grafana/grafana.ini`. To use one of them, remove its ID from both the cleanup list in the `Dockerfile` and `disable_plugins` in `grafana.ini`, then rebuild the image.

Prometheus is available for authenticated manual queries at `${NMS_URL}/prometheus/`, for example `${NMS_URL}/prometheus/api/v1/query?query=up`. The endpoint is proxied to the local Prometheus listener and is protected by the same Basic Auth file.

### Icinga 2 (in parallel with Icinga 1)

Icinga 2 can run next to Icinga 1, so it can be tried in a production deployment while Icinga 1 keeps working as before. It is disabled by default:

```bash
ICINGA2_ENABLED=yes          # run Icinga 2 too, default: no
ICINGA_ALERT_SOURCE=icinga1  # which version sends the alerts: icinga1, icinga2 or none, default: icinga1
```

Apply the changes with `./start.sh`. The backend containers are started only if `.env` contains the `COMPOSE_PROFILES` line of `.env.sample`, so add it to an already existing `.env`.

To switch Icinga 2 off, run `docker compose down` before setting `ICINGA2_ENABLED=no`. Otherwise Compose does not stop the backend containers, they keep running unused.

| Component | Where it runs |
| --- | --- |
| Icinga 2 daemon | in the NMS container as a runit service, so it uses the same plugins, SSH keys and `/etc/hosts` as Icinga 1 |
| Icinga Web 2 | in the NMS container, served by the same nginx and php-fpm as the other web interfaces |
| Icinga DB, PostgreSQL, Redis | in separate containers from the official images, without published ports |

Icinga Web 2 is available at `${NMS_URL}/icinga2/` and in the menu as `Icinga2`. It uses the same `htpasswd.users` file, there is no second login. The members of the `a_icingaadmin` alertgroup are administrators, the other users can see only the hosts where they are contacts.

The Icinga 2 configuration is generated from `nag.xml` together with the others. The commands and the time periods are converted from the Icinga 1 files, including the ones in `icinga_plugins_config/` and `icinga.conf.d/`; other object types in `icinga.conf.d/` are skipped with a warning. Native Icinga 2 configuration can be added to `icinga2.conf.d/*.conf`. The new configuration is validated before it is used: if it is invalid, the errors are written to the container log and Icinga 2 keeps running with the previous one.

Things to know:

* Both versions execute every check, so the monitored hosts get twice as many checks.
* Only the version selected by `ICINGA_ALERT_SOURCE` sends alerts. With `none` neither of them does, which is useful in test environments; it works without Icinga 2 too. If it is `icinga2` but Icinga 2 is disabled, Icinga 1 sends the alerts and a warning is logged. An invalid value stops the container startup.
* If somebody enables the notifications of Icinga 1 on its web interface (Process Info), it sends alerts until the next container start, regardless of `ICINGA_ALERT_SOURCE`. Icinga 2 can not be enabled this way.
* Acknowledgements, downtimes and comments are not synchronized between the two versions. Set them again before switching the alert source, because after switching to Icinga 2 it sends alerts for the already existing, unacknowledged problems too.
* The hosts and services can not be edited on the Icinga Web 2 interface, only in `nag.xml`. Acknowledgements, downtimes, comments and the switched off notifications or checks are stored by Icinga 2 in `data/var/lib/icinga2`, so they are kept when the configuration is generated again or the container is recreated.
* The other Icinga 2 data is stored in `data/etc/icingaweb2`, `data/var/lib/postgresql` and `data/var/lib/icinga2-redis`.

#### Status Map

The Status Map of Icinga 1 is available for Icinga 2 too, as the [icingaweb2-module-statusmap-classic](https://github.com/neszt/icingaweb2-module-statusmap-classic) module of Icinga Web 2. It is disabled by default:

```bash
ICINGA2_STATUSMAP_ENABLED=yes  # download and enable the Status Map module, default: no
```

The module is not part of the image, because it is licensed under the GPLv2 only, while Icinga Web 2 is licensed under the GPLv3. If it is enabled, the container downloads it from GitHub when it starts for the first time, and again after it is recreated (for example by `./start.sh`). The version is pinned in the `Dockerfile`. If the download fails, a warning is logged and the container starts without the module; the download is tried again at the next start.

The map is in the `Overview` / `Status Map` menu item of Icinga Web 2. The parents of the hosts come from the nested `<host>` elements of `nag.xml`. The optional settings are described in the README of the module, the path of its configuration file on the host is `data/etc/icingaweb2/modules/statusmap/config.ini`.

### SmokePing rawlog

Set `SMOKEPING_RAWLOG` to a non-empty value to enable daily raw measurement logs for the SmokePing targets generated from `nag.xml`. The default is disabled when the variable is omitted or empty.

SmokePing writes one tab-separated `.csv` file per target and day next to its RRD data under `/var/lib/smokeping`, for example `target.2026-12-03.csv`. The existing `./data/var/lib/smokeping` volume preserves these files.

When rawlog is enabled, the container also runs a local Prometheus exporter and adds it to the generated Prometheus configuration. Grafana provisions a `SmokePing` dashboard in its own folder. The dashboard reads the sorted `ping1..pingN` values and displays the SmokePing-style nested smoke bands, median RTT, packet loss, and RTT statistics. Select a target in the dashboard variable; the target label is the relative rawlog path without the date suffix, for example `Nagios/ugyfel-bix-winext-hu`.

On the first startup after enabling rawlog, existing CSV history is converted to OpenMetrics and backfilled into the Prometheus TSDB with `promtool`. The OpenMetrics backfill timestamps are written in seconds as required by the format. The most recent three hours are left to the live exporter so the backfill does not overlap Prometheus's active head. A versioned marker is stored in the Prometheus volume so the same history is not imported again on later restarts. New rows are then collected by the live exporter. If the backfill command fails, the error is logged and the container continues with live collection; the import is retried on the next startup.

If a deployment used an earlier rawlog image, its Prometheus volume can contain invalid backfill blocks with millisecond timestamps. Stop the container, move `./data/var/lib/prometheus` to a backup, create a new empty directory, and start the container again; the SmokePing CSV volume is independent and is preserved. The corrected importer will rebuild the older history and leave the latest three hours for live scraping.

### Container logging

Every line in the container log starts with the name of the component that wrote it, so the output of a single component can be filtered:

```bash
docker compose logs -f icinga-nms | grep '\[grafana\]'
```

| Prefix | Source |
| --- | --- |
| `[init]` | container startup (`run.sh`, including the configuration generation) and shutdown |
| `[cron]`, `[fcgi-smokeping]`, `[fcgiwrap]`, `[grafana]`, `[icinga]`, `[icinga2]`, `[munin-node]`, `[nginx]`, `[php-fpm]`, `[prometheus]`, `[smokeping]`, `[smokeping-rawlog-exporter]` | the runit service with the same name, including its stop message |
| `[icingaweb2-db-init]` | creation of the Icinga Web 2 database at startup |
| `[smokeping-rawlog-importer]` | the SmokePing rawlog history import at startup |
| `[autopull]` | the scheduled git autopull job |
| `[runit]` | the runit supervisor itself (`runsvdir`, `runsv`), for example when a service cannot be started |

Every runit service has a `log/run` script that adds the prefix, and its `run` script redirects stderr into the same log pipe, so the service messages appear on Docker stdout. When adding a new runit service, add a matching `log/run` script and `exec 2>&1` to its `run` script. The `log/run` script must be executable, otherwise nothing reads the log pipe and the service blocks once the pipe is full.

### SmokePing logging

SmokePing output is written to Docker stdout with the `[smokeping]` prefix, so it can be filtered from the container log:

```bash
docker compose logs -f icinga-nms | grep '\[smokeping\]'
```

The internal SmokePing log is deliberately sent through stderr (`--logfile=/dev/stderr`) because SmokePing uses stdout between probe processes for measurement data. The `exec 2>&1` in its `run` script does not change this: it only joins the two streams of the main process, while the probe processes have their own stdout pipe.

`SMOKEPING_DEBUG` controls SmokePing's `--debug-daemon` mode. It accepts `yes`/`no`, `true`/`false`, `1`/`0`, and `on`/`off`; it defaults to `yes` to preserve the existing logging level. The interpreted values are printed during container startup. Debug mode includes probe commands, returned measurements, and the complete RRD update arguments. Set it to `no` when the normal error log is sufficient.

The built-in SipSak probe leaves `params` empty. The Debian Bookworm SipSak build uses the local IP in the SIP `Via` header by default; adding `--numeric` switches it to FQDN mode and requires a dotted, resolvable container hostname.

### Account
* htpasswd.users

Default account: admin / admin

#### Add user
```bash
htpasswd -m htpasswd.users [username]
```

#### Delete user
```bash
htpasswd -D htpasswd.users [username]
```

### SPECIAL CHECKS
* [TASMOTA power](https://github.com/arendst/Tasmota)
* [THERMO sensor](https://github.com/rkojedzinszky/thermo-center)

### SPECIAL TYPES
* TASMOTA: Munin graph

### SPECIAL SERVICES
* MUNIN -> Munin graph
* HTTP -> Smokeping graph
* HTTPS -> Smokeping graph
* DNS -> Smokeping graph
* SSH -> Smokeping graph

### Custom config
* hosts
* htpasswd.users
* icinga.conf.d/
* icinga2.conf.d/
* icinga\_plugins/
* icinga\_plugins\_config/
* smokeping.conf.d/
* ssh/
* ssl.certs.conf.d/
* pgpass

### Example using custom config

## Patches of third party files

Local fixes of files that are not maintained in this repository (for example plugins installed from Debian packages) are stored as patches in `content/usr/local/patches/*.patch`. `run.sh` applies them at every container start, before the services are started. To add a new one, only the patch file is needed:

* The target is taken from the paths in the patch, which are relative to the root directory: `--- a/usr/lib/nagios/plugins/check_uptime`, `+++ b/usr/lib/nagios/plugins/check_uptime`.
* Use one patch per target file, otherwise an already applied patch may not be recognized after a container restart.
* If a patch does not match the installed version of the file, nothing is changed by it, an error is logged and the container starts with the original file.
* The start and the result of every patch and a summary are written to the container log with the `[init]` prefix.

## Third party software
* [Ace syntax highlight](https://github.com/ajaxorg/ace)

## FAQ

### Why not separate docker?

On config change need to trigger services to restart.

### I dont like your built-in smokeping config ..

Just override with your own.

### I got "It appears as though you do not have permission ..." error message

Just add your user to a\_icingaadmin alertgroup.

## TODO
* online demo
* screenshots
* remove icinga1 after the transition to icinga2
* upgrade to munin3
* host config backup

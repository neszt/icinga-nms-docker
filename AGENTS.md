# Agent Instructions

- Git is available through `wsl.exe`.
- Docker images can be built in the WSL environment.
- Running containers can be checked in the WSL environment.
- Files must use Unix line endings (`LF`).
- All code and comments must be written in English.
- Only 64-bit systems are supported: `linux/amd64` and `linux/arm64`. Do not add support or workarounds for 32-bit platforms such as `linux/arm/v7`.
- At the end of every development task, commit only after the maintainer has reviewed the diff and approved it.
- Never push or create tags: `git push` and `git tag` are done by the maintainer only.

## Starting a pristine test instance

Use this to test a change on a clean instance with the sample configuration. Run the commands in a WSL bash shell, starting from the repository root. From PowerShell, put them in a script file: double quotes are lost in `wsl.exe -e bash -lc '...'`.

The instance lives outside the repository, because the container writes root-owned data and a rewritten `nag.xml` next to the Compose file.

1. Build the image from the working tree:

   ```bash
   docker build -t neszt/icinga-nms-docker:agent-test .
   ```

2. Create the instance directory from the sample configuration. `nag.xml.sample` must be copied to `nag.xml`, the container does not do it:

   ```bash
   TEST_DIR="$HOME/icinga-nms-agent-test"
   mkdir -p "$TEST_DIR/data"
   cp -r content/usr/local/config.sample "$TEST_DIR/data/config"
   cp "$TEST_DIR/data/config/nag.xml.sample" "$TEST_DIR/data/config/nag.xml"
   cp deploy/docker-compose/docker-compose.yml "$TEST_DIR/"
   cat > "$TEST_DIR/.env" <<'EOF'
   COMPOSE_PROJECT_NAME=icinga-nms-agent-test
   VERSION=agent-test
   NMS_PORT=9990
   NMS_URL=http://localhost:9990
   ICINGA_EXTINFO=http://localhost:9990/cgi-bin/icinga/extinfo.cgi
   SMOKEPING_URL=http://localhost:9990/smokeping/
   MUNIN_URL=http://localhost:9990/munin/
   EOF
   ```

   If port `9990` is in use, change it in every line of `.env`.

3. Start it and wait until the web interface answers:

   ```bash
   cd "$TEST_DIR"
   docker compose up -d
   timeout 120 sh -c 'until curl -sf -o /dev/null -u admin:admin http://localhost:9990/grafana/api/health; do sleep 2; done'
   ```

4. Check it. The Icinga verification must report `Total Errors: 0`, every service must be in the `run` state, and the last command must print `200`:

   ```bash
   docker compose exec -T icinga-nms icinga -v /etc/icinga/icinga.cfg | grep -E 'Error|Warning|Total'
   docker compose exec -T icinga-nms sh -c 'sv status /etc/service/*'
   docker compose logs --no-log-prefix | grep '\[icinga\]'
   curl -s -o /dev/null -w '%{http_code}\n' -u admin:admin 'http://localhost:9990/cgi-bin/icinga/status.cgi?host=all'
   ```

5. If the change affects Icinga 2, test it too, see [Testing with Icinga 2](#testing-with-icinga-2).

6. Remove it. The data is owned by root, so it is deleted from a container:

   ```bash
   docker compose down
   docker run --rm -v "$TEST_DIR:/instance" --entrypoint rm neszt/icinga-nms-docker:agent-test -rf /instance/data
   cd && rm -r "$TEST_DIR"
   ```

Notes:

- The web interface is at `http://localhost:9990`. The sample `htpasswd.users` defines the `admin` / `admin` account, which can be used for testing without asking.
- The sample host is the container itself, so `CRITICAL` or `UNKNOWN` check results are expected for services that do not run in it (`ssh`, `ntp`, `node_exporter`).
- Repeat steps 1 and 3 after changing the image content. After editing only `data/config/nag.xml`, run `docker compose exec -T icinga-nms gen_config.sh`.
- Email notifications use the local `exim4` of the image, which delivers only to local mailboxes. Use `root@localhost` as the `epager` address to test them; the mails arrive in `/var/mail/mail` in the container. To empty the mailbox, delete the file. Do not truncate it: if root creates the file, `exim4` refuses to deliver to it.

### Testing with Icinga 2

Icinga 2 is disabled by default, so steps 1-4 test only Icinga 1. Continue with the same instance:

1. Enable Icinga 2 and start the instance again. `COMPOSE_PROFILES` starts the backend containers (PostgreSQL, Redis, Icinga DB):

   ```bash
   cat >> .env <<'EOF'
   ICINGA2_ENABLED=yes
   COMPOSE_PROFILES=icinga2-yes
   ICINGA_ALERT_SOURCE=icinga1
   EOF
   docker compose up -d
   timeout 180 sh -c 'until curl -sf -u admin:admin "http://localhost:9990/icinga2/icingadb/hosts?format=json" | grep -q localhost; do sleep 2; done'
   ```

2. Check it. The validation must end with `Finished validating the configuration file(s).`, four containers must be running, and the last command must list the services of the sample host (state `99` means that the first check has not run yet):

   ```bash
   docker compose exec -T icinga-nms icinga2 daemon -C | grep -E 'critical|warning|Finished'
   docker compose ps
   docker compose logs --no-log-prefix | grep -E '\[(icinga2|icingaweb2-db-init)\]|Alert source'
   curl -s -u admin:admin 'http://localhost:9990/icinga2/icingadb/services?format=json' | python3 -c 'import json, sys; [print(s["name"], s["state"]["soft_state"]) for s in json.load(sys.stdin)]'
   ```

3. Repeat the checks of step 4 above, Icinga 1 must work as before.

Notes:

- Icinga Web 2 is at `http://localhost:9990/icinga2/`, with the same `admin` / `admin` account.
- The generated configuration is `/etc/icinga2/nms/objects.conf` in the container.
- To test the alerts of Icinga 2, set `ICINGA_ALERT_SOURCE=icinga2` in `.env` and run `docker compose up -d`. Only the selected version may send alerts, and neither of them with `none`.
- A check result can be sent to Icinga 2 without waiting for the next check. A problem is reported after `retries` consecutive bad results:

  ```bash
  docker compose exec -T icinga-nms sh -c 'curl -sk -u "icingaweb2:$(cat /var/lib/icinga2/nms-api-password)" -H "Accept: application/json" -X POST https://localhost:5665/v1/actions/process-check-result -d "{\"type\":\"Service\",\"service\":\"localhost!munin\",\"exit_status\":2,\"plugin_output\":\"test\"}"'
  ```

- After a few quick state changes the service is flapping and no alert is sent, this is not an error. Switch off the flap detection of the service on the web interface before such tests.

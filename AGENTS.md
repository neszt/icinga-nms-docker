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

5. Remove it. The data is owned by root, so it is deleted from a container:

   ```bash
   docker compose down
   docker run --rm -v "$TEST_DIR:/instance" --entrypoint rm neszt/icinga-nms-docker:agent-test -rf /instance/data
   cd && rm -r "$TEST_DIR"
   ```

Notes:

- The web interface is at `http://localhost:9990`. The sample `htpasswd.users` defines the `admin` / `admin` account, which can be used for testing without asking.
- The sample host is the container itself, so `CRITICAL` or `UNKNOWN` check results are expected for services that do not run in it (`ssh`, `ntp`, `node_exporter`).
- Repeat steps 1 and 3 after changing the image content. After editing only `data/config/nag.xml`, run `docker compose exec -T icinga-nms gen_config.sh`.
- Email notifications use the local `exim4` of the image, which delivers only to local mailboxes. Use `root@localhost` as the `epager` address to test them; the mails arrive in `/var/mail/mail` in the container.

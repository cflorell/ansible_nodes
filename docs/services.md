# Services and design notes

Behavior, limits, and non-obvious decisions for deployed services. Procedures
are in [operations.md](operations.md).

## Host group exceptions

`osmc` holds the OSMC (Vero V) Kodi appliance, excluded from `base`
(`hosts: all:!osmc`) and cleanup because base manages `/etc/apt/sources.list`,
which carries the OSMC repository on that host.

`atomic` marks image-based (ostree) systems such as Bazzite. Members stay in
their normal group; `post_tasks.yml` skips them (`hosts: all:!atomic`).

## LLM services (llm node)

The `llm` LXC on proxmox2 runs Open
WebUI, SearXNG, Hermes Agent, and Hindsight (`--tags node-llm`). Model providers
and defaults for Open WebUI and Hermes are configured in each service GUI and
are not Ansible-managed. Hermes uses its dashboard or CLI; Open WebUI uses its
admin settings. The services use OpenCode Go instead of a local llama.cpp
server, so they do not depend on `christoffer-desktop`.

Hindsight provides shared long-term memory on port 8888 (API and MCP) and 9999
(control plane). API and MCP endpoints use the built-in API-key tenant
extension; the control plane has its own access key and uses the API key
upstream.

One Hermes container serves two ports:

- API on 8642: requires `API_SERVER_ENABLED`, `API_SERVER_KEY`, and
  `API_SERVER_HOST=0.0.0.0`. Without the last, it binds loopback inside the
  container and the published port is unreachable.
- Dashboard on 9119: starts with `HERMES_DASHBOARD=1`. It refuses non-loopback
  binds until an auth provider is registered, so `HERMES_DASHBOARD_BASIC_AUTH_*`
  makes it reachable on the LAN.

Data persists under `/opt/data` via `HERMES_HOME` (config, memory, skills,
database).

## Podcast services (podcast node)

The `podcast` LXC on proxmox2 runs MinusPod and rpodder (`--tags node-podcast`).
Both services are LAN-only: Android clients sync and download episodes while on
the LAN and play the downloaded files offline.

- MinusPod (`ttlequals0/minuspod:cpu`) removes ads, stores the rewritten feeds
  and serves the processed audio on port 8090. `BASE_URL` is set to the node's
  LAN address so generated feed URLs stay on the LAN.
- rpodder (`ghcr.io/thekoma/rpodder`) stores subscriptions and episode progress
  on port 3005. `RPODDER_ALLOW_PRIVATE_FEEDS=true` is required because it fetches
  the LAN-only MinusPod feeds. Audio analysis is disabled because MinusPod
  handles ad removal.

Provider keys, models, the master passphrase and the gPodder sync target are
configured in the MinusPod web UI. Create the rpodder admin user after the first
deploy:

```bash
docker compose exec rpodder rpodder user create <username> <password> --admin
```

Data persists under `/root/minuspod/data` and `/root/rpodder/data`, with
MinusPod's per-podcast feeds and episode audio bound from Storage3's `podcast`
directory to `/app/data/podcasts` inside MinusPod. The podcast LXC is an NFS
client, so its IP must be listed in `nfs_server_export_clients` in
`secrets.sops.yaml` and proxmox1's NFS exports re-exported before the first
deploy.

## Frigate NVR (frigate node)

The `frigate` LXC on proxmox1 runs Frigate (`--tags node-frigate`) and serves
the authenticated web UI and API on HTTPS port 8971. Detection uses the Intel
HD Graphics 530 through OpenVINO, with VAAPI for video decode. Terraform passes
`/dev/dri/card1` and `/dev/dri/renderD128` into the LXC.

The Reolink cameras are declared in `host_vars/frigate`. The embedded go2rtc
restreams each camera: the main stream records and the substream is used for
detection. Camera credentials and `frigate_jwt_secret` live in
`secrets.sops.yaml`. The node task refuses to deploy while the placeholder
`192.0.2.x` camera addresses remain, so replace the names, addresses and RTSP
paths before the first deployment.

Recordings and clips live under `/mnt/Storage5/frigate` on proxmox1, the disk dedicated to Frigate, mounted as
`/media/frigate`; the LXC root disk holds only configuration and the SQLite
database. Default retention is 3 days continuous, 7 days motion, 30 days
alerts, and 14 days detections. Recordings are excluded from Backrest.

Motion and object filter masks are drawn in the Frigate UI under Settings >
Camera configuration > Masks / Zones, then copied into per-camera
`motion_masks` or `object_masks` lists in `host_vars/frigate`. The UI writes
the config file directly, which the next Ansible run overwrites, so the
host_vars copy is the source of truth. Use zones with `required_zones` to
limit alerts to an area rather than masking large parts of the frame.

The UI is LAN-only behind Caddy at `frigate.<domain>` (`lan_only: true`,
`insecure_skip_verify: true`).

## 3D printing services (3dprint node)

The `3dprint` LXC on proxmox1 runs Manyfold (`--tags node-3dprint`).
It mounts the NFS shares (`nfs_client: true`) and keeps the STL library on
`/mnt/Storage3/3dprint` (created by `nodes/3dprint.yml`):

- Manyfold (`ghcr.io/manyfold3d/manyfold`) with PostgreSQL and Redis: scans
  `/libraries` (the Storage3/3dprint directory) and serves HTTP on 3214
  with an unauthenticated `/health` endpoint. Add `/libraries` as a library in
  the Manyfold admin UI after first start; plugins persist in
  `./manyfold/plugins`.

Set `manyfold_secret_key_base` and `manyfold_db_password` in
`secrets.sops.yaml` before the first deploy. `3dprint` is also an NFS client, so
its IP must be listed in `nfs_server_export_clients` in `secrets.sops.yaml` and
proxmox1's exports re-exported (`--limit proxmox1 --tags nfs-server`) before the
first run.

## Central backups (Backrest)

The `docker` host runs [Backrest](https://garethgeorge.github.io/backrest/) on
LAN port 9898. Configuration is declarative through `BACKREST_EXTERNAL_CONFIG`,
generated in `roles/docker_host/templates/docker/backrest/`.

Restic targets are one per Proxmox1 storage disk, plus SFTP targets on Proxmox2
and Proxmox3 (`/var/backups/restic`). Set `backrest_restic_password` in
`secrets.sops.yaml`; every repository uses it, so keep a copy outside the
homelab. Backrest's SSH key at `/root/backrest/ssh/id_ed25519` is authorized on
`secrets`, `llm`, `media2`, `proxmox2`, and `proxmox3` by the `node-docker`
tasks.

The `hindsight` plan runs `pg_dump` on `llm` at 02:30, stages it inside Backrest,
and copies snapshots to every configured repository like the Vaultwarden plan.
The `paperless` plan runs at 01:00, stops the Paperless webserver on `media2`
briefly, takes a PostgreSQL dump plus a copy of `paperless/data` and
`paperless/media`, and restarts the webserver.
## Monitoring and service registry

Gatus endpoints, Homepage tiles, Homelable canvases, whats-up-docker watchers,
and Prometheus node_exporter targets are generated from per-host declarations.

- `services:` in `playbooks/host_vars/<host>` has one entry per compose
  container (schema in `playbooks/host_vars/docker`). Entries appear on the
  status page, dashboard, and network map.
- `docker: true` adds the host's docker-socket-proxy to whats-up-docker and
  creates a Gatus TCP check.
- `node_exporter: true` installs node_exporter and adds Prometheus targets.

Ansible cannot reach hosts outside `--limit`, so limited runs must include
`docker` to update the hub and `prometheus-grafana` when scrape targets change.

### Proxmox LVM thin pools and fstrim

The `proxmox` role (hosts with `proxmox: true`) exports thin pool data and
metadata usage from `lvs` to `/var/lib/node_exporter/lvm-thin.prom`.
`LVMThinPool*` rules in `alert.rules.yml` warn above 85% data or 80% metadata
and fire critical above 95%, because a full thin pool pauses every guest using
it with `IO-error`.

`proxmox-fstrim.timer` runs weekly on Proxmox hosts. Containers are trimmed
with `pct fstrim`. VMs are trimmed through the QEMU guest agent, which only
works with virtio-scsi or virtio-blk disks and `discard=on`; QEMU SATA/IDE
controllers do not pass ATA TRIM. The role also enables `fstrim.timer`.

Deploy both with `--tags proxmox`, or only guest trim with:

```bash
ansible-playbook playbooks/playbook.yml --limit server --tags proxmox-fstrim
```

## Kubernetes

The `kubernetes` role applies kubeadm/containerd setup, initializes the
control plane on `kubernetes_control`, joins `kubernetes_workers`, and applies
flannel CNI. The `kubernetes-flux` tag bootstraps Flux against `k8s_gitops`,
which reconciles the infrastructure and application workloads. The
`kubernetes-runner` tag deploys the Kubernetes-executor GitLab runner; see
[operations.md](operations.md#runners).

## PKI / TLS monitoring and headers

Proxmox hosts use native ACME through
`roles/docker_host/tasks/config/proxmox_acme.yml`: a `default` ACME account, a
Porkbun DNS plugin, certificate domain `<host>.<porkbun_domain>` (override
with `proxmox_acme_domain`), and one initial order. Proxmox renews on
`pve-daily-update`. Only Porkbun credentials and `proxmox_acme_email` (used
when registering an account) are needed.

Terraform verifies Proxmox certificates only when
`<host>.<porkbun_domain>` resolves to each host's LAN IP. OPNsense Unbound
host overrides provide this and let the in-cluster CI runner resolve the
names. The `insecure = false` flip and FQDN endpoints live in `terraform_nodes`
(`providers.tf` and `terraform.tfvars`).

Certificate health monitoring:

- Gatus asserts `[CERTIFICATE_EXPIRATION] > 336h` (14 days) on Proxmox `:8006`
  endpoints and Caddy. Set `cert_expiry: true` on a service registry entry for
  other HTTPS endpoints.
- Prometheus `CertRenewal` in
  `roles/docker_host/files/prometheus-grafana/alert.rules.yml` fires when
  `pve-daily-update.service` fails, roughly 30 days before expiry.

## Authentik cookie design

`AUTHENTIK_COOKIE_DOMAIN` is deliberately unset. A session cookie scoped to
the apex domain makes Authentik unreachable by LAN IP because browsers discard
domain-scoped cookies for a bare IP address. Direct IP access remains the
escape hatch when Caddy or DNS fails. Proxy providers use forward auth in
single mode, where each protected host carries its own outpost cookie.

## WAN access logging

Every request to a `*.<porkbun_domain>` site is logged and analyzed:

1. Caddy writes one JSON line per request to `caddy/logs/access.log` on
   `docker` through `(access_log)` in `Caddyfile.j2` (50 MiB rotation, 10 files
   kept).
2. Vector tails that file, flattens request fields, enriches with MaxMind
   GeoLite2 city/ASN lookups, and pushes to Loki as `job="caddy_access"`.
3. geoipupdate refreshes GeoLite2 databases in the shared `geoip-db` volume
   every 72 hours; Vector picks up a refreshed database on restart. Requires
   `maxmind_account_id` and `maxmind_license_key` in secrets.
4. Grafana provisions the "Caddy access logs" dashboard (hits per site, top
   client IPs with country/network owner, geomap, status codes, latency, user
   agents) and two alert rules (high error rate, single-IP request flood)
   routed through Alertmanager to Signal/Telegram.

The Loki datasource and alert rules are provisioned as code with a stable
`loki` uid in `grafana/datasources.yml.j2` and
`grafana/caddy-alerts.yml.j2`. A manually added Loki datasource duplicates the
provisioned one and can be deleted. Thresholds live in `caddy-alerts.yml.j2`.

## CrowdSec at the proxy

The OPNsense plugin only sees traffic at the firewall. The `docker` host runs
CrowdSec at the HTTP layer:

- `crowdsec` container: engine and Local API. Tails Caddy's access log through
  `crowdsec/config/acquis.yaml` (label type `caddy`) and evaluates
  `crowdsecurity/caddy`, `crowdsecurity/http-cve`, and
  `crowdsecurity/whitelists`. The whitelist parser excludes RFC1918 addresses.
  Local scenario `crowdsec/config/scenarios/env-secret-scan.yaml` covers slow
  secret-file enumeration (`.env`, cloud credentials, Terraform state,
  service-account keys, SQL dumps), matches secret names at any path segment,
  and counts 429 responses from the flood guard. `secret_scan_remediation`
  gives a 168h ban; high-volume profiles give 168h to IP-scope alerts with
  more than ten events, defaults remain 4h.
- Caddy bouncer: checks requests against the Local API and returns 403 for
  banned IPs ahead of rate limiting and auth. Site-level application also
  checks unknown subdomains. Polls every 5s instead of 60s because scanners
  finish 1,500-request bursts in 1 to 3s. A site-wide rate limit of 600
  requests per 5s per address caps bursts before the next poll; per-host
  limits stay scoped to credential endpoints. `BOUNCER_KEY_caddy`
  auto-registers the bouncer from `crowdsec_bouncer_key`. If the Local API is
  unreachable, the bouncer fails open.
- Observability: alerts use the file notification plugin
  (`crowdsec/config/notifications/loki-file.yaml`, wired via `profiles.yaml`)
  to an NDJSON dump under `crowdsec/alerts/`, shipped by Vector to Loki as
  `job="crowdsec_alerts"`. Blocked requests carry `blocked_by` and
  `blocked_remediation` in the access log (null when passed). Prometheus
  scrapes CrowdSec metrics on 6060 for pipeline health, not alert or decision
  counters. The "CrowdSec" dashboard shows alerts by scenario, attacker IP
  map, blocked requests, and pipeline health.

Optional console enrollment: create a key at app.crowdsec.net, run
`docker exec crowdsec cscli console enroll <key>` on `docker`, and enroll the
OPNsense agent from its plugin page.

Useful checks on the docker host:

```bash
docker exec crowdsec cscli decisions list
docker exec crowdsec cscli bouncers list
docker exec crowdsec cscli profiles list
docker exec crowdsec cscli alerts list
docker exec caddy caddy crowdsec check <ip>
docker exec caddy caddy crowdsec health
```

The bouncer should show "validated" after Caddy starts. `check` reports whether
the bouncer holds a decision for an address; `health` reports the Local API
connection.

## Immich sharing

Setup is in [operations.md](operations.md#immich-sharing).

`immich-person-to-album` adds a person's assets to an album. Immich's People
view is a face cluster, and v3.3 people sharing shares person records rather
than assets.

- Adds all assets for the person, including videos; no media type filter.
- Only adds. Reassigning a face or removing an asset does not remove it from
  the album.
- Last processed `updatedAt` is stored in `~/person_to_album/store.json`;
  deleting it causes a full re-scan.
- No healthcheck or exposed port; the registry marks it `check: none`.
- Image pinned to 1.0.2 (September 2025) against an older Immich SDK. Check
  logs after Immich upgrades in case the API changed.
- API keys live in `~/person_to_album/config.json` (mode 0600). Rotate by
  updating `immich_person_album_api_keys` and redeploying.
- `immich_person_album_enabled: false` removes the container and config file;
  sync state remains.

# Ansible Nodes

Ansible configuration for my homelab made up of Proxmox hosts, virtual nodes,
and workstation machines.

This repository is intended to be public. Real inventory, SOPS-encrypted secrets,
VPN provider files, and other local infrastructure details are kept outside the
repository and linked in from a private secrets repository.

The overall structure of the project is influenced by numerous other Ansible
homelab projects scattered across the web. The project was for a long time
private on GitHub; it is now public, with sensitive information and secrets
stored in a separate private repository.

## What this project manages

The main playbook configures three broad host types:

- `server` and `nodes`: Proxmox physical hosts and their VM/LXC guests,
  respectively. Both run through the same `docker_host` role (Docker install +
  per-host compose stack deployment), but are tagged distinctly
  `server-<host>` for the physical hosts (`proxmox1`, `proxmox2`, which also
  run their own compose stack directly on the hypervisor), `node-<host>` for
  everything in `nodes` (`docker`, `authentik`, `media`, etc.).
- `kubernetes`: kubeadm-managed control plane and worker VMs.
- `workstation`: desktop or laptop machines.
- `all`: common base system configuration shared across hosts.

The `osmc` group holds the OSMC (Vero V) Kodi appliance. It is excluded from
the `base` play (`hosts: all:!osmc`) and from the end-of-run cleanup: base
writes a managed `/etc/apt/sources.list`, which on the appliance carries the
OSMC repository, and an autoremove purge against Kodi could strip an OSMC
meta-package dependency. The `osmc` role is the only configuration that host
receives: it builds unrar/rar2fs and mounts the shared `nfs_client_mounts` /
`nfs_client_fuse_mounts` from the secrets so Kodi's Jellyfin plugin can play
natively from the same local paths the Jellyfin host (proxmox2) serves its
library from.

One cross-cutting group also exists: `atomic`, for image-based (ostree) systems
such as Bazzite. Its members belong to their normal group as well, and are
listed there only so the lifecycle plays in `playbooks/lifecycle/` can skip
what drives a classic package manager, which these hosts do not have.
`post_tasks.yml` drops them at the play level (`hosts: all:!atomic`);
`pre_tasks.yml` keeps them and guards its single package task with
`when: "'atomic' not in group_names"`, because its explicit `setup` is the only
fact gathering in the run that does not depend on `--tags`. Dropping a host
from that play leaves it without facts for every later `always`-tagged task.

`ansible.cfg` uses `inventory/hosts` as the default inventory file. The real
`inventory/hosts` file is private and ignored by Git.

`inventory/proxmox.yml.example` is an example dynamic inventory for Proxmox via
the `community.proxmox.proxmox` inventory plugin, useful for having Ansible
discover Proxmox guests from the Proxmox API instead of maintaining every
host manually.

## Requirements

Install Ansible and the required collections:

```bash
python3 -m pip install --user ansible -r requirements-lint.txt
ansible-galaxy collection install -r requirements.yml
```

Optional local testing with Vagrant also needs a working Vagrant/libvirt setup:
https://developer.hashicorp.com/vagrant/install?product_intent=vagrant

## Private files

Secrets are encrypted with [SOPS](https://github.com/getsops/sops) using an
[age](https://github.com/FiloSottile/age) key pair.
`community.sops`'s vars plugin auto-decrypts
`playbooks/group_vars/all/secrets.sops.yaml` in memory at run time (see
`ansible.cfg`'s `vars_plugins_enabled`). The personal age private key needs to be at
`~/.config/sops/age/keys.txt` (the `workstation` role's `sops` tasks place it
there automatically from the private secrets repo, if present).

For a new setup, create them from the public examples:

```bash
cp inventory/hosts.example inventory/hosts
cp inventory/proxmox.yml.example inventory/proxmox.yml
cp secrets.sops.yaml.example playbooks/group_vars/all/secrets.sops.yaml
```

For the private-repo workflow, store the real files in a private repository with
this layout:

```text
secrets/
`-- ansible_nodes/
    |-- playbooks/
    |   `-- group_vars/
    |       `-- all/
    |           `-- secrets.sops.yaml
    |-- inventory/
    |   |-- hosts
    |   `-- proxmox.yml
    |-- known_hosts
    ..etc..
```

Then link the private files into this checkout:

```bash
scripts/link-private-files.sh --secrets-dir ../private/secrets
scripts/link-private-files.sh --secrets-dir ../private/secrets --check
```

`known_hosts` holds the SSH host keys for the hosts CI manages. Regenerate it
after reinstalling a host or changing `HOMELAB_ANSIBLE_CD_LIMIT`:

```bash
scripts/update-known-hosts.sh
```

The script scans the `server`, `nodes`, and `kubernetes` groups from
`inventory/hosts`, so every host in the CI limit must be reachable when it
runs. It writes the file in the private secrets repo; commit it there.

Use `--adopt` only when the current local files are the source of truth and need
to be copied into the private repository:

```bash
scripts/link-private-files.sh --secrets-dir ../private/secrets --adopt
```

To edit secrets, use `sops` directly on the linked file (it decrypts to the
configured `$EDITOR`, then re-encrypts on save, the same round trip
`ansible-vault edit` gave before):

```bash
sops playbooks/group_vars/all/secrets.sops.yaml
```

This requires `sops` and `age` installed and the personal age private key at
`~/.config/sops/age/keys.txt`.

## Running playbooks

Run the full configuration for one host:

```bash
ansible-playbook playbooks/playbook.yml --limit docker
```

Run every host in one group, physical Proxmox hosts, or their VM/LXC guests:

```bash
ansible-playbook playbooks/playbook.yml --limit server
ansible-playbook playbooks/playbook.yml --limit nodes
```

Run only one tagged area:

```bash
ansible-playbook playbooks/playbook.yml --limit torrent --tags node-torrent
ansible-playbook playbooks/playbook.yml --limit docker --tags docker,node-docker
ansible-playbook playbooks/playbook.yml --limit proxmox1 --tags server-proxmox1
ansible-playbook playbooks/playbook.yml --limit runner --tags runner
ansible-playbook playbooks/playbook.yml --limit kubernetes --tags kubernetes
ansible-playbook playbooks/playbook.yml --limit vivobook --tags workstation
```

The workstation hosts connect as `christoffer` rather than `root` and their
sudoers entry requires a password (`files/users/sudoers_christoffer`), so any
run that escalates on them needs `--ask-become-pass` (`-K`). Runs limited to
the `server`, `nodes` or `kubernetes` groups connect as root and do not.

`christoffer-desktop` is the only host that escalates over SSH, and it also
sets `ansible_pipelining: true` in its host_vars. Without it every `become`
there fails with `Timeout waiting for privilege escalation prompt`: sudo works
fine on the host, but the prompt from the PTY-backed call Ansible makes never
reaches it. Pipelining sends the module and the become password over the open
stdin stream instead, skipping the prompt handshake. It is scoped to that host
rather than set in `ansible.cfg` so the connection behaviour of every other
host stays unchanged; promoting it globally is a safe speedup if wanted, since
no managed host sets `requiretty`.

### Local inference (llm node)

The `llm` LXC on proxmox1 runs the front ends: Open WebUI for chat, SearXNG
as its web-search backend, and Hermes Agent as an agent runtime, deployed
like every other node through `docker_host` (`--tags node-llm`). They use the
llama.cpp server on `christoffer-desktop` as their OpenAI-compatible upstream.

`hermes_context_length` in `host_vars/llm` must be kept equal to the context
window the desktop's llama.cpp server is started with, since Hermes assumes a
large default for custom providers instead of reading the server's real
window.

Open WebUI treats the desktop as an optional upstream. When it is powered off,
Open WebUI simply lists no models instead of failing.

Hermes Agent runs as `command: gateway run`. The image's default entrypoint is
its interactive TUI, which exits cleanly the moment it finds stdin is not a
terminal, so without the override the container restarts forever while logging
a successful startup.

It then serves two ports from one container: the OpenAI-compatible API on 8642,
which needs `API_SERVER_ENABLED`, `API_SERVER_KEY` and
`API_SERVER_HOST=0.0.0.0` (without the last it binds loopback inside the
container and the published port reaches nothing), and its web dashboard on
9119, which starts on `HERMES_DASHBOARD=1`. The dashboard refuses any
non-loopback bind until an auth provider is registered, so the
`HERMES_DASHBOARD_BASIC_AUTH_*` credentials are what make it reachable on the
LAN rather than an optional hardening step. The image fixes its data directory
at `/opt/data` via `HERMES_HOME`, so config, memory, skills and the database
are persisted by mounting there rather than at a home directory path.

Hermes Agent shares that one llama.cpp instance rather than loading a model of
its own: `templates/llm/hermes/config.yaml.j2` sets `provider: custom` with the
same base URL, and Open WebUI lists both as OpenAI connections
(`OPENAI_API_BASE_URLS`, semicolon separated and index-matched with
`OPENAI_API_KEYS`). Those are PersistentConfig settings, so an Open WebUI whose
database already exists keeps its stored connections and needs the second one
added through the admin UI instead.

Hermes ships a shell tool. It runs with `TERMINAL_ENV=local`, which confines
commands to the Hermes container: no host docker socket, no host bind mounts
beyond its own data directory, and no `SUDO_PASSWORD`. The upstream alternative
(`TERMINAL_ENV=docker`) isolates each command in a throwaway container but
requires mounting the host docker socket, which is root-equivalent on the LXC
and grants more than it contains.

### Central backups (Backrest)

The `docker` host runs [Backrest](https://garethgeorge.github.io/backrest/) as
the central restic scheduler and web UI (LAN port `9898`). Its configuration
is declarative (`BACKREST_EXTERNAL_CONFIG`) and generated by Ansible in
`roles/docker_host/templates/docker/backrest/`.

Repositories are independent restic targets:

- one on each Proxmox1 storage disk
- one over SFTP on Proxmox2 (`/var/backups/restic`)
- one over SFTP on Proxmox3 (`/var/backups/restic`)

Set `backrest_restic_password` in `secrets.sops.yaml`; every repository uses
it, so keep a copy outside the homelab. Backrest manages its own SSH key
(`/root/backrest/ssh/id_ed25519`), authorised on `secrets`, `proxmox2` and
`proxmox3` by the `node-docker` tasks.

The `vaultwarden` plan runs daily at 02:00:

1. `prepare-vaultwarden.sh` stops Vaultwarden on `secrets`, streams a
   consistent copy of `/root/vaultwarden` into `/staging/vaultwarden`, and
   restarts Vaultwarden even if the copy fails.
2. Backrest creates the restic snapshot in the primary repository
   (`proxmox1-storage1`).
3. `copy-vaultwarden.sh` copies the new snapshot to every other repository and
   mirrors the retention policy there, then removes the staging copy.
4. Failures/warnings send a Telegram message through the existing bot.

Backrest's web UI is available at `http://<docker-host>:9898` (currently
unauthenticated and LAN-only; do not publish it through Caddy). Restore from
any repository's snapshot of `/staging/vaultwarden`.

### Service registry and monitoring sync

Gatus endpoints, Homepage tiles, the Homelable canvas containers,
whats-up-docker's watcher list and Prometheus' node_exporter targets are all
generated from per-host declarations instead of being maintained by hand
inside each monitoring service's GUI:

- `services:` in `playbooks/host_vars/<host>`, one entry per container in
  that host's compose stack (schema documented in `playbooks/host_vars/docker`).
  Declaring a service there is what puts it on the status page, the dashboard
  and the network map.
- `docker: true` in a host's host_vars puts its docker-socket-proxy on
  whats-up-docker's watch list and gives it a Gatus TCP check.
- `node_exporter: true` installs node_exporter on the host **and** adds it to
  Prometheus' scrape targets.

The `proxmox` role, which runs only on hosts with `proxmox: true`, exports
thin-pool data and metadata usage from `lvs` into node_exporter's textfile
collector (`/var/lib/node_exporter/lvm-thin.prom`). The `LVMThinPool*` rules in
`alert.rules.yml` warn above 85% data / 80% metadata and fire critical above
95%, because a full thin pool pauses every guest using it with `IO-error`.

The same role closes the other half of that loop: its `proxmox-fstrim.timer`
runs weekly on the Proxmox hosts and returns unused blocks to the storage.
Running containers are trimmed with `pct fstrim`; running VMs are asked to
trim through the QEMU guest agent, which only helps when their disk is on
virtio-scsi/virtio-blk with `discard=on` (QEMU's SATA/IDE controller does not
pass ATA TRIM). The role also makes sure the host's own `fstrim.timer` is
enabled. Deploy both parts with `--tags proxmox`, or only the guest trim with:

```bash
ansible-playbook playbooks/playbook.yml --limit server --tags proxmox-fstrim
```

So adding a new service to an existing node is: add it to the node's
docker-compose template, add a `services:` entry to its host_vars, then deploy
the node with the hub included in the limit:

```bash
ansible-playbook playbooks/playbook.yml --limit media,docker --tags node-media
```

The "Sync monitoring hub" play is tagged `always` and
re-renders gatus/homepage/homelable/whats-up-docker on the `docker` host on
every run that includes it, skipping itself when the server play already did
the work (so full runs don't deploy the hub twice). Ansible cannot reach hosts
outside `--limit`, so if `docker` is left out the run ends with a WARNING that
the hub was not re-rendered. Include `prometheus-grafana` in the limit when
scrape targets changed, i.e. a host gained or lost `node_exporter: true`.
Use `--skip-tags monitoring-sync` to deploy a node without touching the hub.

The `runner` role registers a GitLab shell runner. Set `gitlab_runner_url` and
`gitlab_runner_token` in `secrets.sops.yaml` before the first runner provision.
The Proxmox host also needs nested virtualization enabled; Terraform configures
the runner VM with host CPU passthrough. This runner stays dedicated to CI jobs
that need nested KVM (molecule, the `vagrant_boxes` Packer builds).

The `kubernetes` role applies common kubeadm/containerd setup to every node,
initializes the control plane on `kubernetes_control`, and joins the hosts in
`kubernetes_workers`. Its control-plane branch installs cluster addons via
`kubectl apply`: the flannel CNI, and metrics-server (patched to add
`--kubelet-insecure-tls`, since kubeadm's self-signed kubelet certs aren't
verifiable the way managed cloud Kubernetes' are, without it every scrape
fails with `x509: certificate signed by unknown authority`).

The role's runner tasks (`kubernetes-runner` tag, control-plane only) install
Helm, apply a `gitlab-runner` namespace with RBAC scoped to it, and deploy the
`gitlab-runner` Helm chart with the Kubernetes executor for the CI jobs that
don't need nested KVM (everything except molecule and the `vagrant_boxes`
Packer builds, which stay on the `runner` host). Set
`kubernetes_runner_gitlab_token` in `secrets.sops.yaml` before the first
deploy; create it as a group runner under `cf_homelab`, tagged `k8s`
(`kubernetes_runner_tag_list`), so all three CI repos can share it.
`kubernetes_runner_concurrent` and the per-job pod resource requests/limits
default conservatively since proxmox3 (which hosts this cluster) is already
tight on RAM.

```bash
ansible-playbook playbooks/playbook.yml --limit kube-control --tags kubernetes-runner
```

Update Debian and Ubuntu server packages:

```bash
ansible-playbook playbooks/update_servers.yml --ask-become-pass
```

## PKI / TLS certificates

The homelab's TLS standard is **wildcard Let's Encrypt issued over the Porkbun.
There are two paths, both using the same Porkbun API credentials
(`porkbun_api_key` / `porkbun_secret_api_key` in `secrets.sops.yaml`):

1. **Reverse-proxied services** - Caddy on the `docker` host serves
   `*.<porkbun_domain>` and renews it unattended
   (`roles/docker_host/templates/docker/caddy/Caddyfile.j2`). Nothing per-service
   to configure; a new hostname under the wildcard is just a new
   `caddy_reverse_proxies` entry.
2. **Proxmox API (`:8006`)** - each hypervisor gets its own cert via
   **Proxmox-native ACME**, configured by
   `roles/docker_host/tasks/config/proxmox_acme.yml` with variable
   `proxmox_acme_enabled`. The role registers a `default` ACME account,
   configures a Porkbun DNS plugin, sets the node's cert domain to
   `<host>.<porkbun_domain>` (override with `proxmox_acme_domain`), and orders
   the cert once. Proxmox then renews it itself on its `pve-daily-update` timer.
   No cert material is stored as a secret, only the Porkbun creds and
   `proxmox_acme_email` (used only when registering a *new* account).

Every site rendered by `Caddyfile.j2` imports the `(security_headers)` snippet:
HSTS (`max-age=31536000; includeSubDomains`), `X-Content-Type-Options:
nosniff`, `X-Frame-Options: SAMEORIGIN`, and removal of the upstream `Server`
header. HSTS only takes effect after a browser has seen one HTTPS response from
the host, so the first visit remains exposed while the domains use plain DNS.

For Terraform to verify the Proxmox cert (rather than `insecure = true`), the
`<host>.<porkbun_domain>` names must resolve to each host's LAN IP. This is done
with **OPNsense Unbound host overrides** , which also lets the in-cluster CI runner
resolve them. The `insecure = false` flip and FQDN endpoints live in
`terraform_nodes` (`providers.tf` + `terraform.tfvars`).

Certificate health is monitored two ways:

- **Gatus** asserts `[CERTIFICATE_EXPIRATION] > 336h` (14 days) on the Proxmox
  `:8006` endpoints and Caddy, a renewal that silently stops is caught
  before the cert actually expires. Set `cert_expiry: true` on a service registry
  entry to extend this to any other self-terminating HTTPS endpoint.
- **Prometheus** (`CertRenewal` in
  `roles/docker_host/files/prometheus-grafana/alert.rules.yml`) fires the moment
  `pve-daily-update.service` fails,  ~30 days before expiry, earlier than Gatus.

### Enabling ACME on a new Proxmox host

1. Ensure `proxmox_acme_email` is set in `secrets.sops.yaml` (once, shared).
2. In the host's `host_vars`, set `proxmox_acme_enabled: true` (and
   `proxmox_acme_domain` if its LAN name isn't `<inventory_hostname>.<porkbun_domain>`).
3. Add an OPNsense Unbound host override: `<host>.<porkbun_domain>` → its LAN IP.
4. Deploy: `ansible-playbook playbooks/playbook.yml --limit <host>,docker --tags proxmox-acme,proxmox`
5. Verify on the host:
   `openssl x509 -in /etc/pve/local/pveproxy-ssl.pem -noout -issuer -enddate`
   (issuer should be Let's Encrypt).
6. In `terraform_nodes`: set that host's `*_endpoint` to
   `https://<host>.<porkbun_domain>:8006/` and its `providers.tf` block to
   `insecure = false`, then `terraform plan` (expect a no-op).

### Disabling PKI (reverting a Proxmox host to self-signed)

Work from the repos outward, then clean up on the host:

1. **Terraform** - set `insecure = true` on the host's `providers.tf` block, 
   revert its `*_endpoint` in `terraform.tfvars` to the IP. Run
   `terraform plan`/`apply`.
2. **Ansible** - set `proxmox_acme_enabled: false` in the host's `host_vars` so
   future runs stop re-configuring ACME.
3. **On the Proxmox host** - stop ACME and drop back to the built-in self-signed
   cert:

   ```bash
   pvenode config set --delete acmedomain0   # stop ACME managing this node
   pvenode cert delete                        # remove the custom (LE) pveproxy cert;
                                              # pveproxy falls back to self-signed pve-ssl
   systemctl restart pveproxy                 # if not restarted automatically
   ```

4. **Monitoring** - the Gatus `[CERTIFICATE_EXPIRATION]` checks keep working on
   the self-signed cert (long validity), and `CertRenewal` simply never fires
   without ACME.

## Authentication / SSO (Authentik)

Authentik on the `authentik` node is the identity provider for WAN-facing
services. Two integration styles are used, chosen per application:

- **Forward auth** - Caddy asks Authentik whether a request is authenticated
  before it reaches the upstream. Suits browser-only applications, especially
  ones with no login of their own.
- **Native OIDC** - the application authenticates against Authentik itself.
  Required for anything with native clients, because a mobile app, TV client
  or share link cannot complete an interactive browser login.

Configuration is split by layer. The deployment (image tag, compose, env vars)
is Ansible, in `roles/docker_host/{tasks/nodes,templates}/authentik`. The
objects (groups, providers, applications, policy bindings) are Terraform, in
`terraform_nodes`' `authentik/` project. Neither manages the other's concerns.

`AUTHENTIK_COOKIE_DOMAIN` is deliberately unset. Scoping the session cookie to
the apex domain makes Authentik unreachable by LAN IP, because a browser
discards a domain-scoped cookie when the request host is a bare address, and
direct IP access is the escape hatch for when Caddy or DNS is broken. Proxy
providers use forward auth in "single" mode, where each protected host carries
its own outpost cookie, so no cookie domain is needed.

### Putting a service behind forward auth

1. Add a proxy provider and application in `terraform_nodes`' `authentik/`
   project, with external host `https://<service>.<porkbun_domain>`, then
   apply.
2. Set `forward_auth: true` on the service's `caddy_reverse_proxies` entry in
   `host_vars/docker`.
3. Ensure the subdomain is in `porkbun_subdomains` so DDNS creates the record.
4. Deploy: `ansible-playbook playbooks/playbook.yml --limit docker --tags node-docker`

Each entry renders as a `handle` block scoped to one hostname. Forward-auth
entries additionally proxy `/outpost.goauthentik.io/*` straight to the outpost,
which is how the login callback returns. The templating task validates the
rendered Caddyfile against the running Caddy container before the compose
deploy recreates anything, so a syntax error stops the play with the sites
still up.

Never set `forward_auth` on the `auth` host itself: it would place Authentik
behind itself, and it is the escape hatch when a binding is misconfigured.

### Internal resolution of the auth hostname

`auth.<porkbun_domain>` must resolve to the Caddy host from inside the LAN, via
an OPNsense Unbound host override, the same mechanism the Proxmox ACME
hostnames use:

```text
auth.<porkbun_domain>  ->  <docker host IP>
```

Point it at the Caddy host, not the Authentik LXC: Caddy terminates TLS with
the wildcard certificate, while Authentik serves plain HTTP on :9000 and a
self-signed certificate on :9443.

Without the override the name resolves to the WAN address everywhere, and any
service that must reach Authentik server-side depends on the router hairpinning
traffic back in. An OIDC client such as Immich fails its discovery request with
a bare "fetch failed" when that does not work. Terraform's authentik project and
the in-cluster CI runner reach Authentik the same way.

Keeping one hostname for both sides matters beyond convenience: an OIDC issuer
is compared as a string, so an internal client configured with a different URL
than the browser uses would be rejected even when both reach the same server.

## WAN access logging (Caddy → Vector → Grafana)

Every request to a `*.<porkbun_domain>` site is logged and turned into
analytics, without any per-service integration:

1. **Caddy** writes one JSON line per request to `caddy/logs/access.log` on the
   docker host (the `(access_log)` snippet in `Caddyfile.j2`; 50 MiB rotation,
   10 files kept).
2. **Vector** (docker host) tails that file, flattens the request fields,
   enriches them with MaxMind GeoLite2 city/ASN lookups and pushes the result
   to Loki as the `job="caddy_access"` stream.
3. **geoipupdate** (docker host) refreshes the GeoLite2 databases in the
   shared `geoip-db` volume every 72 hours; Vector picks up a refreshed DB at
   its next restart. Needs `maxmind_account_id` / `maxmind_license_key` in the
   secrets (free signup at maxmind.com).
4. **Grafana** (prometheus-grafana host) provisions the "Caddy access logs"
   dashboard (hits per site, top client IPs with country/network owner,
   geomap, status codes, latency, user agents) and two alert rules —
   "high error rate" and "single-IP request flood" — that route through the
   same Alertmanager → Signal/Telegram path as the Prometheus alerts.

The Loki datasource and alert rules are provisioned as code with a stable
`loki` uid (`grafana/datasources.yml.j2`, `grafana/caddy-alerts.yml.j2`).
A Loki datasource added by hand in the UI duplicates the provisioned one and
can be deleted. Alert thresholds live in `caddy-alerts.yml.j2`; tune them
after a few days of watching the dashboard.

## CrowdSec at the proxy (docker host)

The OPNsense plugin (agent + firewall bouncer, configured in the router GUI)
only sees what the firewall sees. The docker host runs its own CrowdSec that
works at the HTTP layer:

- **`crowdsec` container**: security engine + Local API. Tails Caddy's access
  log (`crowdsec/config/acquis.yaml`, label type `caddy`) and evaluates the
  `crowdsecurity/caddy`, `crowdsecurity/http-cve` collections and the
  `crowdsecurity/whitelists` parser: brute force, path probing, vulnerability
  scanning. The whitelist parser keeps RFC1918 addresses out of the decision
  table so LAN devices can never ban themselves. A local scenario
  (`crowdsec/config/scenarios/env-secret-scan.yaml`) adds coverage for slow
  secret-file enumeration (`.env`, cloud credentials, Terraform state,
  Firebase/GC service-account keys, SQL dumps), matching the secret name at
  any path segment and counting 429 responses from the flood guard. The
  `secret_scan_remediation` profile gives that scenario a 168h ban; the
  high-volume profiles give 168h to any IP-scope alert with more than ten
  events, and the defaults remain 4h.
- **Caddy bouncer** (crowdsec module in the custom build): checks every
  request's client IP against the Local API and returns 403 for banned IPs,
  ahead of rate limiting and auth. It is applied at site level so unknown
  subdomains are checked too, and polls the decision stream every 5s instead
  of the 60s default: scanners finish a 1,500-request burst in 1-3s, so a
  slower poll lets the whole burst through. A site-wide rate limit (600
  requests per 5s per address) caps bursts that would otherwise finish before
  the next poll; per-host limits stay scoped to credential endpoints.
  `BOUNCER_KEY_caddy` in the crowdsec container's env auto-registers the
  bouncer with the key from `crowdsec_bouncer_key` in the secrets. If the
  Local API is unreachable the bouncer fails open (requests pass, retries
  continue).
- **CrowdSec in Grafana**: alerts also go through the file notification plugin
  (`crowdsec/config/notifications/loki-file.yaml`, wired in via
  `profiles.yaml`) to an NDJSON dump under `crowdsec/alerts/`, which Vector
  ships to Loki as `job="crowdsec_alerts"`. Blocked requests are annotated in
  the access log itself (`blocked_by` / `blocked_remediation`, null when
  passed). Prometheus scrapes CrowdSec's metrics on :6060 (pipeline health —
  lines read/parsed, buckets, community-feed freshness; it does not export
  alert or decision counters). The provisioned "CrowdSec" dashboard shows
  alerts by scenario, attacker IPs on a map, blocked requests, and pipeline
  health; the "Caddy access logs" dashboard shows the blocked-request hits.
  Note the alert dump directory is chowned to nobody (65534): notification
  plugins run as that user even when the container runs as root.
- **Console enrollment** (optional, free): create an enrollment key at
  app.crowdsec.net and run `docker exec crowdsec cscli console enroll <key>`
  on the docker host, and enroll the OPNsense agent from its plugin page for
  a combined web dashboard of alerts, scenarios and blocked-IP geography.

Useful checks on the docker host: `docker exec crowdsec cscli decisions list`,
`cscli bouncers list` (the caddy bouncer should show "validated" after Caddy
starts), `cscli profiles list`, and `cscli alerts list`. For one address,
`docker exec caddy caddy crowdsec check <ip>` reports whether the bouncer
currently holds a decision, and `docker exec caddy caddy crowdsec health`
reports the Local API connection.

## Immich sharing

Immich has no read-only account role. A viewer account is approximated with
three settings:

- the shared account is a member of `immich-family` in Authentik, a group that
  only the Immich application binds;
- the matching Immich user has a storage quota of `0` GiB;
- albums are shared with the account as **Viewer**, not **Editor**.

The quota is the part that is easy to miss: an empty quota means unlimited,
while `0` blocks uploads. The quota is set in Administration > Users. The OIDC
`immich_quota` claim can set the same value automatically.

### Creating the account

1. Add the account to `immich_family_users` in the `authentik` project's
   tfvars, apply the project, then set a password for the account in the
   Authentik admin UI.
2. Create the Immich user with the same email address, no admin rights, and
   storage quota `0` GiB. With `autoRegister` disabled, the Immich user must
   exist before the first OIDC login.
3. Create the album, open Share, add the family account, and choose Viewer.

### Person-to-album sync

Immich's People view is a face cluster, not an album, and the v3.3 people
sharing feature shares person records rather than assets. To keep an album of
one person current, the optional `immich-person-to-album` service adds that
person's assets to an existing album. It is a third-party container, not part
of Immich.

Prerequisites:

1. Create the album and share it with the family account as Viewer.
2. Copy the person ID from Explore > People > person, the UUID in the URL.
3. Copy the album ID from Albums > album, the UUID in the URL.
4. Create an Immich API key per account that owns the photos, with
   `asset.read` and `albumAsset.create`.

Configuration:

- `playbooks/host_vars/immich`: set `immich_person_album_enabled: true` and add
  one or more entries to `immich_person_album_jobs`. Each entry has a
  `description`, `api_key_name`, `person_id`, and `album_id`.
  `immich_person_album_schedule` is optional.
- `playbooks/group_vars/all/secrets.sops.yaml`: add an entry to
  `immich_person_album_api_keys` for each `api_key_name`.
- Deploy:

  ```bash
  ansible-playbook playbooks/playbook.yml --limit immich,docker --tags node-immich
  ```

Verify with `docker logs immich_person_to_album`. The log shows each person and
album pair and processes pages of assets. Check the albums in the web UI.

### Multiple accounts and keys

One container can sync several accounts. Each job becomes a separate user entry
in the container config, with its own API key and person/album pair:

```yaml
immich_person_album_jobs:
  - description: "Kid (my account)"
    api_key_name: admin
    person_id: "<person-uuid>"
    album_id: "<album-uuid>"
  - description: "Kid (other account)"
    api_key_name: other
    person_id: "<person-uuid>"
    album_id: "<album-uuid>"
```

```yaml
immich_person_album_api_keys:
  admin: "<key-for-my-account>"
  other: "<key-for-other-account>"
```

Each key must belong to the account that owns the person and its assets. Use
the person ID from that account, not a person shared from another account. To
combine both accounts in one album, share the album with the other account as
Editor; the family viewer keeps Viewer. Otherwise, point the second job at the
other account's own album and share that album with the family viewer as well.

The sync state key includes the API key prefix, person ID, and album ID, so the
jobs do not collide. The playbook rejects any job whose key is missing or still
set to `changeme`.

Behaviour and limits:

- The service adds all assets for the person, including videos. It does not
  filter by media type.
- It only adds. Reassigning a face or removing an asset from the person does
  not remove it from the album.
- The last processed `updatedAt` is stored in `~/person_to_album/store.json`.
  Deleting that file causes a full re-scan on the next run.
- The container has no healthcheck or exposed port; the service registry marks
  it `check: none`.
- The image is pinned to 1.0.2 (September 2025) and built against an older
  Immich SDK. If an Immich upgrade changes the API, the album stops updating.
  Check the logs after Immich upgrades.
- The API keys are stored in `~/person_to_album/config.json` with mode 0600.
  Rotate one by updating its entry in `immich_person_album_api_keys` and
  redeploying.
- Setting `immich_person_album_enabled: false` removes the container and the
  config file. The sync state remains.

### 2FA on a shared account

2FA belongs to the Authentik account, so one shared account can have it. The
first login is forced through TOTP or WebAuthn enrolment by the
`default-authentication-mfa-validation` stage. Further authenticators are
enrolled under Settings > MFA Devices while signed in as the shared account,
so each family member can hold a separate TOTP device. Deleting the device
revokes that person without changing the shared password.

The shared account cannot distinguish viewers: every login, view and download
is recorded against the same Immich user. Use separate accounts if per-person
audit or per-person album access is required.

### Limits

- A Viewer can download originals. Immich has no per-album download toggle for
  account shares; that control exists only on public links.
- Viewers see EXIF metadata, including GPS coordinates, on shared assets.
- The account can change its own settings and create empty albums. It cannot
  upload (quota 0), modify shared assets, or see albums that were not shared.
- Partner sharing would expose the whole library. Do not enable it for this
  account.

### Public link alternative

If 2FA is not required, a public link is genuinely read-only and needs no
account. Set a password and expiry, and disable upload and download. It
bypasses Authentik entirely, so anyone with the link and password can view the
album.

## CI (merge request check, manual apply)

CI runs on two separate runners. Jobs needing nested KVM (`molecule`, and the
`vagrant_boxes` Packer builds) stay on the `runner` host's shell executor
(`tags: [ansible]`). Everything else, `ansible_lint`, `container_image_scan`,
`ansible_check`, `ansible_apply`, and `terraform_nodes`' `terraform_plan`/
`terraform_apply`. Runs on the `kubernetes_runner`-deployed Kubernetes-executor
runner (`tags: [k8s]`), in ephemeral job pods rather than a persistent VM.

The job pods clone the private secrets repo with a temporary Git credential
helper, so `CI_JOB_TOKEN` never appears in the clone URL. The linked
`known_hosts` file is installed as `~/.ssh/known_hosts` before Ansible runs,
which keeps strict host key checking enabled. `container_image_scan` extracts
the pinned image tags from the Docker Compose templates and scans them with
Trivy on template changes and weekly schedules; its per-image JSON reports and
summary are kept as artifacts.

Required setup in GitLab (**Settings → CI/CD → Variables**):

- `SOPS_AGE_KEY` - type **Variable**, masked, the private half of an age
  keypair whose public half is a recipient in `private/secrets/.sops.yaml`.
  Do not mark it protected, or MR pipelines will not receive it.
- `KUBERNETES_RUNNER_SSH_PRIVATE_KEY` - type **Variable**, masked,
  base64-encoded. The private half of
  the keypair `pre_tasks.yml` generates on `kube-control` and
  `base/tasks/users/root.yml` authorizes on every managed host. The identity
  `ansible_check`/`ansible_apply` job pods connect with, since Kubernetes
  executor pods have no persistent identity of their own the way the `runner`
  VM does.

  ```bash
  ansible-playbook playbooks/playbook.yml --limit server,nodes,kubernetes
  ```

  Then fetch and encode the generated key:

  ```bash
  ssh root@kube-control base64 -w0 /etc/kubernetes/gitlab-runner-k8s-ssh/id_ed25519
  ```

- `ALERTMANAGER_URL` (group-level) - for example
  `http://<docker-host>:9093`. Enables `notify_pipeline_failure`. The
  Alertmanager API is unauthenticated, so keep it on the LAN. The job is a
  no-op when the variable is unset.

### Drift detection

`ansible_drift` runs the same `--check` playbook on a schedule, with the same
limit (`HOMELAB_ANSIBLE_CD_LIMIT`) and skips (`kubernetes-runner`,
`node-exporter`). It differs from `ansible_check` in two ways: it runs only on
scheduled pipelines, and it fails the pipeline when any task would change state
or when a host is unreachable.

The job sets `ANSIBLE_STDOUT_CALLBACK=json` and feeds the output to
`scripts/summarize-drift.py`, which prints play/task and host names only. The
raw callback JSON can contain module arguments and diffs with secrets, so it is
deleted in `after_script` and never uploaded. The sanitized summary is kept as
`drift-summary.txt`.

### Container image scanning

`container_image_scan` extracts every `image:` tag from
`playbooks/roles/docker_host/templates` and runs `trivy image` against it. It
reports fixable HIGH and CRITICAL vulnerabilities, writes one JSON report per
image under `trivy-image-reports/`, and is allowed to fail so upstream CVEs do
not block unrelated changes. The job runs on scheduled pipelines and when a
compose template changes.

Run the same scan locally (requires Trivy and jq):

```bash
./scripts/scan-container-images.sh
```

## Useful checks

List matched hosts before running a playbook:

```bash
ansible-inventory --list
ansible all --list-hosts
ansible server --list-hosts
```

Check syntax:

```bash
ansible-playbook playbooks/playbook.yml --syntax-check
ansible-playbook playbooks/update_servers.yml --syntax-check
```

Run Ansible lint:

```bash
ansible-lint
```

## Git hooks

Install the project hooks in this checkout:

```bash
git config core.hooksPath .githooks
```

The hooks are local to each clone. They are versioned in this repository, but
Git will not use them until `core.hooksPath` is configured.

`pre-commit` blocks accidental commits of private files such as real inventories,
SOPS-encrypted secrets, VPN configs, SSH keys, certificates, and `.env` files.

`pre-push` runs the local sanity checks:

- Shows `git status --short --ignored`.
- Verifies private files are linked from the private secrets repository.

The `pre-push` hook is noninteractive and only checks that private files are
linked correctly.

If the private secrets repository is not at `../private/secrets`, set:

```bash
export HOMELAB_SECRETS_DIR="$HOME/git_private/homelab-secrets"
```

For a one-off bypass:

```bash
SKIP_PRIVATE_LINK_CHECK=1 git push
```

## Vagrant testing

The included `Vagrantfile` can provision a local `workstation-test` host:

```bash
sudo apt install libvirt-dev ruby-libvirt qemu-system libvirt-daemon-system libvirt-clients ebtables dnsmasq-base libxslt-dev libxml2-dev zlib1g-dev ruby-dev libguestfs-tools build-essential
vagrant plugin install vagrant-libvirt
VAGRANT_DISABLE_STRICT_DEPENDENCY_ENFORCEMENT=1 vagrant plugin install vagrant-libvirt
vagrant up
vagrant provision
vagrant destroy
```

## Molecule testing

Molecule wraps the same arch/fedora/ubuntu Packer boxes used above, but adds a
full test lifecycle per role: `create -> prepare -> converge -> idempotence ->
verify -> destroy`, so it also catches non-idempotent tasks and asserts
post-conditions (things `vagrant up` alone never checked). It uses the
vagrant/libvirt driver (not containers) so systemd/journald/locale/microcode
tasks run with production fidelity.

Scenarios live under `molecule/`:

- `molecule/base/` - applies the `base` role in isolation.
- `molecule/workstation/` - applies the full workstation-host stack
  (`base` + `workstation`), the faithful successor to the old `run_vagrant_*`
  CI jobs.

The scenarios run **without** the private secrets repo: shared non-secret vars
are loaded from `playbooks/group_vars/all/vars.yml`, and the workstation
scenario supplies throwaway stand-ins in `molecule/workstation/vars.yml`
(a dummy `christoffer_password` and a non-existent `homelab_secrets_dir`), so
every secret-dependent task skips via its existing guards.

```bash
python3 -m venv .venv-molecule
.venv-molecule/bin/pip install -r requirements-test.txt
.venv-molecule/bin/ansible-galaxy collection install -r requirements.yml
```

```bash
# Full lifecycle for a scenario (all three distros at once)
./scripts/molecule.sh test -s base
./scripts/molecule.sh test -s workstation

# One distro at a time
./scripts/molecule.sh test -s base --platform-name arch-test
./scripts/molecule.sh test -s workstation --platform-name ubuntu-test

# Iterating: keep the VMs up between runs
./scripts/molecule.sh converge -s base   # (re-)apply
./scripts/molecule.sh verify   -s base   # run assertions only
./scripts/molecule.sh login    -s base --host ubuntu-test
./scripts/molecule.sh destroy  -s base
```
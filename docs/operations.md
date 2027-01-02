# Operations

Recurring procedures. Service behavior and design notes are in
[services.md](services.md).

## Private files

Store real files in a private repository with this layout:

```text
secrets/ansible_nodes/
  playbooks/group_vars/all/secrets.sops.yaml
  inventory/hosts
  inventory/proxmox.yml
  known_hosts
```

Link, verify, and adopt files:

```bash
scripts/link-private-files.sh --secrets-dir ../private/secrets
scripts/link-private-files.sh --secrets-dir ../private/secrets --check
scripts/link-private-files.sh --secrets-dir ../private/secrets --adopt
```

Use `--adopt` only when local files are the source of truth for copying into
the private repository.

`known_hosts` holds SSH host keys for CI. A daily scheduled pipeline in the
private secrets repository scans `server`, `nodes`, and `kubernetes` from
`inventory/hosts` and opens or updates the `chore/known-hosts-sync` merge
request when host keys change. Review changed key types for existing hosts
before merging, since they can mean a reinstalled node or interception.

Regenerate and commit manually after a host rebuild or when the scheduled sync
is not available:

```bash
scripts/update-known-hosts.sh
```

The script scans the same inventory groups, so every host in the CI limit must
be reachable. Commit the result in the private repository.

## Adding a service

1. Add the service to the node's compose template.
2. Add a `services:` entry in `playbooks/host_vars/<host>`.
3. Deploy with the monitoring hub in the limit:

```bash
ansible-playbook playbooks/playbook.yml --limit media,docker --tags node-media
```

Include `prometheus-grafana` when `node_exporter` targets change. Use
`--skip-tags monitoring-sync` to deploy without touching the hub.

## Frigate NVR

The `frigate` LXC on proxmox1 is created by `terraform_nodes/infra/frigate.tf`
and configured by the `node-frigate` tag. First deployment:

1. Reserve `BC:24:11:46:52:01` in OPNsense DHCP and add an Unbound override for
   `frigate.<domain>` to the LXC address after it has an address.
2. Apply the Terraform change in `terraform_nodes/infra` and add the resulting
   address to the private `inventory/hosts` under `[nodes]`.
3. Set `frigate_camera_username`, `frigate_camera_password` and a 64+ character
   `frigate_jwt_secret` in `secrets.sops.yaml`, and set `caddy_upstream_frigate`
   to the LXC's HTTPS 8971 endpoint.
4. Replace the five placeholder entries in `playbooks/host_vars/frigate` with
   the real Reolink names, LAN addresses and RTSP paths.
5. Run the full playbook for the new node and the monitoring hub so Docker
   and the base role are installed, and Caddy picks up the Frigate upstream:

   ```bash
   ansible-playbook playbooks/playbook.yml --limit frigate,docker
   ```

   Later config-only updates can use `--limit frigate,docker --tags node-frigate`.

6. Read the generated admin password from the container logs, log in on port
   8971, and change the password in the UI:

   ```bash
   ssh root@frigate docker compose -f /root/docker-compose.yml logs frigate
   ```

Camera streams are validated from the Frigate UI and logs. The old BlueIris
Gatus check stays until the camera cutover is complete, then is removed from
`templates/docker/gatus/config.yaml.j2`.

## Hindsight memory

Hindsight runs on the `llm` host next to Open WebUI and Hermes. Its PostgreSQL
database stores all memories, knowledge-bank passages, embeddings, and uploaded
files on the LXC disk.

1. Add `hindsight_db_password`, `hindsight_api_key`,
   `hindsight_control_plane_access_key`, and `hindsight_llm_api_key` to
   `secrets.sops.yaml`. Generate the three local values with
   `openssl rand -hex 32`; the LLM key is an OpenCode Go API key.

```bash
ansible-playbook playbooks/playbook.yml --limit llm,docker --tags node-llm,node-docker
```

   The Control Plane exposes the LLM check under a bank's **Actions -> Health**
   menu. The model itself is server configuration, not a per-bank UI setting;
   change `HINDSIGHT_API_LLM_MODEL` in the `llm` Compose template and redeploy
   to change it.

2. Connect Hermes on the `llm` host. The plugin checkout and `/opt/data/.env`
   live in the hand-managed `/opt/data` tree, so only the plugin install and
   the API key are manual; the provider settings file
   (`/opt/data/hindsight/config.json`) is rendered from `host_vars/llm`.

```bash
docker compose -f /root/docker-compose.yml exec -e HERMES_HOME=/opt/data hermes /opt/hermes/bin/hermes plugins install hindsight
```

   Add `HINDSIGHT_API_KEY=<hindsight_api_key>` to `/opt/data/.env`; the config
   template omits `apiKey` and the plugin reads the key from the environment,
   so no `hermes memory setup` run is needed. Restart Hermes after changing
   the key: `docker compose -f /root/docker-compose.yml restart hermes`.
   Provider settings (mode `local_external`, API URL `http://hindsight:8888`,
   bank `hermes`, recall budget) are Ansible vars `hermes_hindsight_*` in
   `host_vars/llm` — edit them there, not in the UI or with
   `hermes memory setup`, which the next converge overwrites.

3. Connect coding agents on workstations. Run
   `npx @vectorize-io/hindsight-coding-agents install opencode`, choose
   self-hosted, and use `http://<llm-address>:8888` with the API key. Restrict
   memory to opted-in repositories (`optInOnly`) or require a git repository
   (`requireGitRepo`), and never wire `router_config` or `private/secrets`.

4. Connect Open WebUI through its admin GUI: add an MCP server at
   `http://hindsight:8888/mcp/<bank>/` with an
   `Authorization: Bearer <hindsight_api_key>` header, or install an automatic
   memory filter. Start with a single opt-in bank before enabling memory for
   every chat.

The control plane is at `http://<llm-address>:9999/` and asks for
`hindsight_control_plane_access_key`. Knowledge banks are text-only because the
RAM-saving text embedder is enabled.

Backrest backs up Hindsight daily at 02:30 and copies the snapshot to the
secondary repositories. To restore, stop Hindsight, restore the
`hindsight.sql` file from a Backrest snapshot, load it into PostgreSQL, and
start Hindsight:

```bash
docker compose -f /root/docker-compose.yml stop hindsight
docker compose -f /root/docker-compose.yml exec -T hindsight-postgres psql -U hindsight -d hindsight < hindsight.sql
docker compose -f /root/docker-compose.yml start hindsight
```

## Paperless backups

Backrest backs up Paperless on `media2` daily at 01:00. The prepare hook stops
the `webserver` container briefly, dumps PostgreSQL to `paperless.sql`, copies
`paperless/data` and `paperless/media`, and restarts `webserver`. PostgreSQL
data and Redis are not copied directly. Snapshots are copied to the secondary
repositories with daily, weekly, monthly, and ten-year retention.

To restore, extract `paperless.sql`, `paperless/data`, and `paperless/media`
from a Backrest snapshot to `/root/paperless-restore` on `media2`, then:

```bash
docker compose -f /root/docker-compose.yml stop webserver broker
docker compose -f /root/docker-compose.yml up -d db
docker compose -f /root/docker-compose.yml exec -T db \
  psql -v ON_ERROR_STOP=1 -U paperless -d paperless < /root/paperless-restore/paperless.sql
rm -rf /root/paperless/data /root/paperless/media
cp -a /root/paperless-restore/paperless/data /root/paperless/data
cp -a /root/paperless-restore/paperless/media /root/paperless/media
docker compose -f /root/docker-compose.yml start broker webserver
```

## Runners

The `runner` role registers a GitLab shell runner for nested-KVM jobs
(molecule and `vagrant_boxes` Packer builds). Set `gitlab_runner_url` and
`gitlab_runner_token` in `secrets.sops.yaml` before the first provision. The
Proxmox host needs nested virtualization; Terraform configures the runner VM
with host CPU passthrough.

The `kubernetes-runner` tag (control-plane only) installs Helm, creates a
`gitlab-runner` namespace with scoped RBAC, and deploys the chart with the
Kubernetes executor for jobs without nested KVM. Set
`kubernetes_runner_gitlab_token` in `secrets.sops.yaml`. Create it as a group
runner under `cf_homelab`, tagged `k8s` (`kubernetes_runner_tag_list`), shared
by the three CI repositories. Concurrency and pod resources default
conservatively because proxmox3 has limited RAM.

```bash
ansible-playbook playbooks/playbook.yml --limit kube-control --tags kubernetes-runner
```

The `kubernetes-flux` tag (control-plane only) installs the Flux CLI,
bootstraps Flux against `cf_homelab/k8s_gitops`, and applies the `sops-age`
secret used for SOPS decryption. Set `kubernetes_flux_gitlab_token` and
`kubernetes_flux_age_key` in `secrets.sops.yaml`.

```bash
ansible-playbook playbooks/playbook.yml --limit kube-control --tags kubernetes-flux
```

## PKI / TLS certificates

TLS uses a wildcard Let's Encrypt certificate issued through Porkbun with
`porkbun_api_key` and `porkbun_secret_api_key` from `secrets.sops.yaml`.

- Reverse-proxied services: Caddy on `docker` serves `*.<porkbun_domain>` and
  renews unattended through `Caddyfile.j2`. Add hostnames as
  `caddy_reverse_proxies` entries.
- Proxmox API (`:8006`): native ACME configured by
  `roles/docker_host/tasks/config/proxmox_acme.yml` through
  `proxmox_acme_enabled`.

### Enabling ACME on a new Proxmox host

1. Ensure `proxmox_acme_email` is set in `secrets.sops.yaml`.
2. Set `proxmox_acme_enabled: true` in the host's `host_vars`. Set
   `proxmox_acme_domain` if its LAN name differs from
   `<inventory_hostname>.<porkbun_domain>`.
3. Add an OPNsense Unbound host override from `<host>.<porkbun_domain>` to its
   LAN IP.
4. Deploy:

```bash
ansible-playbook playbooks/playbook.yml --limit <host>,docker --tags proxmox-acme,proxmox
```

5. Verify:

```bash
openssl x509 -in /etc/pve/local/pveproxy-ssl.pem -noout -issuer -enddate
```

6. In `terraform_nodes`, set `*_endpoint` to
   `https://<host>.<porkbun_domain>:8006/` and the `providers.tf` block to
   `insecure = false`; `terraform plan` should be a no-op.

### Disabling PKI on a Proxmox host

1. Terraform: set `insecure = true`, revert `*_endpoint` in `terraform.tfvars`
   to the IP, then run `terraform plan` and `terraform apply`.
2. Ansible: set `proxmox_acme_enabled: false` in the host's `host_vars`.
3. On the Proxmox host:

```bash
pvenode config set --delete acmedomain0   # stop ACME managing this node
pvenode cert delete                        # drop LE cert; fall back to pve-ssl
systemctl restart pveproxy                 # if not restarted automatically
```

4. Gatus checks keep working on the self-signed certificate; `CertRenewal`
   does not fire without ACME.

## Authentication / SSO (Authentik)

Authentik on `authentik` is the identity provider for WAN-facing services:

- Forward auth: Caddy asks Authentik before forwarding. Suits browser-only
  applications, especially ones without their own login.
- Native OIDC: the application authenticates against Authentik. Required when
  native clients, such as mobile apps or TV clients, cannot complete a browser
  login.

Ansible owns the deployment in
`roles/docker_host/{tasks/nodes,templates}/authentik`. Terraform in
`terraform_nodes/authentik/` owns groups, providers, applications, and policy
bindings.

### Putting a service behind forward auth

1. Add a proxy provider and application in `terraform_nodes/authentik/` with
   external host `https://<service>.<porkbun_domain>`, then apply.
2. Set `forward_auth: true` on the service's `caddy_reverse_proxies` entry in
   `playbooks/host_vars/docker`.
3. Add the subdomain to `porkbun_subdomains` so DDNS creates the record.
4. Deploy:

```bash
ansible-playbook playbooks/playbook.yml --limit docker --tags node-docker
```

Each entry renders a hostname-scoped `handle` block. Forward-auth entries proxy
`/outpost.goauthentik.io/*` to the outpost for the login callback. The
templating task validates the rendered Caddyfile against the running Caddy
container before compose recreates anything.

Never set `forward_auth` on the `auth` host itself; it would place Authentik
behind itself and remove the escape hatch for binding failures.

### Internal resolution of the auth hostname

Add an OPNsense Unbound host override:

```text
auth.<porkbun_domain>  ->  <docker host IP>
```

Point it at Caddy, not the Authentik LXC. Caddy terminates TLS with the
wildcard certificate; Authentik serves plain HTTP on 9000 and a self-signed
certificate on 9443.

Without the override, the name resolves to the WAN address and server-side
clients depend on router hairpinning; an OIDC client such as Immich then fails
discovery with `fetch failed`. Terraform's authentik project and the
in-cluster CI runner also rely on it. An OIDC issuer is compared as a string,
so internal and browser clients must use the same hostname.

## Immich sharing

Immich has no read-only account role. A viewer account is approximated with:

- membership in `immich-family` in Authentik, bound only to Immich;
- Immich storage quota `0` GiB (empty means unlimited; `0` blocks uploads);
- album shares as Viewer, not Editor.

### Creating the account

1. Add the account to `immich_family_users` in `terraform_nodes/authentik/`
   tfvars, apply the project, then set a password in the Authentik admin UI.
2. Create the Immich user with the same email, no admin rights, and quota
   `0` GiB. With `autoRegister` disabled, the user must exist before the first
   OIDC login. Set the quota under Administration > Users; the OIDC
   `immich_quota` claim can set it automatically.
3. Create the album, open Share, add the family account, and choose Viewer.

### Person-to-album sync setup

`immich-person-to-album` is an optional third-party container that adds a
person's assets to an existing album.

1. Create the album and share it with the family account as Viewer.
2. Copy the person ID from Explore > People > person, the UUID in the URL.
3. Copy the album ID from Albums > album, the UUID in the URL.
4. Create an Immich API key for an account that owns the photos, with
   `asset.read` and `albumAsset.create`.

In `playbooks/host_vars/immich`, set `immich_person_album_enabled: true` and
add entries to `immich_person_album_jobs` (`description`, `api_key_name`,
`person_id`, `album_id`). `immich_person_album_schedule` is optional.

Add matching entries under `immich_person_album_api_keys` in
`playbooks/group_vars/all/secrets.sops.yaml`, then deploy:

```bash
ansible-playbook playbooks/playbook.yml --limit immich,docker --tags node-immich
```

Verify with `docker logs immich_person_to_album` and the web UI. The playbook
rejects any job whose key is missing or set to `changeme`.

For multiple accounts, each job becomes a user entry with its own API key and
person/album pair:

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

immich_person_album_api_keys:
  admin: "<key-for-my-account>"
  other: "<key-for-other-account>"
```

Each key must belong to the account that owns the person and its assets; use
the person ID from that account, not a person shared from another. To combine
accounts in one album, share it with the other account as Editor while the
family viewer stays Viewer; otherwise point the second job at the other
account's own album and share that with the family viewer. Sync keys include
the API key prefix, person ID, and album ID, so jobs do not collide.

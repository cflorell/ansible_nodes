# Ansible Nodes

Ansible configuration for a Proxmox homelab with physical Proxmox hosts,
VM/LXC guests, a kubeadm Kubernetes cluster, and workstations.

The repository is public. Real inventory, SOPS-encrypted secrets, VPN provider
files, and local infrastructure details live in a separate private secrets
repository and are linked into the checkout.

## Repository layout

| Path | Purpose |
| --- | --- |
| `playbooks/playbook.yml` | Main configuration playbook |
| `playbooks/update_servers.yml` | Debian and Ubuntu package updates |
| `playbooks/host_vars/` | Per-host configuration and service registry |
| `playbooks/group_vars/` | Group configuration and shared variables |
| `playbooks/roles/` | Roles, including `docker_host` deployments |
| `inventory/` | Static inventory and Proxmox dynamic inventory example |
| `scripts/` | Setup, test, scan, and drift helpers |
| `molecule/` | Role test scenarios |
| `.githooks/` | Opt-in private-file and sanity hooks |
| `docs/` | Operations, service notes, and CI/testing details |

## Managed hosts

- `server`: physical Proxmox hosts, tags `server-<host>`.
- `nodes`: VM/LXC guests, tags `node-<host>`.
- `kubernetes`: kubeadm control plane and worker VMs.
- `workstation`: desktop and laptop machines.
- `all`: common base configuration.
- `osmc`: OSMC Kodi appliance, excluded from `base` and cleanup.
- `atomic`: marker for image-based systems such as Bazzite; members stay in
  their normal group and skip classic package management.

`ansible.cfg` uses private, gitignored `inventory/hosts` by default.
`inventory/proxmox.yml.example` shows the optional Proxmox dynamic inventory
configuration for `community.proxmox.proxmox`.

## Requirements

```bash
python3 -m pip install --user ansible -r requirements-lint.txt
ansible-galaxy collection install -r requirements.yml
```

Optional Vagrant testing needs Vagrant and libvirt:
https://developer.hashicorp.com/vagrant/install?product_intent=vagrant

## Private files

Secrets use [SOPS](https://github.com/getsops/sops) with an
[age](https://github.com/FiloSottile/age) recipient. The `community.sops` vars
plugin decrypts `playbooks/group_vars/all/secrets.sops.yaml` in memory. The age
private key belongs at `~/.config/sops/age/keys.txt`.

Create local files from the examples:

```bash
cp inventory/hosts.example inventory/hosts
cp inventory/proxmox.yml.example inventory/proxmox.yml
cp secrets.sops.yaml.example playbooks/group_vars/all/secrets.sops.yaml
```

Link the private files into the checkout:

```bash
scripts/link-private-files.sh --secrets-dir ../private/secrets
scripts/link-private-files.sh --secrets-dir ../private/secrets --check
```

Set `HOMELAB_SECRETS_DIR` when the secrets repository is elsewhere. Edit
secrets on the linked file so SOPS decrypts and re-encrypts in place:

```bash
sops playbooks/group_vars/all/secrets.sops.yaml
```

Private repository layout, `known_hosts`, and `--adopt` are covered in
[docs/operations.md](docs/operations.md#private-files).

## Running playbooks

```bash
ansible-playbook playbooks/playbook.yml --limit docker
ansible-playbook playbooks/playbook.yml --limit server
ansible-playbook playbooks/playbook.yml --limit nodes

ansible-playbook playbooks/playbook.yml --limit docker --tags docker,node-docker
ansible-playbook playbooks/playbook.yml --limit proxmox1 --tags server-proxmox1
ansible-playbook playbooks/playbook.yml --limit runner --tags runner
ansible-playbook playbooks/playbook.yml --limit kubernetes --tags kubernetes
ansible-playbook playbooks/playbook.yml --limit vivobook --tags workstation

ansible-playbook playbooks/update_servers.yml
```

Workstation hosts connect as `christoffer` and need a sudo password
(`files/users/sudoers_christoffer`), so escalating runs need
`--ask-become-pass` (`-K`). Runs limited to `server`, `nodes`, or `kubernetes`
connect as root.

`christoffer-desktop` sets `ansible_pipelining: true` in its host_vars. Without
it, become over SSH fails with `Timeout waiting for privilege escalation
prompt`. The setting is host-scoped; enabling it globally is safe because no
managed host sets `requiretty`.

### Service registry and monitoring

Monitoring is generated from the `services:` registry in
`playbooks/host_vars/<host>` (schema in `playbooks/host_vars/docker`):

- Each entry feeds Gatus, Homepage, and Homelable.
- `docker: true` adds the host to whats-up-docker and a Gatus TCP check.
- `node_exporter: true` installs node_exporter and adds Prometheus targets.

Add the service to the node's compose template and `services:` entry, then
deploy with the monitoring hub:

```bash
ansible-playbook playbooks/playbook.yml --limit media,docker --tags node-media
```

The `Sync monitoring hub` play is tagged `always`. Runs without `docker` in
the limit warn that the hub was not updated. Include `prometheus-grafana` when
scrape targets change; use `--skip-tags monitoring-sync` to skip the hub.
Details are in [docs/services.md](docs/services.md#monitoring-and-service-registry).

## Checks and hooks

```bash
ansible-inventory --list
ansible all --list-hosts
ansible-playbook playbooks/playbook.yml --syntax-check
ansible-playbook playbooks/update_servers.yml --syntax-check
ansible-lint

git config core.hooksPath .githooks
```

`pre-commit` blocks private files (inventories, encrypted secrets, VPN
configs, SSH keys, certificates, `.env`). `pre-push` shows
`git status --short --ignored` and verifies private-file links. Bypass one-offs
with `SKIP_PRIVATE_LINK_CHECK=1`. Hooks are inactive until `core.hooksPath` is
configured.

## Testing

```bash
vagrant up
vagrant provision
vagrant destroy

python3 -m venv .venv-molecule
.venv-molecule/bin/pip install -r requirements-test.txt
.venv-molecule/bin/ansible-galaxy collection install -r requirements.yml

./scripts/molecule.sh test -s base
./scripts/molecule.sh test -s workstation
```

CI, GitLab variables, drift detection, image scanning, and full testing
instructions are in [docs/testing-ci.md](docs/testing-ci.md).

## Documentation

- [docs/operations.md](docs/operations.md): private files, ACME/PKI,
  Authentik, Immich, runners, and deployment procedures.
- [docs/services.md](docs/services.md): service behavior, limits, and design
  notes.
- [docs/testing-ci.md](docs/testing-ci.md): CI runners, variables, drift,
  scanning, Vagrant, and Molecule.

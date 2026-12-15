# Testing and CI

## CI overview

CI uses two runners:

- `runner` host shell executor (`tags: [ansible]`): nested-KVM jobs, namely
  `molecule` and `vagrant_boxes` Packer builds.
- Kubernetes-executor runner (`tags: [k8s]`): `ansible_lint`,
  `container_image_scan`, `ansible_check`, `ansible_apply`, and
  `terraform_nodes`' `terraform_plan` and `terraform_apply`, in ephemeral pods.

Job pods clone the private secrets repository with a temporary Git credential
helper, keeping `CI_JOB_TOKEN` out of the clone URL. The linked `known_hosts`
file is installed as `~/.ssh/known_hosts` before Ansible runs, keeping strict
host key checking enabled.

## Required GitLab variables

Set under Settings → CI/CD → Variables:

- `SOPS_AGE_KEY`: type **Variable**, masked. Private half of an age keypair
  whose public half is a recipient in `private/secrets/.sops.yaml`. Do not mark
  it protected, or MR pipelines will not receive it.
- `KUBERNETES_RUNNER_SSH_PRIVATE_KEY`: type **Variable**, masked,
  base64-encoded. Private half of the keypair `pre_tasks.yml` generates on
  `kube-control` and `base/tasks/users/root.yml` authorizes on every managed
  host; pods use it because they have no persistent identity like `runner`.

  ```bash
  ansible-playbook playbooks/playbook.yml --limit server,nodes,kubernetes
  ssh root@kube-control base64 -w0 /etc/kubernetes/gitlab-runner-k8s-ssh/id_ed25519
  ```

- `ALERTMANAGER_URL` (group-level): for example
  `http://<docker-host>:9093`. Enables `notify_pipeline_failure`.

## Drift detection

`ansible_drift` runs the `--check` playbook on a schedule with the same limit
(`HOMELAB_ANSIBLE_CD_LIMIT`) and skips (`kubernetes-runner`, `node-exporter`).
Unlike `ansible_check`, it runs only on scheduled pipelines and fails when any
task would change state or a host is unreachable.

## Container image scanning

`container_image_scan` extracts every `image:` tag from
`playbooks/roles/docker_host/templates` and runs `trivy image`. It reports
fixable HIGH and CRITICAL vulnerabilities, writes one JSON report per image
under `trivy-image-reports/`, and may fail so upstream CVEs do not block
unrelated changes. It runs on scheduled pipelines and compose template
changes.

Run the same scan locally with Trivy and jq installed:

```bash
./scripts/scan-container-images.sh
```

## Vagrant testing

The `Vagrantfile` provisions a local `workstation-test` host. Install libvirt
and Ruby dependencies:

```bash
sudo apt install libvirt-dev ruby-libvirt qemu-system libvirt-daemon-system libvirt-clients ebtables dnsmasq-base libxslt-dev libxml2-dev zlib1g-dev ruby-dev libguestfs-tools build-essential
vagrant plugin install vagrant-libvirt
VAGRANT_DISABLE_STRICT_DEPENDENCY_ENFORCEMENT=1 vagrant plugin install vagrant-libvirt
```

Manage the test host:

```bash
vagrant up
vagrant provision
vagrant destroy
```

## Molecule testing

Molecule uses the same arch, fedora, and ubuntu Packer boxes and runs
`create -> prepare -> converge -> idempotence -> verify -> destroy` per role.
Scenarios: `molecule/base/` applies `base`; `molecule/workstation/` applies
`base` and `workstation`.

The scenarios run without the private secrets repository. Non-secret vars load
from `playbooks/group_vars/all/vars.yml`; `molecule/workstation/vars.yml`
supplies a dummy `christoffer_password` and non-existent
`homelab_secrets_dir`, so secret-dependent tasks skip.

```bash
python3 -m venv .venv-molecule
.venv-molecule/bin/pip install -r requirements-test.txt
.venv-molecule/bin/ansible-galaxy collection install -r requirements.yml

# All three distros
./scripts/molecule.sh test -s base
./scripts/molecule.sh test -s workstation

# One distro
./scripts/molecule.sh test -s base --platform-name arch-test
./scripts/molecule.sh test -s workstation --platform-name ubuntu-test
```

Keep VMs between iterations:

```bash
./scripts/molecule.sh converge -s base   # re-apply
./scripts/molecule.sh verify   -s base   # assertions only
./scripts/molecule.sh login    -s base --host ubuntu-test
./scripts/molecule.sh destroy  -s base
```

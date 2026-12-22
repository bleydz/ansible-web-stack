# ansible-web-stack

Ansible that takes bare Ubuntu hosts to a load-balanced web service, then rolls out new releases one host at a time and stops at the first host that is not healthy. It runs against three local Docker containers by default, and against AWS, GCP or Azure hosts by changing the inventory.

> **What has been tested:** the Docker route is run end to end by `make test`. The cloud inventory files are checked against the options their plugins accept. They have not been run against a live account.

## What it does

```
                       ┌──────────┐
 client ──────────────▶│   lb1    │  nginx, tries the next web host if one fails
                       └────┬─────┘
                    ┌───────┴───────┐
               ┌────▼────┐     ┌────▼────┐
               │  web1   │     │  web2   │  nginx, /srv/app/current -> releases/1.1.0
               └─────────┘     └─────────┘

 make deploy:  prepare all hosts ─▶ web1 ─▶ healthy? ─▶ web2 ─▶ healthy? ─▶ lb1 ─▶ verify
                                             │ no
                                             └─▶ put the old release back and stop
```

It pairs with two other repos, and needs neither:

- [terraform-multicloud-hosts](https://github.com/bleydz/terraform-multicloud-hosts) creates hosts on Docker, AWS, GCP or Azure and writes an inventory this repo can use as it is.
- [fleetcheck](https://github.com/bleydz/fleetcheck) reads the same inventory and checks the service from outside.

## Requirements

- Linux, or Windows with WSL 2
- Docker with Compose 2.23.1 or later, for the default lab
- Python 3.12 or later, `make`, `ssh`, `curl`
- For `make lint`: shellcheck

On Windows, clone inside the WSL filesystem (`~/`), not `/mnt/c`. File permissions are lost there, and Ansible ignores an `ansible.cfg` in a directory that anyone can write to.

## Quick start

```bash
git clone https://github.com/bleydz/ansible-web-stack.git
cd ansible-web-stack
make setup                   # Ansible and linters in .venv; skip if you have ansible-core
. .venv/bin/activate

make up                      # three bare hosts in Docker
make deploy RELEASE=1.0.0    # install everything and release 1.0.0
curl -i http://127.0.0.1:8090/healthz

make deploy RELEASE=1.1.0    # rolling upgrade
make deploy RELEASE=1.0.0    # rolling back is the same command
make down
```

`make` on its own lists every command.

## Example output

The first deploy to bare hosts ends with:

```
TASK [Every web host must serve the release] ***********************************
ok: [localhost] => 
    changed: false
    msg: http://127.0.0.1:8080 serves 1.1.0 from web1, web2

PLAY RECAP *********************************************************************
lb1                        : ok=12   changed=8    unreachable=0    failed=0    skipped=1    rescued=0    ignored=0   
localhost                  : ok=3    changed=0    unreachable=0    failed=0    skipped=0    rescued=0    ignored=0   
web1                       : ok=17   changed=11   unreachable=0    failed=0    skipped=1    rescued=0    ignored=0   
web2                       : ok=17   changed=11   unreachable=0    failed=0    skipped=1    rescued=0    ignored=0   
```

(That run used hosts from terraform-multicloud-hosts, so the port is 8080. This repo's own lab uses 8090.)

A release that fails its health check, from `make test`. `web2` has no changes, because the rollout never got to it:

```
TASK [web : Point current back at the previous release] ************************
changed: [web1]

TASK [web : Stop the rollout] **************************************************
fatal: [web1]: FAILED! => 
    changed: false
    msg: Release broken is not healthy on web1. Back on releases/1.1.0.

PLAY RECAP *********************************************************************
lb1                        : ok=5    changed=0    unreachable=0    failed=0    skipped=1    rescued=0    ignored=0   
web1                       : ok=14   changed=3    unreachable=0    failed=1    skipped=1    rescued=1    ignored=0   
web2                       : ok=5    changed=0    unreachable=0    failed=0    skipped=1    rescued=0    ignored=0   

web1 is back on 1.1.0, web2 was not touched, the service still answers
```

## How it works

| Role | Runs on | Does |
|---|---|---|
| `baseline` | all | Automatic security updates; SSH by key only, no root login |
| `nginx` | all | Installs nginx, and tests the config before every reload |
| `web` | `web` | Copies the release, switches to it, checks it, switches back if it is unhealthy |
| `lb` | `lb` | Load balances over every host in the `web` group |

**Releases.** Each release is copied to its own directory, `/srv/app/releases/<version>`, and `/srv/app/current` is a link to the live one. Switching a link is a single step, so nobody is served half a release, and the previous one is still there to go back to.

**The rollout.** The web play uses `serial: 1`. After switching, a host must return the new version number from `/healthz`. If it does not, a `rescue` block puts the old link back and fails the host, and `max_fail_percentage: 0` ends the run. Checking the version, and not just for a 200, catches the case where the old release is still being served.

**The inventory contract.** The playbook needs these and nothing else, which is why the same `site.yml` works everywhere:

- groups `web` and `lb`
- `ansible_host`, `ansible_port`, `ansible_user`: how Ansible reaches the host
- `private_address`: how the load balancer reaches a web host
- `service_url`, on the `lb` host: used by the final check

The SSH key is not in the inventory. Pass it with `KEY=`.

**Lab hosts** run systemd and sshd, so `service` tasks behave as they would on a VM. systemd needs the containers to be privileged. That is acceptable on your own machine for a lab and is not a production pattern.

**Your own content.** Add a directory under `releases/` with your files and a `healthz` file that holds the version, then run `make deploy RELEASE=<directory name>`.

## Switching to a cloud

Only two settings change, `INVENTORY` and `KEY`:

```bash
make deploy INVENTORY=<inventory file> KEY=<private key>
```

There are two ways to get the inventory:

| | A. From Terraform | B. Dynamic inventory |
|---|---|---|
| Use it when | terraform-multicloud-hosts created the hosts | something else created the hosts |
| How it works | Terraform writes a YAML file | Ansible asks the cloud which hosts exist, by tag |
| Install | nothing more | `make setup-cloud` |
| Files | `../terraform-multicloud-hosts/build/inventory.yml` | `inventories/cloud/` |

For B, hosts must run Ubuntu 24.04 and have a public address, with SSH open to you, HTTP on the load balancer open to you, and HTTP on the web hosts open to the load balancer. They also need these tags (labels on GCP), which hosts from terraform-multicloud-hosts already have:

- `project` = `demo`, or your own value, changed in the inventory file too
- `role` = `web` or `lb`, with exactly one `lb`

In both routes, `make ping` first shows whether Ansible can log in. Cloud hosts cost money while they exist, so destroy them when you finish.

If you installed Ansible with `make setup`, run `. .venv/bin/activate` before any of the commands below.

### AWS

**A. From Terraform.** With both repos cloned side by side. The Terraform README covers logging in and `terraform.tfvars`.

```bash
cd ../terraform-multicloud-hosts
make up TARGET=aws

cd ../ansible-web-stack
export INVENTORY=../terraform-multicloud-hosts/build/inventory.yml
export KEY=../terraform-multicloud-hosts/.keys/id_ed25519
make ping
make deploy

# When you finish
cd ../terraform-multicloud-hosts
make down TARGET=aws
```

**B. Dynamic inventory**, [`inventories/cloud/demo.aws_ec2.yml`](inventories/cloud/demo.aws_ec2.yml). The login needs `ec2:DescribeInstances` and `ec2:DescribeAvailabilityZones`.

```bash
# 1. Install the plugin and boto3
make setup-cloud

# 2. Log in, one of these
aws configure sso                 # first time with IAM Identity Center; later: aws sso login
aws configure                     # or with an access key
export AWS_PROFILE=my-profile     # only if you used a named profile

# 3. Edit the file: regions, and tag:project if yours is not demo
"${EDITOR:-nano}" inventories/cloud/demo.aws_ec2.yml

# 4. Check that it finds the hosts, then deploy
export INVENTORY=inventories/cloud/demo.aws_ec2.yml
export KEY=~/.ssh/my-key          # the private half of the instances' key pair
ansible-inventory -i "$INVENTORY" --graph
make ping
make deploy
```

`ansible_user` is `ubuntu`, which Canonical's image sets. Change it in the file if your image uses another name.

### GCP

**A. From Terraform.** With both repos cloned side by side. The Terraform README covers logging in and `terraform.tfvars`.

```bash
cd ../terraform-multicloud-hosts
make up TARGET=gcp

cd ../ansible-web-stack
export INVENTORY=../terraform-multicloud-hosts/build/inventory.yml
export KEY=../terraform-multicloud-hosts/.keys/id_ed25519
make ping
make deploy

# When you finish
cd ../terraform-multicloud-hosts
make down TARGET=gcp
```

**B. Dynamic inventory**, [`inventories/cloud/demo.gcp_compute.yml`](inventories/cloud/demo.gcp_compute.yml). The login needs `roles/compute.viewer` on the project.

```bash
# 1. Install the plugin and google-auth
make setup-cloud

# 2. Log in. This is the login that Ansible uses
gcloud auth application-default login

# 3. Edit the file: projects (required), zones, and labels.project if yours is not demo
"${EDITOR:-nano}" inventories/cloud/demo.gcp_compute.yml

# 4. Check that it finds the hosts, then deploy
export INVENTORY=inventories/cloud/demo.gcp_compute.yml
export KEY=~/.ssh/my-key          # the private half of the key on the instances
ansible-inventory -i "$INVENTORY" --graph
make ping
make deploy
```

`ansible_user` is `ops`, the name terraform-multicloud-hosts creates. On other instances it is the name before the colon in the `ssh-keys` metadata entry.

### Azure

**A. From Terraform.** With both repos cloned side by side. The Terraform README covers logging in and `terraform.tfvars`.

```bash
cd ../terraform-multicloud-hosts
export ARM_SUBSCRIPTION_ID=$(az account show --query id --output tsv)
make up TARGET=azure

cd ../ansible-web-stack
export INVENTORY=../terraform-multicloud-hosts/build/inventory.yml
export KEY=../terraform-multicloud-hosts/.keys/id_ed25519
make ping
make deploy

# When you finish
cd ../terraform-multicloud-hosts
make down TARGET=azure
```

**B. Dynamic inventory**, [`inventories/cloud/demo.azure_rm.yml`](inventories/cloud/demo.azure_rm.yml). The login needs the Reader role on the resource group. The [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) must be installed.

```bash
# 1. Install the plugin, then the long list of Azure packages it needs
make setup-cloud
python3 -m pip install -r ~/.ansible/collections/ansible_collections/azure/azcollection/requirements.txt

# 2. Log in and choose the subscription
az login
az account set --subscription "My subscription"

# 3. Edit the file: include_vm_resource_groups, and tags.project if yours is not demo
"${EDITOR:-nano}" inventories/cloud/demo.azure_rm.yml

# 4. Check that it finds the hosts, then deploy
export INVENTORY=inventories/cloud/demo.azure_rm.yml
export KEY=~/.ssh/my-key          # the private half of the VMs' key
ansible-inventory -i "$INVENTORY" --graph
make ping
make deploy
```

`ansible_user` is `ops`, the name terraform-multicloud-hosts creates. On other VMs it is the admin username.

### Going back to Docker

```bash
unset INVENTORY KEY
make up deploy
```

If a host was rebuilt and SSH now refuses it because its key changed, delete `build/known_hosts`. Ansible keeps its own list there and does not touch `~/.ssh`.

## All three repos together

No cloud account needed. Clone the three repos side by side. This is a real run:

```
$ cd terraform-multicloud-hosts && make up
wrote build/inventory.yml for docker; service URL will be http://127.0.0.1:8080

$ cd ../ansible-web-stack
$ make deploy INVENTORY=../terraform-multicloud-hosts/build/inventory.yml \
              KEY=../terraform-multicloud-hosts/.keys/id_ed25519
    msg: http://127.0.0.1:8080 serves 1.1.0 from web1, web2

$ cd ../fleetcheck
$ fleetcheck -i ../terraform-multicloud-hosts/build/inventory.yml -c examples/checks.yml --wait 60
RESULT  CHECK  HOST  TARGET                         TIME   DETAIL
ok      ssh    lb1   127.0.0.1:2221                 2 ms   connected
ok      ssh    web1  127.0.0.1:2222                 4 ms   connected
ok      ssh    web2  127.0.0.1:2223                 4 ms   connected
ok      site   lb1   http://127.0.0.1:8080/healthz  14 ms  status 200

4 of 4 checks passed
```

Only the last lines of the first two commands are shown.

## Testing

```bash
make test       # the whole story on the Docker lab
make lint       # yamllint, ansible-lint (production profile), syntax check, shellcheck
pytest          # cloud inventory files; needs the collections from requirements-cloud.yml
```

`make test` rebuilds the lab and checks that:

1. 1.0.0 deploys to bare hosts.
2. Deploying it again changes nothing on any host.
3. Upgrading to 1.1.0 loses no requests while a client asks constantly. In the run used for this README: `requests during the rollout: 1351, failed: 0`.
4. A broken release is refused, `web1` goes back to 1.1.0, and `web2` is never touched.
5. Rolling back to 1.0.0 works.

`pytest` compares each cloud inventory file with the options its plugin documents, which catches a misspelt or removed option. It cannot catch a wrong region, tag or login.

CI runs all three.

## Limits and what is left out

- The new release goes live on a host before its health check. A broken one can be served from that host for a few seconds, until it is switched back.
- If a web host dies, the load balancer finds out by trying it, so an unlucky request can wait two seconds before another host answers.
- One load balancer, so it is a single point of failure.
- `make check` (a dry run) only works after a first deploy, because it cannot configure software that is not installed yet.
- Old releases are not deleted from the hosts.
- No TLS, secrets, databases or Molecule. The end-to-end test is one shell script.

## Licence

[MIT](LICENSE)

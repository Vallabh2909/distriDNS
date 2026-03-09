# DistriDNS — Vault Infrastructure

Terraform + Ansible to provision a production Vault server on AWS.

## What this does

1. **Terraform** — Creates a new VPC, public subnet, security group, EC2 t2.micro (Ubuntu 24.04), and Elastic IP
2. **Ansible** — Installs Vault binary, generates self-signed TLS cert, configures Raft storage, deploys systemd service

---

## Prerequisites

```bash
# Terraform
brew install terraform   # or https://developer.hashicorp.com/terraform/install

# Ansible + collections
pip install ansible
ansible-galaxy collection install -r ansible/requirements.yml

# AWS credentials
export AWS_ACCESS_KEY_ID=...
export AWS_SECRET_ACCESS_KEY=...
export AWS_DEFAULT_REGION=us-east-1
```

---

## Deploy

### 1. Provision infrastructure with Terraform

```bash
cd terraform/

# Initialize
terraform init

# Review
terraform plan -var="ssh_public_key_path=~/.ssh/id_rsa.pub" \
               -var="ssh_private_key_path=~/.ssh/id_rsa" \
               -var="ssh_allowed_cidr=[\"YOUR_IP/32\"]"

# Apply
terraform apply -var="ssh_public_key_path=~/.ssh/id_rsa.pub" \
                -var="ssh_private_key_path=~/.ssh/id_rsa" \
                -var="ssh_allowed_cidr=[\"YOUR_IP/32\"]"
```

Terraform will output the Vault IP and auto-generate `ansible/inventory/hosts.ini`.

### 2. Deploy Vault with Ansible

```bash
cd ../ansible/

ansible-playbook deploy-vault.yml
```

---

## Post-Deploy — Initialize Vault

```bash
export VAULT_ADDR=https://<VAULT_IP>:8200
export VAULT_SKIP_VERIFY=true   # self-signed cert

# Initialize (do this once, save the output securely)
vault operator init

# Unseal (repeat 3x with different unseal keys)
vault operator unseal

# Login
vault login <root_token>
```

---

## Project Structure

```
vault-infra/
├── terraform/
│   ├── main.tf           # VPC, subnet, SG, EC2, EIP
│   ├── variables.tf      # All configurable inputs
│   ├── outputs.tf        # IP, URL, SSH command
│   └── inventory.tpl     # Auto-generates Ansible inventory
└── ansible/
    ├── deploy-vault.yml  # Main playbook
    ├── ansible.cfg
    ├── requirements.yml  # community.general + community.crypto
    └── roles/
        └── vault/
            ├── defaults/main.yml   # All role variables
            ├── tasks/main.yml      # Install, TLS, config, systemd
            ├── handlers/main.yml   # Restart/reload handlers
            └── templates/
                ├── vault.hcl.j2    # Vault config (Raft + TLS)
                └── vault.service.j2 # systemd unit
```

---

## Variables

| Variable | Default | Description |
|---|---|---|
| `aws_region` | `us-east-1` | AWS region |
| `instance_type` | `t2.micro` | EC2 size |
| `vault_version` | `1.21.1` | Vault version |
| `ssh_allowed_cidr` | `0.0.0.0/0` | **Lock this to your IP** |
| `allowed_cidr_blocks` | `0.0.0.0/0` | CIDRs that can reach port 8200 |

---

## Notes

- Vault starts **sealed and uninitialized** — you must run `vault operator init` once after deploy
- Self-signed cert is valid for 10 years — use `VAULT_SKIP_VERIFY=true` or add the cert to your trust store
- `mlock` is enabled via `CAP_IPC_LOCK` capability — prevents secrets from swapping to disk
- Raft data lives at `/opt/vault/data/raft` — back this up before any destructive operations

# DistriDNS

DistriDNS is a highly available, secure, and distributed DNS infrastructure deployed on AWS. It uses an immutable infrastructure approach with **Fedora CoreOS**, distributed state with **etcd**, dynamic record serving with **CoreDNS**, and automated short-lived certificate management via **HashiCorp Vault**.

## 🏗 Architecture

The infrastructure is split into two main components operating within a shared AWS VPC:

1. **Vault Infrastructure (`vault-infra`)**
   - An EC2 Ubuntu instance running HashiCorp Vault.
   - Manages the PKI secrets engine to issue short-lived TLS certificates for all cluster components.
   - Uses AppRole authentication for secure, automated component identity.

2. **DNS Infrastructure (`dns-infra`)**
   - A cluster (3, 5, or 7 nodes) of Fedora CoreOS instances spread across multiple Availability Zones.
   - **etcd**: Provides a strongly consistent distributed key-value store for DNS records.
   - **CoreDNS**: Serves DNS queries (UDP/TCP port 53) directly from the etcd backend.
   - **vDNS REST API**: A custom Go-based HTTP API for creating, updating, and deleting DNS records in etcd.
   - **Vault Agent**: Runs on every node to automatically authenticate and rotate mTLS/TLS certificates for etcd, CoreDNS, and the API before they expire.

## ✨ Features

- **Immutable Nodes**: Provisioned via Butane and Ignition. No configuration drift; updates are handled by replacing nodes.
- **Zero-Touch Security**: 1-hour TLS certificates automatically rotated by Vault Agent with zero downtime using systemd path watchers.
- **High Availability**: Multi-AZ deployment. The etcd cluster maintains quorum, ensuring DNS resolution and API availability even if a node fails.
- **Containerized Workloads**: All services (etcd, CoreDNS, Vault Agent, vDNS API) run as rootless or root-managed Podman containers using systemd Quadlets.
- **Declarative Infrastructure**: Entire AWS infrastructure is managed via Terraform.

## 🚀 Deployment Guide

### Prerequisites
- AWS CLI configured and Terraform installed.
- SSH Key pair available in your AWS account.
- `butane`, `jq`, `envsubst`, and Ansible installed locally.

### 1. Deploy Vault Infrastructure
First, deploy the shared VPC and the Vault server.

```bash
cd vault-infra/terraform
terraform init
terraform apply -auto-approve
```

Take note of the Terraform outputs:
- `vpc_id`
- `subnet_ids`
- `vault_private_ip`

Next, provision Vault using Ansible and initialize it:

```bash
cd ../ansible
ansible-playbook -i inventory/hosts.ini main.yml
```

Run the Vault setup script to unseal, configure PKI, and generate AppRole credentials:

```bash
cd ..
bash setup.sh
```

This script will output the `ROLE_ID` and `SECRET_ID` needed for the DNS nodes, as well as fetch the Vault CA certificate into `dns-infra/certs/vault.crt`.

### 2. Configure the DNS Cluster
Navigate to the `dns-infra` directory and update the `config.env` file. 

```bash
cd ../dns-infra
vim config.env
```

Fill in:
- The `VPC_ID` and `SUBNET_ID`s from step 1.
- `VAULT_ADDR` (using the private IP, e.g., `https://10.0.1.5:8200`).
- `ROLE_ID` and `SECRET_ID` from the setup script.
- The `SSH_PUBKEY` for the `core` user.

### 3. Generate Ignition Configurations
Run the generator script to allocate IPs, template the configuration files, and compile the Butane definitions into Ignition JSON for Fedora CoreOS.

```bash
bash generate.sh
```

This will output the configuration files into the `generated/` directory and populate `./terraform/terraform.tfvars`.

### 4. Deploy the DNS Cluster
Deploy the 3-node (or 5/7-node) DNS cluster in the shared VPC:

```bash
cd terraform
terraform init
terraform apply -auto-approve
```

## 🧪 Testing

Once the cluster is up, DNS queries and API requests can be tested. 

Create a test record using the vDNS REST API:
```bash
curl -s -X POST http://<NODE_IP>:8000/records \
  -H "Content-Type: application/json" \
  -d '{"domain":"hello.test.local","host":"1.2.3.4","ttl":300}'
```

Query the record via CoreDNS:
```bash
dig @<NODE_IP> hello.test.local A +short
# Should return 1.2.3.4
```

We also include a dedicated benchmark script. To run end-to-end functionality tests:
```bash
cd dns-infra
sudo bash test-cluster.sh
```

To run high-performance QPS tests, install `dnsperf` and use it against the nodes.

## 📁 Directory Structure

- `api/` - Source code for the vDNS REST API (Go).
- `vault-infra/` - Terraform, Ansible, and setup scripts for the HashiCorp Vault server.
- `dns-infra/`
  - `templates/` - Butane template, Quadlets, systemd units, and configuration files.
  - `terraform/` - Terraform definitions for the Fedora CoreOS nodes and security groups.
  - `generate.sh` - Configuration compilation engine.
  - `config.env` - Primary user-configurable inputs.
- `docs/` - Architectural logic, IP allocation plans, and design documentation.

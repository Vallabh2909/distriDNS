# Vault Setup Guide — DistriDNS

> **Pre-requisite before Terraform deployment.** This guide walks you through configuring HashiCorp Vault with the PKI secrets engine, issuing roles, policies, and AppRole authentication that the DistriDNS nodes need to bootstrap themselves.

---

## Table of Contents

1. [Overview](#overview)
2. [Prerequisites](#prerequisites)
3. [Step 1 — Start & Unseal Vault](#step-1--start--unseal-vault)
4. [Step 2 — Enable the PKI Secrets Engine](#step-2--enable-the-pki-secrets-engine)
5. [Step 3 — Generate the Root CA](#step-3--generate-the-root-ca)
6. [Step 4 — Configure CA URLs](#step-4--configure-ca-urls)
7. [Step 5 — Create PKI Roles](#step-5--create-pki-roles)
8. [Step 6 — Write the Vault Policy](#step-6--write-the-vault-policy)
9. [Step 7 — Enable AppRole Auth](#step-7--enable-approle-auth)
10. [Step 8 — Create the AppRole & Extract Credentials](#step-8--create-the-approle--extract-credentials)
11. [Step 9 — Test Certificate Issuance](#step-9--test-certificate-issuance)
12. [Step 10 — Feed Credentials to Terraform](#step-10--feed-credentials-to-terraform)
13. [Quick Reference — All Commands](#quick-reference--all-commands)
14. [Troubleshooting](#troubleshooting)

---

## Overview

DistriDNS nodes run a **Vault Agent** sidecar that authenticates to your Vault server and continuously issues short-lived TLS certificates for three services:

```
Vault Server (you set up)
  └── PKI Secrets Engine (mount: pki/)
        ├── Role: etcd       → certs for etcd peer + client mTLS
        ├── Role: coredns    → certs for CoreDNS (etcd TLS client)
        └── Role: vdns-api   → certs for vDNS REST API
  └── AppRole Auth
        └── Role: distridns  → Vault Agent authenticates with this
```

Each node gets a `role_id` + `secret_id` baked into its Ignition config. The Vault Agent uses these to auto-authenticate and request certificates from the PKI engine every 5 minutes.

---

## Prerequisites

| Requirement | Details |
|---|---|
| **Vault server** | v1.15+ running and reachable from your VPC (can be a separate EC2 instance, or HCP Vault) |
| **Vault CLI** | Installed on your workstation — [install guide](https://developer.hashicorp.com/vault/install) |
| **Network access** | Vault must be reachable from the VPC private subnets on port `8200` |
| **Root/admin token** | You need a Vault token with admin privileges to complete this setup |

Set your Vault address and token:

```bash
export VAULT_ADDR="http://<VAULT_IP>:8200"
export VAULT_TOKEN="<your-root-or-admin-token>"
```

> **Note:** In production, Vault should use TLS (`https://`). If your Vault uses TLS, the Vault Agent config (`agent.hcl`) must also include the CA cert. For internal networks, HTTP is acceptable if the network is trusted.

---

## Step 1 — Start & Unseal Vault

If you're running a fresh Vault instance:

```bash
# Initialize Vault (first time only — SAVE these keys securely!)
vault operator init -key-shares=5 -key-threshold=3

# Unseal (repeat 3 times with different keys)
vault operator unseal <key-1>
vault operator unseal <key-2>
vault operator unseal <key-3>

# Login
vault login <root-token>
```

Verify Vault is running:

```bash
vault status
```

You should see `Sealed: false` and `Initialized: true`.

---

## Step 2 — Enable the PKI Secrets Engine

Enable the PKI engine at the `pki/` mount path (this is what the Vault Agent templates reference):

```bash
vault secrets enable pki
```

Tune the mount with appropriate TTLs:

```bash
vault secrets tune \
  -default-lease-ttl=168h \
  -max-lease-ttl=87600h \
  pki
```

> **Why these values?**
> - `default-lease-ttl=168h` (7 days) — sensible default for issued certs
> - `max-lease-ttl=87600h` (10 years) — allows the root CA to have a long lifetime
> - Individual roles override these with `5m` TTLs for leaf certs (short-lived, auto-rotated)

---

## Step 3 — Generate the Root CA

Generate an internal root CA:

```bash
vault write -format=json pki/root/generate/internal \
  common_name="DistriDNS Root CA" \
  ttl=87600h \
  key_type=rsa \
  key_bits=4096 \
  | jq -r '.data.certificate' > ca.crt
```

Save the `ca.crt` file — you'll need it later.

> **For production:** Consider using an intermediate CA instead of the root CA directly. This allows you to rotate the intermediate without re-issuing the root.

---

## Step 4 — Configure CA URLs

Set the CRL distribution point and issuing certificate URL so issued certs contain the correct metadata:

```bash
vault write pki/config/urls \
  issuing_certificates="${VAULT_ADDR}/v1/pki/ca" \
  crl_distribution_points="${VAULT_ADDR}/v1/pki/crl"
```

---

## Step 5 — Create PKI Roles

DistriDNS needs **three PKI roles** — one for each service. The role JSON configs are in `vault-config/`.

### 5a. etcd Role

The etcd role needs both `server_flag` and `client_flag` because etcd uses the same cert for peer mTLS and client connections.

```bash
vault write pki/roles/etcd \
  ttl="5m" \
  max_ttl="5m" \
  generate_lease=true \
  require_cn=true \
  use_csr_common_name=true \
  use_csr_sans=true \
  allow_any_name=true \
  allow_ip_sans=true \
  allow_localhost=true \
  enforce_hostnames=true \
  allow_wildcard_certificates=false \
  server_flag=true \
  client_flag=true \
  basic_constraints_valid_for_non_ca=false \
  key_type=rsa \
  key_bits=2048 \
  key_usage="DigitalSignature,KeyAgreement,KeyEncipherment"
```

### 5b. CoreDNS Role

CoreDNS only acts as a **TLS client** to etcd, so `server_flag=false`.

```bash
vault write pki/roles/coredns \
  ttl="5m" \
  max_ttl="5m" \
  generate_lease=true \
  require_cn=true \
  use_csr_common_name=true \
  use_csr_sans=true \
  allow_any_name=true \
  allow_ip_sans=true \
  allow_localhost=true \
  allow_wildcard_certificates=false \
  server_flag=false \
  client_flag=true \
  key_type=rsa \
  key_bits=2048
```

### 5c. vDNS API Role

The API server needs both flags — it serves HTTPS and connects to etcd as a client.

```bash
vault write pki/roles/vdns-api \
  ttl="5m" \
  max_ttl="5m" \
  generate_lease=true \
  require_cn=true \
  use_csr_common_name=true \
  use_csr_sans=true \
  allow_any_name=true \
  allow_ip_sans=true \
  allow_localhost=true \
  allow_wildcard_certificates=false \
  server_flag=true \
  client_flag=true \
  key_type=rsa \
  key_bits=2048
```

### Verify roles were created:

```bash
vault list pki/roles
```

Expected output:
```
Keys
----
coredns
etcd
vdns-api
```

---

## Step 6 — Write the Vault Policy

Create a policy that allows the Vault Agent to issue certificates from all three roles. Save this as `distridns-policy.hcl`:

```hcl
# Allow issuing certificates from the etcd PKI role
path "pki/issue/etcd" {
  capabilities = ["create", "update"]
}

# Allow issuing certificates from the coredns PKI role
path "pki/issue/coredns" {
  capabilities = ["create", "update"]
}

# Allow issuing certificates from the vdns-api PKI role
path "pki/issue/vdns-api" {
  capabilities = ["create", "update"]
}

# Allow reading PKI CA cert (for trust chain)
path "pki/cert/ca" {
  capabilities = ["read"]
}

# Allow token self-renewal (Vault Agent needs this)
path "auth/token/renew-self" {
  capabilities = ["update"]
}

path "auth/token/lookup-self" {
  capabilities = ["read"]
}
```

Write the policy to Vault:

```bash
vault policy write distridns distridns-policy.hcl
```

Verify:

```bash
vault policy read distridns
```

---

## Step 7 — Enable AppRole Auth

Enable the AppRole auth method (the Vault Agent on each node uses this to authenticate):

```bash
vault auth enable approle
```

---

## Step 8 — Create the AppRole & Extract Credentials

### 8a. Create the AppRole

```bash
vault write auth/approle/role/distridns \
  token_policies="distridns" \
  token_ttl=1h \
  token_max_ttl=4h \
  secret_id_ttl=0 \
  secret_id_num_uses=0 \
  token_num_uses=0
```

> **Key settings:**
> - `secret_id_ttl=0` — Secret ID never expires (the nodes need it persistently)
> - `secret_id_num_uses=0` — Unlimited uses (nodes re-authenticate on restart)
> - `token_ttl=1h` — Vault Agent auto-renews the token before expiry

### 8b. Get the Role ID

```bash
vault read -format=json auth/approle/role/distridns/role-id \
  | jq -r '.data.role_id'
```

Save the output — this is your `role_id`.

### 8c. Generate a Secret ID

```bash
vault write -format=json -f auth/approle/role/distridns/secret-id \
  | jq -r '.data.secret_id'
```

Save the output — this is your `secret_id`.

### 8d. Save credentials to files

```bash
# Save for Terraform/Butane to consume
vault read -format=json auth/approle/role/distridns/role-id \
  | jq -r '.data.role_id' > butane/files/role_id

vault write -format=json -f auth/approle/role/distridns/secret-id \
  | jq -r '.data.secret_id' > butane/files/secret_id
```

> **Security note:** In the final Terraform setup, these credentials will be injected into each node's Ignition config. The `secret_id` should be treated as a secret — don't commit it to git.

---

## Step 9 — Test Certificate Issuance

Before deploying, verify that the AppRole can actually issue certificates:

### 9a. Login with AppRole

```bash
ROLE_ID=$(cat butane/files/role_id)
SECRET_ID=$(cat butane/files/secret_id)

VAULT_TOKEN=$(vault write -format=json auth/approle/login \
  role_id="$ROLE_ID" \
  secret_id="$SECRET_ID" \
  | jq -r '.auth.client_token')

export VAULT_TOKEN
```

### 9b. Issue a test certificate from each role

```bash
# Test etcd cert
vault write -format=json pki/issue/etcd \
  common_name="etcd" \
  alt_names="etcd,localhost" \
  ip_sans="127.0.0.1" \
  | jq '.data | {certificate: .certificate[:64], private_key: .private_key[:64], issuing_ca: .issuing_ca[:64]}'

# Test coredns cert
vault write -format=json pki/issue/coredns \
  common_name="coredns" \
  alt_names="coredns,localhost" \
  ip_sans="127.0.0.1" \
  | jq '.data | {certificate: .certificate[:64], private_key: .private_key[:64], issuing_ca: .issuing_ca[:64]}'

# Test vdns-api cert
vault write -format=json pki/issue/vdns-api \
  common_name="vdns-api" \
  alt_names="vdns-api,localhost" \
  ip_sans="127.0.0.1" \
  | jq '.data | {certificate: .certificate[:64], private_key: .private_key[:64], issuing_ca: .issuing_ca[:64]}'
```

If all three return certificate data (truncated for readability), your Vault is ready. ✅

### 9c. If something fails

```bash
# Check the policy is correct
vault token capabilities pki/issue/etcd
# Should output: create, update

vault token capabilities pki/issue/coredns
vault token capabilities pki/issue/vdns-api
```

---

## Step 10 — Feed Credentials to Terraform

Once Vault is configured, you need two things for the Terraform deployment:

| Value | Where it goes | How it's used |
|---|---|---|
| `role_id` | → Terraform variable → Butane template → `/etc/vault/role_id` on each node | Vault Agent reads this to authenticate |
| `secret_id` | → Terraform variable → Butane template → `/etc/vault/secret_id` on each node | Vault Agent reads this to authenticate |
| `VAULT_ADDR` | → Butane template → `agent.hcl` on each node | Vault Agent connects to this address |
| `ca.crt` | → Butane template → `/etc/vault/certs/ca.crt` on each node | (Only if Vault uses TLS) |

In your `terraform.tfvars` or environment:

```hcl
vault_addr      = "http://<VAULT_IP>:8200"
vault_role_id   = "<role_id from step 8b>"
vault_secret_id = "<secret_id from step 8c>"
```

Terraform will embed these into the per-node Butane configs, compile them to Ignition JSON, and provision the EC2 instances. The Vault Agent on each node will auto-start and begin issuing certificates immediately.

---

## Quick Reference — All Commands

Copy-paste this entire block to configure Vault in one shot (replace placeholders first):

```bash
#!/usr/bin/env bash
set -euo pipefail

# ── Configuration ────────────────────────────────────────
export VAULT_ADDR="http://<VAULT_IP>:8200"
export VAULT_TOKEN="<root-or-admin-token>"

# ── 1. Enable PKI ───────────────────────────────────────
vault secrets enable pki
vault secrets tune -default-lease-ttl=168h -max-lease-ttl=87600h pki

# ── 2. Generate Root CA ─────────────────────────────────
vault write -format=json pki/root/generate/internal \
  common_name="DistriDNS Root CA" \
  ttl=87600h \
  key_type=rsa \
  key_bits=4096 \
  | jq -r '.data.certificate' > ca.crt

echo "✔ Root CA saved to ca.crt"

# ── 3. Configure URLs ───────────────────────────────────
vault write pki/config/urls \
  issuing_certificates="${VAULT_ADDR}/v1/pki/ca" \
  crl_distribution_points="${VAULT_ADDR}/v1/pki/crl"

# ── 4. Create PKI Roles ─────────────────────────────────
vault write pki/roles/etcd \
  ttl=5m max_ttl=5m generate_lease=true \
  require_cn=true use_csr_common_name=true use_csr_sans=true \
  allow_any_name=true allow_ip_sans=true allow_localhost=true \
  enforce_hostnames=true allow_wildcard_certificates=false \
  server_flag=true client_flag=true \
  basic_constraints_valid_for_non_ca=false \
  key_type=rsa key_bits=2048 \
  key_usage="DigitalSignature,KeyAgreement,KeyEncipherment"

vault write pki/roles/coredns \
  ttl=5m max_ttl=5m generate_lease=true \
  require_cn=true use_csr_common_name=true use_csr_sans=true \
  allow_any_name=true allow_ip_sans=true allow_localhost=true \
  allow_wildcard_certificates=false \
  server_flag=false client_flag=true \
  key_type=rsa key_bits=2048

vault write pki/roles/vdns-api \
  ttl=5m max_ttl=5m generate_lease=true \
  require_cn=true use_csr_common_name=true use_csr_sans=true \
  allow_any_name=true allow_ip_sans=true allow_localhost=true \
  allow_wildcard_certificates=false \
  server_flag=true client_flag=true \
  key_type=rsa key_bits=2048

echo "✔ PKI roles created: etcd, coredns, vdns-api"

# ── 5. Create Policy ────────────────────────────────────
vault policy write distridns - <<'EOF'
path "pki/issue/etcd" {
  capabilities = ["create", "update"]
}
path "pki/issue/coredns" {
  capabilities = ["create", "update"]
}
path "pki/issue/vdns-api" {
  capabilities = ["create", "update"]
}
path "pki/cert/ca" {
  capabilities = ["read"]
}
path "auth/token/renew-self" {
  capabilities = ["update"]
}
path "auth/token/lookup-self" {
  capabilities = ["read"]
}
EOF

echo "✔ Policy 'distridns' written"

# ── 6. Enable AppRole & Create Role ─────────────────────
vault auth enable approle 2>/dev/null || true

vault write auth/approle/role/distridns \
  token_policies="distridns" \
  token_ttl=1h \
  token_max_ttl=4h \
  secret_id_ttl=0 \
  secret_id_num_uses=0 \
  token_num_uses=0

# ── 7. Extract Credentials ──────────────────────────────
ROLE_ID=$(vault read -format=json auth/approle/role/distridns/role-id | jq -r '.data.role_id')
SECRET_ID=$(vault write -format=json -f auth/approle/role/distridns/secret-id | jq -r '.data.secret_id')

echo "$ROLE_ID"  > butane/files/role_id
echo "$SECRET_ID" > butane/files/secret_id

echo ""
echo "✔ Vault setup complete!"
echo "  role_id:   $ROLE_ID"
echo "  secret_id: $SECRET_ID"
echo "  ca.crt:    $(pwd)/ca.crt"
echo ""
echo "Next: Run 'terraform apply' to deploy the cluster."
```

---

## Troubleshooting

### Vault Agent won't authenticate

```bash
# Verify the AppRole exists
vault read auth/approle/role/distridns

# Verify the role_id matches
vault read auth/approle/role/distridns/role-id

# Test login manually
vault write auth/approle/login \
  role_id="$(cat butane/files/role_id)" \
  secret_id="$(cat butane/files/secret_id)"
```

### Certificate issuance fails with "permission denied"

The `distridns` policy is missing or doesn't cover the path being requested:

```bash
# Check what the token can do
vault token capabilities pki/issue/etcd
vault token capabilities pki/issue/coredns
vault token capabilities pki/issue/vdns-api

# Re-apply the policy if needed
vault policy write distridns distridns-policy.hcl
```

### Certs are issued but etcd won't start

Check that the IP SANs in the Vault Agent templates match the actual node IPs. The templates in `butane/files/vault-agent/templates/etcd-cert.tpl` hardcode:

```
ip_sans=172.31.16.10,172.31.32.10,172.31.0.10,127.0.0.1
```

If your VPC uses different CIDR ranges, update these IPs in all etcd templates (`etcd-cert.tpl`, `etcd-key.tpl`, `etcd-ca.tpl`).

### Vault is unreachable from nodes

- Ensure the Vault server's security group allows inbound TCP `8200` from the VPC CIDR
- Verify `agent.hcl` has the correct `vault { address = "..." }` value
- From a node: `curl -s http://<VAULT_IP>:8200/v1/sys/health`

### SELinux denials on cert files

If you see `avc: denied` in the journal, the cert rotation service should handle this, but you can manually fix:

```bash
restorecon -R /etc/etcd/certs /etc/coredns/certs /etc/vdns-rest-api/certs
```

---

## What Happens After Vault Setup

```
You (this guide)          Terraform                    Nodes (automatic)
─────────────────         ──────────                   ─────────────────
                          
1. Configure Vault   →   2. terraform apply       →   3. Boot Fedora CoreOS
   - PKI engine              - Create VPC               - Vault Agent starts
   - 3 roles                 - Create subnets            - Auth via AppRole
   - Policy                  - Provision 3 EC2s          - Issue certs
   - AppRole                 - Inject Ignition           - etcd cluster forms
   - Extract creds           - Pass role_id/secret_id    - CoreDNS starts
                                                         - API starts
                                                         - DNS is live ✅
```

Your Vault is now the **root of trust** for the entire DistriDNS cluster. Every TLS certificate in the system is issued by Vault and automatically rotated every 5 minutes.

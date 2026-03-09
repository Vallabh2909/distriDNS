#!/bin/bash
# =============================================================================
# setup-pki.sh
# Sets up Vault PKI for DistriDNS:
#   1. Enable Root CA (pki/)
#   2. Enable Intermediate CA (pki_int/)
#   3. Sign Intermediate CA with Root CA
#   4. Create PKI roles: etcd, coredns, vdns-api
#   5. Create pki-issue policy
#   6. Enable AppRole auth
#   7. Create ONE shared AppRole role for all DistriDNS nodes
#   8. Save single role_id + secret_id (same for all nodes)
#   9. Save root CA + intermediate CA certs
#
# All DistriDNS nodes share the same role_id and secret_id.
# They all have identical permissions (pki-issue policy) so
# there is no security benefit to per-node credentials.
# Adding more nodes later? Just copy the same credentials.
#
# Prerequisites:
#   - Vault is initialized, unsealed, and running
#   - VAULT_ADDR and VAULT_CACERT are set
#   - Root token is available
#
# Usage:
#   export VAULT_ADDR=https://10.10.1.94:8200
#   export VAULT_CACERT=/opt/vault/tls/vault.crt
#   export VAULT_TOKEN=hvs.xxxx   # root token
#   bash setup-pki.sh
# =============================================================================

set -euo pipefail

# ─────────────────────────────────────────────
# Colours for output
# ─────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log()     { echo -e "${GREEN}[✓]${NC} $1"; }
info()    { echo -e "${BLUE}[→]${NC} $1"; }
warn()    { echo -e "${YELLOW}[!]${NC} $1"; }
error()   { echo -e "${RED}[✗]${NC} $1"; exit 1; }
section() { echo -e "\n${BLUE}══════════════════════════════════════════${NC}"; echo -e "${BLUE}  $1${NC}"; echo -e "${BLUE}══════════════════════════════════════════${NC}"; }

# ─────────────────────────────────────────────
# Preflight checks
# ─────────────────────────────────────────────
section "Preflight Checks"

[ -z "${VAULT_ADDR:-}" ]   && error "VAULT_ADDR is not set. Export it first."
[ -z "${VAULT_CACERT:-}" ] && error "VAULT_CACERT is not set. Export it first."
[ -z "${VAULT_TOKEN:-}" ]  && error "VAULT_TOKEN is not set. Export your root token first."

# Check required tools
for tool in vault jq; do
  command -v $tool > /dev/null 2>&1 || error "Required tool not found: $tool"
done
log "Required tools found: vault, jq"

info "Vault address: ${VAULT_ADDR}"
info "CA cert:       ${VAULT_CACERT}"

STATUS=$(vault status -format=json 2>/dev/null) || error "Cannot reach Vault at ${VAULT_ADDR}"
SEALED=$(echo "${STATUS}" | jq -r '.sealed')
INITIALIZED=$(echo "${STATUS}" | jq -r '.initialized')

[ "${INITIALIZED}" = "false" ] && error "Vault is not initialized. Run vault operator init first."
[ "${SEALED}" = "true" ]       && error "Vault is sealed. Run vault operator unseal first."

log "Vault is reachable, initialized, and unsealed."

vault token lookup > /dev/null 2>&1 || error "VAULT_TOKEN is invalid or expired."
log "Root token is valid."

CREDS_DIR="./distridns-credentials"
mkdir -p "${CREDS_DIR}"
chmod 700 "${CREDS_DIR}"

# ─────────────────────────────────────────────
# Step 1: Root CA
# ─────────────────────────────────────────────
section "Step 1: Root CA (pki/)"

if vault secrets list -format=json | jq -e 'has("pki/")' > /dev/null 2>&1; then
  warn "PKI engine already enabled at pki/ — skipping mount"
else
  vault secrets enable \
    -path=pki \
    -max-lease-ttl=87600h \
    pki
  log "PKI engine enabled at pki/"
fi

if vault read pki/cert/ca > /dev/null 2>&1; then
  warn "Root CA already exists — skipping generation"
else
  vault write pki/root/generate/internal \
    common_name="distridns-root-ca" \
    ttl="87600h" \
    key_type="rsa" \
    key_bits=4096
  log "Root CA generated (10 year TTL)"
fi

vault write pki/config/urls \
  issuing_certificates="${VAULT_ADDR}/v1/pki/ca" \
  crl_distribution_points="${VAULT_ADDR}/v1/pki/crl"
log "Root CA URLs configured"

vault read -field=certificate pki/cert/ca > "${CREDS_DIR}/root-ca.crt"
chmod 644 "${CREDS_DIR}/root-ca.crt"
log "Root CA cert saved → ${CREDS_DIR}/root-ca.crt"

# ─────────────────────────────────────────────
# Step 2: Intermediate CA
# ─────────────────────────────────────────────
section "Step 2: Intermediate CA (pki_int/)"

if vault secrets list -format=json | jq -e 'has("pki_int/")' > /dev/null 2>&1; then
  warn "PKI engine already enabled at pki_int/ — skipping mount"
else
  vault secrets enable \
    -path=pki_int \
    -max-lease-ttl=26280h \
    pki
  log "PKI engine enabled at pki_int/"
fi

if vault read pki_int/cert/ca > /dev/null 2>&1; then
  warn "Intermediate CA already signed — skipping generation"
else
  info "Generating Intermediate CA CSR..."
  vault write -format=json pki_int/intermediate/generate/internal \
    common_name="distridns-intermediate-ca" \
    ttl="26280h" \
    key_type="rsa" \
    key_bits=4096 \
    | jq -r '.data.csr' \
    > /tmp/pki_int.csr
  log "Intermediate CA CSR generated"

  info "Signing Intermediate CA with Root CA..."
  vault write -format=json pki/root/sign-intermediate \
    csr=@/tmp/pki_int.csr \
    common_name="distridns-intermediate-ca" \
    ttl="26280h" \
    | jq -r '.data.certificate' \
    > /tmp/pki_int_signed.crt
  log "Intermediate CA signed by Root CA"

  vault write pki_int/intermediate/set-signed \
    certificate=@/tmp/pki_int_signed.crt
  log "Intermediate CA activated"

  rm -f /tmp/pki_int.csr /tmp/pki_int_signed.crt
fi

vault write pki_int/config/urls \
  issuing_certificates="${VAULT_ADDR}/v1/pki_int/ca" \
  crl_distribution_points="${VAULT_ADDR}/v1/pki_int/crl"
log "Intermediate CA URLs configured"

vault read -field=certificate pki_int/cert/ca > "${CREDS_DIR}/intermediate-ca.crt"
chmod 644 "${CREDS_DIR}/intermediate-ca.crt"
log "Intermediate CA cert saved → ${CREDS_DIR}/intermediate-ca.crt"

# ─────────────────────────────────────────────
# Step 3: PKI Roles
# ─────────────────────────────────────────────
section "Step 3: PKI Roles (etcd, coredns, vdns-api)"

vault write pki_int/roles/etcd \
  allowed_domains="vdns.internal" \
  allow_subdomains=true \
  allow_any_name=true \
  allow_ip_sans=true \
  allow_localhost=true \
  server_flag=true \
  client_flag=true \
  key_type="rsa" \
  key_bits=2048 \
  max_ttl="1h" \
  ttl="1h" \
  generate_lease=true
log "PKI role created: etcd (server+client, 1h TTL)"

vault write pki_int/roles/coredns \
  allowed_domains="vdns.internal" \
  allow_subdomains=true \
  allow_any_name=true \
  allow_ip_sans=true \
  allow_localhost=true \
  server_flag=false \
  client_flag=true \
  key_type="rsa" \
  key_bits=2048 \
  max_ttl="1h" \
  ttl="1h" \
  generate_lease=true
log "PKI role created: coredns (client only, 1h TTL)"

vault write pki_int/roles/vdns-api \
  allowed_domains="vdns.internal" \
  allow_subdomains=true \
  allow_any_name=true \
  allow_ip_sans=true \
  allow_localhost=true \
  server_flag=true \
  client_flag=true \
  key_type="rsa" \
  key_bits=2048 \
  max_ttl="1h" \
  ttl="1h" \
  generate_lease=true
log "PKI role created: vdns-api (server+client, 1h TTL)"

# ─────────────────────────────────────────────
# Step 4: Policy
# ─────────────────────────────────────────────
section "Step 4: pki-issue Policy"

vault policy write pki-issue - << 'POLICY'
path "pki_int/issue/etcd" {
  capabilities = ["create", "update"]
}
path "pki_int/issue/coredns" {
  capabilities = ["create", "update"]
}
path "pki_int/issue/vdns-api" {
  capabilities = ["create", "update"]
}
path "pki_int/cert/ca" {
  capabilities = ["read"]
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
POLICY

log "Policy created: pki-issue"

# ─────────────────────────────────────────────
# Step 5: AppRole Auth
# ─────────────────────────────────────────────
section "Step 5: AppRole Auth Method"

if vault auth list -format=json | jq -e 'has("approle/")' > /dev/null 2>&1; then
  warn "AppRole already enabled — skipping"
else
  vault auth enable approle
  log "AppRole auth method enabled"
fi

# ─────────────────────────────────────────────
# Step 6: Single shared AppRole for all nodes
# ─────────────────────────────────────────────
section "Step 6: Shared AppRole Role (distridns-node)"

vault write auth/approle/role/distridns-node \
  token_policies="pki-issue" \
  token_ttl="1h" \
  token_max_ttl="4h" \
  secret_id_ttl="0" \
  secret_id_num_uses="0"
log "AppRole role created: distridns-node"

# ─────────────────────────────────────────────
# Step 7: Save shared credentials
# ─────────────────────────────────────────────
section "Step 7: Saving Shared AppRole Credentials"

ROLE_ID=$(vault read -field=role_id auth/approle/role/distridns-node/role-id)
SECRET_ID=$(vault write -field=secret_id -f auth/approle/role/distridns-node/secret-id)

echo "${ROLE_ID}"   > "${CREDS_DIR}/role_id"
echo "${SECRET_ID}" > "${CREDS_DIR}/secret_id"
chmod 600 "${CREDS_DIR}/role_id"
chmod 600 "${CREDS_DIR}/secret_id"

log "Shared credentials saved:"
info "  role_id:   ${ROLE_ID}"
info "  secret_id: ${SECRET_ID}"

# ─────────────────────────────────────────────
# Done
# ─────────────────────────────────────────────
section "Setup Complete"

echo ""
echo -e "${GREEN}DistriDNS PKI setup complete!${NC}"
echo ""
echo "Files saved to ${CREDS_DIR}/:"
ls -la "${CREDS_DIR}/"
echo ""
echo -e "${YELLOW}These same credentials go on EVERY DistriDNS node:${NC}"
echo "  /etc/vault/role_id   ← copy ${CREDS_DIR}/role_id here"
echo "  /etc/vault/secret_id ← copy ${CREDS_DIR}/secret_id here"
echo ""
echo -e "${YELLOW}Update your vault-agent.hcl to point to pki_int:${NC}"
echo '  {{ with secret "pki_int/issue/etcd" "common_name=etcd-1.vdns.internal" }}'
echo '  {{ with secret "pki_int/issue/coredns" "common_name=coredns.vdns.internal" }}'
echo '  {{ with secret "pki_int/issue/vdns-api" "common_name=vdns-api.vdns.internal" }}'
echo ""
echo -e "${YELLOW}Distribute CA certs to every node trust store:${NC}"
echo "  ${CREDS_DIR}/root-ca.crt          → /usr/local/share/ca-certificates/"
echo "  ${CREDS_DIR}/intermediate-ca.crt  → /usr/local/share/ca-certificates/"
echo "  update-ca-certificates"
echo ""
echo -e "${RED}IMPORTANT: Revoke root token after confirming everything works:${NC}"
echo "  vault token revoke \${VAULT_TOKEN}"
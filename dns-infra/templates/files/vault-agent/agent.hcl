pid_file = "/tmp/vault-agent.pid"

template_config {
  exit_on_retry_failure          = false
  static_secret_render_interval  = "2m"
}

vault {
  address = "${VAULT_ADDR}"
  ca_cert = "/etc/vault/vault-ca.crt"
}

auto_auth {
  method "approle" {
    mount_path = "auth/approle"
    config = {
      role_id_file_path  = "/etc/vault/role_id"
      secret_id_file_path = "/etc/vault/secret_id"
      remove_secret_id_file_after_reading = false
    }
  }
  sink "file" { config = { path = "/tmp/vault-token" } }
}

// etcd certs
template {
  source      = "/etc/vault/templates/etcd-cert.tpl"
  destination = "/etc/etcd/certs/next/tls.crt"
}
template {
  source      = "/etc/vault/templates/etcd-key.tpl"
  destination = "/etc/etcd/certs/next/tls.key"
}
template {
  source      = "/etc/vault/templates/etcd-ca.tpl"
  destination = "/etc/etcd/certs/next/ca.crt"
}

// coredns certs
template {
  source      = "/etc/vault/templates/coredns-cert.tpl"
  destination = "/etc/coredns/certs/next/tls.crt"
}
template {
  source      = "/etc/vault/templates/coredns-key.tpl"
  destination = "/etc/coredns/certs/next/tls.key"
}
template {
  source      = "/etc/vault/templates/coredns-ca.tpl"
  destination = "/etc/coredns/certs/next/ca.crt"
}

// vdns-api certs
template {
  source      = "/etc/vault/templates/vdns-api-cert.tpl"
  destination = "/etc/vdns-rest-api/certs/next/tls.crt"
}
template {
  source      = "/etc/vault/templates/vdns-api-key.tpl"
  destination = "/etc/vdns-rest-api/certs/next/tls.key"
}
template {
  source      = "/etc/vault/templates/vdns-api-ca.tpl"
  destination = "/etc/vdns-rest-api/certs/next/ca.crt"
}

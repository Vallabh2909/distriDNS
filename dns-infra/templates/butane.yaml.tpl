variant: fcos
version: 1.6.0

passwd:
  users:
    - name: core
      groups: [wheel]
      ssh_authorized_keys:
        - ${SSH_PUBKEY}

storage:
  directories:
    - path: /etc/vault
      mode: 0755
    - path: /etc/vault/certs
      mode: 0755
    - path: /etc/vault/templates
      mode: 0755
    - path: /etc/etcd/data
      mode: 0755
    - path: /etc/containers/systemd
      mode: 0755
    - path: /etc/etcd/certs
      mode: 0755
      user:
        id: 0
      group:
        id: 0
    - path: /etc/etcd/certs/next
      mode: 0750
      user:
        id: 100
      group:
        id: 100
    - path: /etc/coredns/certs
      mode: 0755
      user:
        id: 100
      group:
        id: 100
    - path: /etc/coredns/certs/next
      mode: 0750
      user:
        id: 100
      group:
        id: 100
    - path: /etc/vdns-rest-api/certs
      mode: 0755
    - path: /etc/vdns-rest-api/certs/next
      mode: 0750
      user:
        id: 100
      group:
        id: 100

  files:
    # ── Vault AppRole Creds ──────────────────────
    - path: /etc/vault/role_id
      mode: 0444
      user:
        id: 100
      group:
        id: 100
      contents:
        inline: ${ROLE_ID}

    - path: /etc/vault/secret_id
      mode: 0400
      user:
        id: 100
      group:
        id: 100
      contents:
        inline: ${SECRET_ID}

    # ── Vault TLS CA Cert ──────────────────────────
    - path: /etc/vault/vault-ca.crt
      mode: 0644
      contents:
        local: files/vault-ca.crt

    # ── Vault Agent Config ───────────────────────
    - path: /etc/vault/agent.hcl
      mode: 0644
      contents:
        local: files/vault-agent/agent.hcl

    # ── etcd Cert Templates ──────────────────────
    - path: /etc/vault/templates/etcd-cert.tpl
      mode: 0644
      contents:
        local: files/vault-agent/templates/etcd-cert.tpl

    - path: /etc/vault/templates/etcd-key.tpl
      mode: 0644
      contents:
        local: files/vault-agent/templates/etcd-key.tpl

    - path: /etc/vault/templates/etcd-ca.tpl
      mode: 0644
      contents:
        local: files/vault-agent/templates/etcd-ca.tpl

    # ── CoreDNS Cert Templates ───────────────────
    - path: /etc/vault/templates/coredns-cert.tpl
      mode: 0644
      contents:
        local: files/vault-agent/templates/coredns-cert.tpl

    - path: /etc/vault/templates/coredns-key.tpl
      mode: 0644
      contents:
        local: files/vault-agent/templates/coredns-key.tpl

    - path: /etc/vault/templates/coredns-ca.tpl
      mode: 0644
      contents:
        local: files/vault-agent/templates/coredns-ca.tpl

    # ── vDNS API Cert Templates ──────────────────
    - path: /etc/vault/templates/vdns-api-cert.tpl
      mode: 0644
      contents:
        local: files/vault-agent/templates/vdns-api-cert.tpl

    - path: /etc/vault/templates/vdns-api-key.tpl
      mode: 0644
      contents:
        local: files/vault-agent/templates/vdns-api-key.tpl

    - path: /etc/vault/templates/vdns-api-ca.tpl
      mode: 0644
      contents:
        local: files/vault-agent/templates/vdns-api-ca.tpl

    # ── CoreDNS Corefile ─────────────────────────
    - path: /etc/coredns/Corefile
      mode: 0644
      contents:
        local: files/Corefile

    # ── Quadlets ─────────────────────────────────
    - path: /etc/containers/systemd/vault-agent.container
      mode: 0644
      contents:
        local: files/vault-agent.container

    - path: /etc/containers/systemd/etcd.container
      mode: 0644
      contents:
        local: files/etcd.container

    - path: /etc/containers/systemd/coredns.container
      mode: 0644
      contents:
        local: files/coredns.container

    - path: /etc/containers/systemd/vdns-rest-api.container
      mode: 0644
      contents:
        local: files/vdns-rest-api.container

    # ── DNS resolver ─────────────────────────────
    - path: /etc/resolv.conf
      overwrite: true
      mode: 0644
      contents:
        inline: |
          nameserver 127.0.0.1
          nameserver 8.8.8.8

systemd:
  units:
    # ── etcd cert rotation ───────────────────────
    - name: etcd-cert-rotate.path
      enabled: true
      contents_local: files/systemd/etcd-cert-rotate.path

    - name: etcd-cert-rotate.service
      enabled: false
      contents_local: files/systemd/etcd-cert-rotate.service

    - name: reconcile-etcd-certs-labels.service
      enabled: true
      contents_local: files/systemd/reconcile-etcd-certs-labels.service

    # ── CoreDNS cert rotation ────────────────────
    - name: coredns-cert-rotate.path
      enabled: true
      contents_local: files/systemd/coredns-cert-rotate.path

    - name: coredns-cert-rotate.service
      enabled: false
      contents_local: files/systemd/coredns-cert-rotate.service

    - name: reconcile-coredns-certs-labels.service
      enabled: true
      contents_local: files/systemd/reconcile-coredns-certs-labels.service

    # ── vDNS API cert rotation ───────────────────
    - name: vdns-api-cert-rotate.path
      enabled: true
      contents_local: files/systemd/vdns-api-cert-rotate.path

    - name: vdns-api-cert-rotate.service
      enabled: false
      contents_local: files/systemd/vdns-api-cert-rotate.service

    - name: reconcile-vdns-api-certs-labels.service
      enabled: true
      contents_local: files/systemd/reconcile-vdns-api-certs-labels.service

    # ── Disable systemd-resolved ─────────────────
    - name: systemd-resolved.service
      enabled: false
      mask: true
      dropins:
        - name: disable-resolved.conf
          contents_local: files/systemd/dropins/disable-resolved.conf

    - name: NetworkManager.service
      dropins:
        - name: unmanaged-dns.conf
          contents_local: files/systemd/dropins/unmanaged-dns.conf

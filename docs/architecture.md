# DistriDNS — Architecture

> A **distributed, secure DNS infrastructure** for internal networks, running on **Fedora CoreOS** with automatic TLS certificate management via HashiCorp Vault.

---

## High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                        Vault Server (172.31.2.84:8200)                      │
│                         PKI Secrets Engine + AppRole                         │
└──────────┬──────────────────────┬──────────────────────┬────────────────────┘
           │                      │                      │
    ┌──────▼──────┐        ┌──────▼──────┐        ┌──────▼──────┐
    │   Node 1    │        │   Node 2    │        │   Node 3    │
    │ 172.31.16.10│        │ 172.31.32.10│        │ 172.31.0.10 │
    │             │        │             │        │             │
    │ Vault Agent │        │ Vault Agent │        │ Vault Agent │
    │     ↓       │        │     ↓       │        │     ↓       │
    │  etcd-1     │◄──────►│  etcd-2     │◄──────►│  etcd-3     │
    │  (mTLS)     │ peer   │  (mTLS)     │ peer   │  (mTLS)     │
    │     ↑       │  TLS   │     ↑       │  TLS   │     ↑       │
    │  CoreDNS    │        │  CoreDNS    │        │  CoreDNS    │
    │  vDNS API   │        │  vDNS API   │        │  vDNS API   │
    └─────────────┘        └─────────────┘        └─────────────┘
```

Each node runs **4 containers** as Podman Quadlets (systemd-managed):

1. **Vault Agent** — Authenticates to Vault, renders TLS certs for all services
2. **etcd** — Distributed KV store (DNS record backend)
3. **CoreDNS** — DNS server reading from etcd
4. **vDNS REST API** — HTTP API for DNS record management

---

## Core Components

### 1. etcd Cluster (3-Node)

| Node    | IP              | Peer Port | Client Port |
|---------|-----------------|-----------|-------------|
| etcd-1  | `172.31.16.10`  | 2380      | 2379        |
| etcd-2  | `172.31.32.10`  | 2380      | 2379        |
| etcd-3  | `172.31.0.10`   | 2380      | 2379        |

- **Image**: `quay.io/coreos/etcd:v3.5.14`
- **mTLS everywhere**: both peer-to-peer and client-to-server require cert auth (`--client-cert-auth=true`, `--peer-client-cert-auth=true`)
- Data stored at `/etcd-data` inside the container, mapped to `/etc/etcd/data` on the host
- DNS records stored under the `/skydns/` prefix in CoreDNS's SkyDNS-compatible format
- Cluster token: `etcd-cluster-vpc`

### 2. CoreDNS

- **Image**: `docker.io/coredns/coredns:1.13.2`
- Reads records from the local etcd via the **etcd plugin** at `https://127.0.0.1:2379`
- Uses TLS client certs (from Vault) to authenticate to etcd
- Corefile path prefix: `/skydns`
- Plugins enabled: `log`, `errors`, `health`, `ready`, `cache 30`, `reload`
- Each node resolves DNS via itself (`nameserver 127.0.0.1` in `/etc/resolv.conf`), with `8.8.8.8` as fallback
- `systemd-resolved` is **disabled and masked** to avoid port 53 conflicts

### 3. Vault Agent (Per Node)

- **Image**: `docker.io/hashicorp/vault:1.21.1`
- Authenticates via **AppRole** (`role_id` + `secret_id` baked into the Ignition config)
- Connects to the central Vault server at `http://172.31.2.84:8200`
- Runs as user/group `100:100` with `IPC_LOCK`, `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETFCAP` capabilities
- Renders TLS certificates for **three** services using Go templates:

| Service       | Vault PKI Role    | Cert Output Directory            |
|---------------|-------------------|----------------------------------|
| etcd          | `pki/issue/etcd`  | `/etc/etcd/certs/next/`          |
| CoreDNS       | `pki/issue/coredns` | `/etc/coredns/certs/next/`     |
| vDNS REST API | `pki/issue/vdns-api` | `/etc/vdns-rest-api/certs/next/` |

Each template renders: `tls.crt`, `tls.key`, `ca.crt`

### 4. vDNS REST API Server

- **Image**: `docker.io/vallabh1421/vdns-api:v1.0.0` (custom Go binary)
- REST API on port **8000** for managing DNS records in etcd
- Authenticates to etcd with mTLS (uses Vault-issued certs)
- Supports CRUD operations on DNS records in CoreDNS-compatible format

**API Endpoints:**

| Method | Endpoint                | Description              |
|--------|-------------------------|--------------------------|
| GET    | `/api/records`          | List all DNS records     |
| POST   | `/api/records`          | Create a new record      |
| GET    | `/api/records/{domain}` | Get records for a domain |
| PUT    | `/api/records/{domain}` | Update a domain record   |
| DELETE | `/api/records/{domain}` | Delete a domain record   |
| GET    | `/health`               | Health check (etcd conn) |

---

## Certificate Rotation — Zero-Downtime Hot Reload

```
Vault Agent                Filesystem               systemd              Service
    │                          │                        │                    │
    │  Render new certs ──►    │  /certs/next/           │                    │
    │                          │                        │                    │
    │                          │  PathChanged ──────►   │                    │
    │                          │                        │                    │
    │                          │  ◄── chown 100:100     │                    │
    │                          │  ◄── chmod 750         │                    │
    │                          │  ◄── restorecon        │                    │
    │                          │  ◄── ln -sfn next→live │                    │
    │                          │                        │                    │
    │                          │                        │  restart ──────►   │
```

For each service (etcd, CoreDNS, vDNS API), there are three systemd units:

1. **`*-cert-rotate.path`** — Watches `/etc/<svc>/certs/next/tls.crt`, `tls.key`, `ca.crt` for changes
2. **`*-cert-rotate.service`** — On trigger: fixes ownership (`100:100`), permissions (`750`), SELinux labels, symlinks `next/` → `live/`, and restarts the service
3. **`reconcile-*-certs-labels.service`** — Runs at boot to ensure SELinux labels are correct before any service starts

> **Note:** Certificates have a **5-minute TTL** (both `ttl` and `max_ttl` set to `"5m"` in Vault PKI role configs). Vault Agent continuously re-renders certs before expiry, and the path watchers handle rotation automatically.

---

## Deployment Platform

### Fedora CoreOS + Butane/Ignition

- **OS**: Fedora CoreOS — immutable, auto-updating, minimal attack surface
- **Provisioning**: Butane YAML → compiled to Ignition JSON (`.ign`)
- **Container runtime**: Podman (via systemd Quadlets — `.container` files in `/etc/containers/systemd/`)
- Node-specific ignition files: `a.ign`, `b.ign`, `c.ign` for the 3 nodes
- `scripts/build-node.sh` renders the Butane template, validates YAML, and compiles to Ignition

### What Butane/Ignition provisions on each node:

| Category           | Items                                                                 |
|--------------------|-----------------------------------------------------------------------|
| **Directories**    | `/etc/vault/`, `/etc/etcd/certs/`, `/etc/coredns/certs/`, `/etc/vdns-rest-api/certs/` |
| **Files**          | AppRole creds, Vault agent config, cert templates, Corefile, Quadlet containers |
| **Systemd units**  | Cert rotation watchers, SELinux reconcilers, resolved disablement     |
| **Networking**     | `resolv.conf` → `127.0.0.1`, systemd-resolved masked                 |

---

## Vault PKI Configuration

### PKI Roles

| Role       | `server_flag` | `client_flag` | Purpose                       |
|------------|:-------------:|:-------------:|-------------------------------|
| `etcd`     | ✅            | ✅            | etcd peer + client mTLS       |
| `coredns`  | ❌            | ✅            | CoreDNS as TLS client to etcd |
| `vdns-api` | ✅            | ✅            | API server + etcd client      |

All roles: RSA 2048-bit keys, 5-minute TTL, `allow_any_name`, `allow_ip_sans`, `allow_localhost`

### Auth Method

- **AppRole**: Each node gets a `role_id` and `secret_id` baked into the Ignition config
- Vault Agent uses these to auto-authenticate and obtain a renewable token for continuous cert issuance

---

## Boot Sequence (Per Node)

```
1. Fedora CoreOS boots, Ignition provisions all files/dirs/systemd units
2. restorecon runs on all cert directories (SELinux labels)
3. vault-agent.service starts (after network-online.target)
4. Vault Agent authenticates via AppRole → gets Vault token
5. Vault Agent renders certs to /certs/next/ for etcd, CoreDNS, vDNS API
6. systemd PathWatch triggers cert-rotate services
7. cert-rotate: chown → chmod → restorecon → symlink next → live
8. etcd.service starts (ConditionPathExists on /certs/live/*)
9. etcd joins the cluster, performs peer mTLS handshake
10. coredns.service starts (After=etcd.service vault-agent.service)
11. CoreDNS connects to local etcd via TLS client certs
12. vdns-rest-api.service starts (After=etcd.service)
13. vDNS API connects to local etcd via TLS client certs
14. DNS is live — node resolves via 127.0.0.1:53
```

---

## Security Design

| Layer                  | Mechanism                                                    |
|------------------------|--------------------------------------------------------------|
| **OS**                 | Fedora CoreOS — immutable, SELinux enforcing, auto-updates   |
| **Container isolation**| Podman rootless (uid 100), minimal capabilities              |
| **etcd comms**         | mTLS for both peer and client connections                    |
| **CoreDNS ↔ etcd**     | TLS client certificates                                     |
| **API ↔ etcd**         | TLS client certificates                                     |
| **Certificate lifecycle** | 5-min TTL, auto-rotated by Vault Agent                    |
| **Secrets at rest**    | AppRole creds provisioned via Ignition (one-time)            |
| **DNS resolution**     | Local CoreDNS (`127.0.0.1`), systemd-resolved disabled      |
| **SELinux**            | `restorecon` on all cert directories at boot and on rotation |

---

## Network Topology

The three nodes sit in a VPC across three subnets:

- `172.31.16.0/20` — Node 1
- `172.31.32.0/20` — Node 2
- `172.31.0.0/20` — Node 3

All containers run with `Network=host` — no container networking overhead, direct access to host IPs. The Vault server is at `172.31.2.84:8200` (HTTP, internal network only).

---

## Project Structure

```
DistriDNS/
├── api/                    # vDNS REST API source (Go) — Docker image build
│   ├── server.go           # Full REST API: CRUD DNS records in etcd
│   ├── Dockerfile
│   └── go.mod / go.sum
├── api-server/             # Alternate/development API server
│   └── main.go
├── butane/                 # Butane configs → Ignition provisioning
│   ├── final.yaml          # Main Butane config (all services)
│   ├── node.yaml           # Minimal node config (Vault Agent only)
│   ├── a.ign, b.ign, c.ign # Pre-compiled Ignition for 3 nodes
│   └── files/              # Embedded files
│       ├── Corefile                    # CoreDNS config
│       ├── vault-agent.container       # Vault Agent Quadlet
│       ├── coredns.container           # CoreDNS Quadlet
│       ├── etcd-{1,2,3}.container      # Per-node etcd Quadlets
│       ├── vdns-rest-api.container     # vDNS API Quadlet
│       └── vault-agent/
│           ├── agent.hcl               # Vault Agent config
│           └── templates/              # Cert rendering templates
│               ├── etcd-{cert,key,ca}.tpl
│               ├── coredns-{cert,key,ca}.tpl
│               └── vdns-api-{cert,key,ca}.tpl
├── cli/                    # CLI tool (Go + Cobra) for cluster management
│   ├── main.go
│   ├── config.yaml         # Cluster / perf-test / migration / backup config
│   └── cmd/                # Subcommands: perf-test, migrate, generate
├── vault/                  # Vault policies and PKI setup
│   ├── policies/           # HCL policy files
│   └── pki/                # CA config and role definitions
├── vault-config/           # PKI role JSON definitions
│   ├── etcd.json
│   ├── coredns.json
│   └── vdns-api.json
├── terraform/              # Infrastructure as Code (scaffolded)
├── scripts/                # Build & operational scripts
│   ├── build-node.sh       # Render Butane → Ignition
│   └── render-ignition.sh
└── docs/                   # Documentation
    ├── architecture.md     # This file
    ├── boot-sequence.md
    ├── cert-rotation.md
    └── etcd-backup.md
```

---

## CLI Tool

The CLI (`cli/`) is a Go Cobra application with subcommands:

| Command     | Purpose                                                        |
|-------------|----------------------------------------------------------------|
| `perf-test` | Run DNS performance benchmarks (baseline/load/stress scenarios)|
| `migrate`   | Migrate DNS records between clusters (source → target etcd)   |
| `generate`  | Generate Butane/Ignition configs from templates                |

Configuration via `cli/config.yaml` supporting 3 or 5 node topologies, S3/local backups, Prometheus monitoring, and Terraform integration.

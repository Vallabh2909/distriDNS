# DistriDNS IP Allocation Plan

> All infrastructure lives in a single VPC `10.0.0.0/16` (~65,534 usable IPs).

---

## Subnet Layout

| Subnet | CIDR | AZ | Purpose |
|---|---|---|---|
| Public-A | `10.0.1.0/24` | `{region}a` | DNS nodes + Vault server |
| Public-B | `10.0.2.0/24` | `{region}b` | DNS nodes |
| Public-C | `10.0.3.0/24` | `{region}c` | DNS nodes |

> AWS reserves `.0` (network), `.1` (gateway), `.2` (DNS), `.3` (future), `.255` (broadcast) in each subnet.

---

## Reserved IP Addresses

### Vault Server (always in Subnet-A)

| Service | IP | Subnet |
|---|---|---|
| Vault | `10.0.1.5` | Public-A |

### DNS Cluster Nodes

IPs are reserved starting at `.10` in each subnet. Nodes are distributed evenly across AZs.

#### 3-Node Cluster

| Node | IP | AZ | Subnet |
|---|---|---|---|
| node-1 | `10.0.1.10` | a | Public-A |
| node-2 | `10.0.2.10` | b | Public-B |
| node-3 | `10.0.3.10` | c | Public-C |

#### 5-Node Cluster

| Node | IP | AZ | Subnet |
|---|---|---|---|
| node-1 | `10.0.1.10` | a | Public-A |
| node-2 | `10.0.1.11` | a | Public-A |
| node-3 | `10.0.2.10` | b | Public-B |
| node-4 | `10.0.2.11` | b | Public-B |
| node-5 | `10.0.3.10` | c | Public-C |

#### 7-Node Cluster

| Node | IP | AZ | Subnet |
|---|---|---|---|
| node-1 | `10.0.1.10` | a | Public-A |
| node-2 | `10.0.1.11` | a | Public-A |
| node-3 | `10.0.1.12` | a | Public-A |
| node-4 | `10.0.2.10` | b | Public-B |
| node-5 | `10.0.2.11` | b | Public-B |
| node-6 | `10.0.3.10` | c | Public-C |
| node-7 | `10.0.3.11` | c | Public-C |

---

## Port Allocations

| Port | Protocol | Service | Access |
|---|---|---|---|
| 22 | TCP | SSH | Admin only |
| 53 | TCP/UDP | CoreDNS | VPC internal |
| 2379 | TCP | etcd client | VPC internal |
| 2380 | TCP | etcd peer | VPC internal |
| 8000 | TCP | vDNS REST API | VPC internal |
| 8200 | TCP | Vault | VPC internal |

---

## AZ Distribution Formula

Nodes are spread as evenly as possible:

```
3 nodes → 1-1-1 (AZ-a, AZ-b, AZ-c)
5 nodes → 2-2-1 (AZ-a, AZ-b, AZ-c)
7 nodes → 3-2-2 (AZ-a, AZ-b, AZ-c)
```

This guarantees at least 1 node per AZ for fault tolerance.

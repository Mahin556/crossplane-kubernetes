# 002 — Production-Style 3-Tier AWS VPC Setup (Crossplane)

This example provisions a multi-AZ, 3-tier AWS Virtual Private Cloud (`platform-vpc`) in `us-east-1` using Crossplane (`upbound/provider-aws-ec2`) with defense-in-depth networking, high-availability NAT routing, private S3 backbone connectivity, and deterministic teardown ordering.

---

## IP Address & Subnet Plan

| Tier | Resource Name | AZ | CIDR Block | Available IPs* | Public IP on Launch | Route Table | Outbound Path |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **VPC** | `platform-vpc` | Regional (`us-east-1`) | `10.0.0.0/16` | 65,536 | — | — | — |
| **Public (Web)** | `platform-public-subnet-1a` | `us-east-1a` | `10.0.1.0/24` | 251 | `true` | `platform-public-rt` | `0.0.0.0/0` → `platform-igw` |
| **Public (Web)** | `platform-public-subnet-1b` | `us-east-1b` | `10.0.2.0/24` | 251 | `true` | `platform-public-rt` | `0.0.0.0/0` → `platform-igw` |
| **Private (App)** | `platform-private-subnet-1a` | `us-east-1a` | `10.0.11.0/24` | 251 | `false` | `platform-private-rt-1a` | `0.0.0.0/0` → `platform-nat-gw-1a` + S3 VPCE |
| **Private (App)** | `platform-private-subnet-1b` | `us-east-1b` | `10.0.12.0/24` | 251 | `false` | `platform-private-rt-1b` | `0.0.0.0/0` → `platform-nat-gw-1b` + S3 VPCE |
| **Isolated (DB)** | `platform-isolated-subnet-1a` | `us-east-1a` | `10.0.21.0/24` | 251 | `false` | `platform-isolated-rt` | Local VPC + S3 VPCE only (no internet) |
| **Isolated (DB)** | `platform-isolated-subnet-1b` | `us-east-1b` | `10.0.22.0/24` | 251 | `false` | `platform-isolated-rt` | Local VPC + S3 VPCE only (no internet) |

*\*AWS reserves 5 IP addresses per `/24` subnet (`.0` network, `.1` VPC router, `.2` DNS, `.3` future use, `.255` broadcast).*

---

## Defense-in-Depth Security Matrix

Traffic is enforced across **three independent layers**:

1. **Routing Isolation (`route-table.yaml`, `vpc-endpoints.yaml`)**
   - Every subnet has an **explicit `RouteTableAssociation`** so no subnet implicitly inherits the VPC's Main Route Table.
   - Private subnets use **per-AZ NAT Gateways** (`nat-gateways.yaml`) to eliminate cross-AZ data charges and single-AZ failure domains.
   - Isolated database subnets have **no `0.0.0.0/0` route**; S3 backups/artifacts traverse `platform-s3-vpce` privately over the AWS backbone.
2. **Stateless Subnet Boundaries (`network-acls.yaml`)**
   - `platform-public-nacl`: Explicitly denies inbound SSH (`22`) and RDP (`3389`), permits HTTP/HTTPS (`80`/`443`), VPC internal CIDR, and ephemeral return ports (`1024-65535`).
   - `platform-private-nacl`: Restricts inbound traffic to VPC CIDR (`10.0.0.0/16`) and ephemeral return traffic (`1024-65535`).
   - `platform-isolated-nacl`: Permits inbound PostgreSQL (`5432`) **only** from `10.0.11.0/24` and `10.0.12.0/24` plus S3 Gateway Endpoint ephemeral responses.
3. **Stateful Workload Chaining (`security-groups.yaml`, `security-group-rules.yaml`)**
   - Uses **Security Group chaining** (`sourceSecurityGroupIdSelector`) rather than broad CIDRs between tiers, with explicit least-privilege egress rules:
     - `platform-web-sg` (`tier: web`): Ingress TCP `80`, `443` from `0.0.0.0/0`; Egress TCP `8080` → `platform-app-sg`, TCP `443` → `0.0.0.0/0`.
     - `platform-app-sg` (`tier: application`): Ingress TCP `8080` ← `platform-web-sg`; Egress TCP `5432` → `platform-db-sg`, TCP `443` → `0.0.0.0/0`, UDP/TCP `53` → `10.0.0.0/16`.
     - `platform-db-sg` (`tier: database`): Ingress TCP `5432` ← `platform-app-sg`; Egress TCP `443` (reaches S3 Gateway Endpoint only).

---

## Manifest Files

| File | Managed Resources | Purpose |
| :--- | :--- | :--- |
| `platform-vpc.yaml` | `VPC` | Core `10.0.0.0/16` VPC with DNS support & hostnames enabled |
| `platform-igw.yaml` | `InternetGateway` | Attaches Internet Gateway to `platform-vpc` |
| `public-subnets.yaml` | `Subnet` (×2) | Public web/ALB subnets (`us-east-1a`, `us-east-1b`) with `kubernetes.io/role/elb=1` |
| `private-subnets.yaml` | `Subnet` (×2) | Private workload subnets (`us-east-1a`, `us-east-1b`) with `kubernetes.io/role/internal-elb=1` |
| `isolated-subnets.yaml` | `Subnet` (×2) | Air-gapped database subnets (`us-east-1a`, `us-east-1b`) |
| `nat-gateways.yaml` | `EIP` (×2), `NATGateway` (×2) | High-availability Elastic IPs and public NAT Gateways per AZ |
| `route-table.yaml` | `RouteTable` (×4), `Route` (×3), `RouteTableAssociation` (×6) | Explicit tier routing for public, per-AZ private, and isolated tiers |
| `vpc-endpoints.yaml` | `VPCEndpoint` | Gateway S3 VPC Endpoint attached to private and isolated route tables |
| `security-groups.yaml` | `SecurityGroup` (×3) | `web`, `application`, and `database` Security Groups |
| `security-group-rules.yaml` | `SecurityGroupRule` (×11) | Stateful ingress and least-privilege egress SG-chaining rules |
| `network-acls.yaml` | `NetworkACL` (×3), `NetworkACLRule` (×21) | Stateless subnet perimeter rules for public, private, and isolated tiers |
| `deletion-ordering.yaml` | `ClusterUsage` (×5) | Crossplane v2 deletion sequencing (`NATGateway`/`Route` before `InternetGateway`) |

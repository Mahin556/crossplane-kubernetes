# 003 — Air-Gapped Private S3 Connectivity via Gateway VPC Endpoint (Crossplane)

This example provisions an **air-gapped, multi-AZ AWS VPC (`private-s3-vpc`)** in `us-east-1` with **zero Internet Gateway, zero NAT Gateways, and zero public IPs**, enabling private EC2 workloads to access a hardened Amazon S3 bucket (`vpce-s3-private-artifacts-dev`) exclusively over the **AWS private backbone** via an **Amazon S3 Gateway VPC Endpoint**.

Designed to reconcile cleanly against **both** the local **Floci AWS emulator** (`http://localhost:4566`) and **Real AWS** using `upbound/provider-aws-{ec2,s3,iam}:v1.23.1` and Crossplane v2 `ClusterUsage` deletion ordering.

---

## IP Address & Subnet Plan

Uses `10.10.0.0/16` so `001-basic-vpc` (`192.168.0.0/16`), `002-vpc-setup` (`10.0.0.0/16`), and `003-vpc-endpoint` (`10.10.0.0/16`) can run side-by-side without CIDR or resource name collisions.

| Tier | Resource Name | AZ | CIDR Block | Available IPs* | Public IP on Launch | Route Table | Outbound Path |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **VPC** | `private-s3-vpc` | Regional (`us-east-1`) | `10.10.0.0/16` | 65,536 | — | — | — |
| **Isolated** | `private-s3-subnet-1a` | `us-east-1a` | `10.10.1.0/24` | 251 | `false` | `private-s3-isolated-rt` | Local VPC + S3 Gateway VPCE only |
| **Isolated** | `private-s3-subnet-1b` | `us-east-1b` | `10.10.2.0/24` | 251 | `false` | `private-s3-isolated-rt` | Local VPC + S3 Gateway VPCE only |

*\*AWS reserves 5 IP addresses per `/24` subnet (`.0` network, `.1` VPC router, `.2` VPC DNS, `.3` future use, `.255` broadcast).*

---

## Defense-in-Depth Security Matrix

1. **Routing Air-Gap (`route-table.yaml`, `vpc-endpoint.yaml`)**
   - No `InternetGateway`, no `NATGateway`, and no `0.0.0.0/0` default route exist anywhere in the VPC.
   - `VPCEndpointRouteTableAssociation` dynamically injects Amazon S3's `us-east-1` prefix list (`pl-63a5400a`) into `private-s3-isolated-rt` pointing to `private-s3-gateway-vpce`. Any non-S3 public IP has no route and is dropped at the VPC router.
   - Unlike PrivateLink Interface Endpoints, **S3 Gateway Endpoints incur $0.00/hr and $0.00/GB data processing charges** on AWS.
2. **Exfiltration Prevention via Endpoint Policy (`vpc-endpoint.yaml`)**
   - `private-s3-gateway-vpce` attaches a custom JSON endpoint policy allowing S3 operations **solely** against `arn:aws:s3:::vpce-s3-private-artifacts-dev` and `/*`, preventing compromised workloads from exfiltrating data to unauthorized external S3 buckets.
3. **Stateless Subnet Perimeter (`network-acls.yaml`)**
   - `private-s3-isolated-nacl` explicitly denies inbound SSH (`22`) and RDP (`3389`), permits outbound DNS (`53`) to `10.10.0.0/16` and HTTPS (`443`) to S3 regional prefixes, and allows inbound ephemeral return segments (`1024-65535`).
4. **Stateful Workload Firewall (`security-groups.yaml`, `security-group-rules.yaml`)**
   - `private-s3-client-sg` defines **zero inbound rules** and restricts egress to TCP `443` (routed solely over the S3 Gateway Endpoint) plus UDP/TCP `53` to `10.10.0.0/16` for VPC DNS resolution.
5. **Hardened S3 Bucket & Least-Privilege Identity (`s3.yaml`, `iam.yaml`, `ec2-instance.yaml`)**
   - Enforces `BucketOwnerEnforced` (ACLs disabled), all four `BucketPublicAccessBlock` flags, `BucketVersioning` (`Enabled`), `AES256` default encryption with Bucket Keys, and a TLS-only `BucketPolicy` (`aws:SecureTransport: false` deny).
   - EC2 instance enforces **IMDSv2** (`httpTokens: required`, `httpPutResponseHopLimit: 1`) and uses a least-privilege IAM `InstanceProfile` scoped strictly to `vpce-s3-private-artifacts-dev`.

---

## Manifest Files

| File | Managed Resources | Purpose |
| :--- | :--- | :--- |
| `vpc.yaml` | `VPC` | Isolated `10.10.0.0/16` VPC with DNS support & hostnames enabled |
| `isolated-subnets.yaml` | `Subnet` (×2) | Multi-AZ air-gapped subnets in `us-east-1a` and `us-east-1b` |
| `route-table.yaml` | `RouteTable`, `RouteTableAssociation` (×2) | Explicit isolated routing table (zero `0.0.0.0/0` route) |
| `vpc-endpoint.yaml` | `VPCEndpoint`, `VPCEndpointRouteTableAssociation` | S3 Gateway Endpoint (`com.amazonaws.us-east-1.s3`), bucket-scoped policy & prefix-list attachment |
| `security-groups.yaml` | `SecurityGroup` | Stateful security group for private S3 client workloads |
| `security-group-rules.yaml` | `SecurityGroupRule` (×3) | Zero-ingress, least-privilege HTTPS + VPC DNS egress rules |
| `network-acls.yaml` | `NetworkACL`, `NetworkACLRule` (×7) | Stateless subnet perimeter rules for `us-east-1a` and `us-east-1b` |
| `s3.yaml` | `Bucket`, `BucketOwnershipControls`, `BucketPublicAccessBlock`, `BucketVersioning`, `BucketServerSideEncryptionConfiguration`, `BucketPolicy` | Hardened private S3 bucket with SSE-S3, versioning, public access block, and TLS enforcement |
| `iam.yaml` | `Role`, `RolePolicy`, `RolePolicyAttachment`, `InstanceProfile` | Least-privilege EC2 instance role scoped to `vpce-s3-private-artifacts-dev` |
| `ec2-instance.yaml` | `Instance` | Private EC2 client (`associatePublicIpAddress: false`, IMDSv2) with boot `userData` S3 connectivity probe |
| `deletion-ordering.yaml` | `ClusterUsage` (×10) | Deterministic Crossplane v2 teardown ordering across EC2, IAM, VPCE, and S3 sub-resources |

---

## Usage

### Option A: Local Floci AWS Emulator (Default)

`manifests/aws-providerconfig.yaml` is pre-configured to route `ec2`, `iam`, `s3`, and `sts` to Floci (`http://host.docker.internal:4566`) with `s3_use_path_style: true`.

```bash
# 1. Ensure providers and ProviderConfig are applied
task create-aws-credentials-secret
task install-aws-provider

# 2. Deploy all 003-vpc-endpoint resources
task manage-infrastructure
# 1. Deploy
# 2. Delete
# Select option (1/2): 1
# Enter manifest file or directory path: aws/003-vpc-endpoint

# 3. Watch Crossplane resources become SYNCED=True and READY=True
kubectl get managed -l network=private-s3-vpc

# 4. Inspect provisioned resources in Floci
export AWS_ENDPOINT_URL=http://localhost:4566
aws ec2 describe-vpc-endpoints --filters Name=tag:Network,Values=private-s3-vpc
aws s3api get-public-access-block --bucket vpce-s3-private-artifacts-dev
```

### Option B: Real AWS (`us-east-1`)

1. **Configure `ProviderConfig` for Real AWS**:
   - Update `aws-secret` in `crossplane-system` with real AWS credentials.
   - Comment out `endpoint`, `s3_use_path_style`, and `skip_*` in `manifests/aws-providerconfig.yaml` and re-apply `kubectl apply -f manifests/aws-providerconfig.yaml`.
2. **Verify Unique Bucket Name & Latest AL2023 AMI**:
   - If `vpce-s3-private-artifacts-dev` is already taken globally in S3, set a unique name in `s3.yaml` (and update the matching ARN in `vpc-endpoint.yaml` and `iam.yaml`).
   - Fetch the current `us-east-1` Amazon Linux 2023 AMI and update `spec.forProvider.ami` in `ec2-instance.yaml`:
     ```bash
     aws ssm get-parameter --region us-east-1 \
       --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
       --query 'Parameter.Value' --output text
     ```
3. **Deploy & Verify End-to-End S3 Gateway Endpoint Traffic**:
   ```bash
   kubectl apply -f aws/003-vpc-endpoint/
   kubectl get managed -l network=private-s3-vpc

   # Once private-s3-client-ec2 boots, userData uploads a heartbeat JSON over
   # the S3 Gateway Endpoint with zero IGW, NAT, or Interface Endpoints:
   aws s3 cp s3://vpce-s3-private-artifacts-dev/connectivity/vpce-heartbeat.json -
   ```
4. **Optional Data-Plane `aws:SourceVpce` Bucket Lockdown**:
   - After `kubectl get vpcendpoint private-s3-gateway-vpce` populates `status.atProvider.id` (e.g., `vpce-0abc123456def7890`), you can append a second statement to `s3.yaml` (`BucketPolicy`) denying `s3:GetObject` / `s3:PutObject` whenever `aws:SourceVpce != vpce-0abc123456def7890` (scoping to object actions keeps Crossplane's out-of-VPC control plane able to reconcile bucket metadata).

---

## Teardown

`deletion-ordering.yaml` (`ClusterUsage` with `replayDeletion: true`) sequences EC2 instance termination, prefix-list route detachment, IAM InstanceProfile cleanup, and S3 sub-resource removal automatically:

```bash
task manage-infrastructure
# 1. Deploy
# 2. Delete
# Select option (1/2): 2
# Enter manifest file or directory path: aws/003-vpc-endpoint
```

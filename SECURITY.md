# SECURITY.md — Security Model and Compliance

## Security Architecture

This PoC implements defense-in-depth across four layers: identity, network, storage, and compute.

---

## 1. Identity and Access Management

### Principle: No Static Credentials in Code

| Component | Identity Method | Credential Storage |
|-----------|----------------|-------------------|
| EKS pods | IAM Roles for Service Accounts (IRSA) | AWS IAM (no secrets in cluster) |
| AKS pods | Workload Identity Federation (Managed Identity) | Azure AD (no secrets in cluster) |
| Trident (AWS) | FSxN SVM credentials | Kubernetes Secret (encrypted at rest) |
| Trident (Azure) | Service Principal | Kubernetes Secret (encrypted at rest) |
| NGC image pulls | NGC API Key | Kubernetes Secret (imagePullSecret) |
| ONTAP intercluster | Cluster peering credentials | ONTAP key manager |

### Secret Management Best Practices
- All Kubernetes Secrets encrypted at rest (EKS: AWS KMS; AKS: Azure Key Vault)
- Rotate NGC API keys every 90 days
- Trident credentials scoped to minimum required SVM permissions
- Service Principal for ANF scoped to specific resource group

---

## 2. Network Security

### Network Isolation
```
AWS VPC (10.0.0.0/16)
├── Public Subnet (10.0.1.0/24)     — NAT Gateway, Load Balancer
├── Private Subnet (10.0.10.0/24)   — EKS worker nodes
├── Private Subnet (10.0.20.0/24)   — FSxN preferred subnet
└── Private Subnet (10.0.21.0/24)   — FSxN standby subnet

Azure VNet (10.1.0.0/16)
├── AKS Subnet (10.1.1.0/24)        — AKS nodes
├── ANF Subnet (10.1.2.0/26)        — Delegated to ANF (min /26)
└── Gateway Subnet (10.1.255.0/27)  — ExpressRoute/VPN gateway
```

### No CIDR Overlap
AWS and Azure address spaces must not overlap for peering/VPN to function.

### Firewall Rules (Minimum Required)

**Intra-Cluster (Kubernetes NetworkPolicy)**
- NIM pods: Accept traffic only from Gradio pods and health check probes
- Gradio pods: Accept traffic from LoadBalancer/Ingress only
- Trident pods: Accept traffic from kube-system namespace only

**Cross-Cloud (Security Group / NSG)**
- TCP 11104, 11105 (ONTAP intercluster) — bidirectional, restricted to FSxN/ANF subnets
- HTTPS 443 (management) — bidirectional, restricted to FSxN/ANF subnets
- ICMP (health checks) — bidirectional
- All other traffic: DENY

**NFS Access (ONTAP Export Policies)**
- Model weights volume: Read-only access from EKS and AKS subnets
- Adapters volume: Read-write access from EKS and AKS subnets
- All other subnets: No access

### Cross-Cloud Encryption
- VPN: IPsec encryption (AES-256-GCM)
- ExpressRoute: MACsec encryption (optional, recommended)
- ONTAP intercluster: TLS encryption for cluster peering

---

## 3. Storage Security

### ONTAP Security Features
- **RBAC**: Role-based access control for ONTAP management operations
- **Export Policies**: Per-volume NFS access control by client IP/subnet
- **Audit Logging**: FPolicy and native audit logging track all file operations
- **Encryption at Rest**: Volume encryption with ONTAP key manager or external KMS
- **Snapshot Locking**: Tamper-proof snapshots for compliance (SnapLock)
- **Anti-Ransomware**: ONTAP Autonomous Ransomware Protection (ARP)

### Data Classification
| Data Type | Classification | Protection |
|-----------|---------------|------------|
| Model weights (base) | Confidential | Encrypted at rest, NFS export policy |
| LoRA adapters | Confidential | Encrypted at rest, NFS export policy |
| Training data | Highly Confidential | Encrypted at rest, restricted access |
| Inference logs | Internal | Standard encryption |
| ONTAP snapshots | Confidential | Snapshot locking available |

### Cache Volume Security
- Cache volume inherits origin's security style (UNIX recommended for NFS)
- NFS export policy on cache volume independently configurable
- Cache deletion removes all cached data from Azure
- Write-back traffic encrypted in transit via ONTAP intercluster TLS

---

## 4. Compute Security

### Container Security
- All images pinned to specific digests (not `latest` tags)
- NGC images signed and verified
- Pod security standards: `restricted` profile where possible, `baseline` for GPU pods
- No privileged containers except GPU device plugin (required)
- Read-only root filesystem where possible

### Kubernetes Security
- RBAC: Service accounts with minimum required permissions
- Network Policies: Default deny, explicit allow
- Pod Security Admission: Enforced at namespace level
- Secrets encryption: AWS KMS / Azure Key Vault integration
- Audit logging: Kubernetes API audit logs enabled

---

## 5. Compliance Mapping

| Requirement | Implementation |
|-------------|----------------|
| **Data Sovereignty** | Origin stays in regulated location; cache is temporary |
| **EU AI Act (Article 12)** | Snapshot history provides record-keeping audit trail |
| **Access Control** | ONTAP RBAC + NFS export policies + K8s RBAC |
| **Audit Trail** | ONTAP audit logging + K8s audit logs |
| **Data Minimization** | Cache volumes hold only accessed data, not full copies |
| **Right to Erasure** | Cache volume deletion removes cached data surface |
| **Encryption in Transit** | ONTAP intercluster TLS + VPN/ExpressRoute encryption |
| **Encryption at Rest** | ONTAP volume encryption + cloud-native KMS |

---

## 6. Reporting Vulnerabilities

If you discover a security vulnerability in this PoC, please report it by:
1. Opening a private security advisory on the GitHub repository
2. Do NOT open a public issue for security vulnerabilities
3. Include: description, steps to reproduce, potential impact
4. Expected response time: 48 hours for acknowledgment, 7 days for assessment

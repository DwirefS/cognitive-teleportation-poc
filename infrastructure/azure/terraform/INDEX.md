# Azure Terraform Infrastructure - Complete Index

**Project**: Cognitive Teleportation PoC  
**Location**: `/mnt/Model Weights/cognitive-teleportation-poc/infrastructure/azure/terraform/`  
**Created**: 2026-04-10  
**Status**: Production-Ready  
**Total Files**: 12  
**Total Lines**: 2,659  

---

## Documentation (Start Here)

### 1. **IMPLEMENTATION_SUMMARY.txt** (Overview)
- Complete project summary
- All components at a glance
- Quick start commands
- Cost estimation
- **Read this first for full context**

### 2. **QUICK_REFERENCE.md** (Commands & Tips)
- File organization
- Common Terraform commands
- Variable reference
- Post-deployment checklist
- Troubleshooting table
- **Use this during operations**

### 3. **DEPLOYMENT_GUIDE.md** (How to Deploy)
- Prerequisites setup
- Step-by-step deployment
- Configuration examples
- Validation procedures
- Cost breakdown
- **Follow this to deploy**

### 4. **README.md** (Complete Guide)
- Full architecture details
- Prerequisites and installation
- Post-deployment configuration
- Monitoring and maintenance
- Security considerations
- Production checklist
- **Reference for deep understanding**

---

## Terraform Configuration Files

### Core Infrastructure

#### **main.tf** (51 lines)
```
Configures:
- Terraform version requirements
- Azure provider setup
- Resource Group creation
- Local variables for tagging
- Remote state configuration (commented)
```

#### **variables.tf** (171 lines)
```
Defines all input variables:
- Project metadata (name, environment, region)
- Network CIDR blocks (VNet, subnets)
- AKS configuration (version, node types, sizes)
- Azure NetApp Files sizing
- VPN Gateway settings
- Validation rules for all variables
```

### Network Configuration

#### **vnet.tf** (238 lines)
```
Creates:
- Virtual Network (10.1.0.0/16)
- AKS Subnet (10.1.1.0/24)
- ANF Delegated Subnet (10.1.2.0/26)
- Gateway Subnet (10.1.255.0/27)
- Network Security Group with 10 rules
  * NFS (2049), management (11104/11105)
  * HTTPS (443), ICMP for diagnostics
  * Rules for both AKS and AWS CIDR blocks
- NSG-subnet association
```

### Kubernetes Configuration

#### **aks.tf** (232 lines)
```
Deploys:
- User-assigned managed identity
- AKS Cluster (Kubernetes 1.29)
  * Azure CNI networking
  * Workload identity enabled
  * OIDC issuer for pod authentication
- System Node Pool (2x Standard_D4s_v5)
  * Auto-scaling 2-3 nodes
  * CriticalAddonsOnly taint
- GPU Node Pool (0-2x Standard_ND96asr_v4)
  * Auto-scaling min=0, max=2
  * nvidia.com/gpu taint
- NVIDIA GPU Operator (Helm v23.9.2)
  * Device plugin enabled
  * Toolkit enabled
  * DCGM monitoring enabled
  * Driver installation disabled (AKS pre-configured)
- Kubernetes and Helm provider setup
```

### Storage Configuration

#### **anf.tf** (253 lines)
```
Provisions:
- Azure NetApp Account
- Capacity Pool (4 TiB, Ultra tier)
- Model Weights Volume (500 GiB, NFSv4.1)
  * Unix security style
  * Export to AKS subnet + AWS CIDR
  * Export path: /model-weights
- Null resource for cache volume setup
  * Includes Azure CLI commands
  * Supports S3, Azure Blob, HTTP origins
  * Preview feature support
- Setup script generator (anf_cache_setup.sh)
  * Pre-configured with authentication steps
  * Configurable cache parameters
  * Built-in validation and error handling
```

### Connectivity Configuration

#### **vpn.tf** (193 lines)
```
Creates:
- Public IP for VPN Gateway
- VPN Gateway (VpnGw2 SKU)
  * Route-based IPSec type
  * BGP enabled for dynamic routing
  * IKEv2 support
- Local Network Gateway for AWS
  * Placeholder for AWS VGW IP
  * AWS VPC CIDR (10.0.0.0/16)
  * BGP configuration
- Site-to-Site VPN Connection (Azure ↔ AWS)
  * IPSec protocol
  * AES256 encryption
  * DH Group 14, PFS 2048
  * BGP enabled for route propagation
- Commented templates for:
  * On-premises S2S connection
  * Point-to-Site (P2S) configuration
  * Client VPN setup
```

### Output Configuration

#### **outputs.tf** (275 lines)
```
Exposes 40+ output values:
- Resource Group info
- Network information (VNet, subnets, IPs)
- AKS cluster details (name, FQDN, kubeconfig)
- OIDC issuer URL
- Managed identity info
- ANF account and volume details
- NFS mount path (ready-to-use format)
- VPN Gateway configuration
- BGP peering details
- Deployment summary
- Kubeconfig command
- Cache setup script path
```

---

## Configuration Files

#### **terraform.tfvars.example** (47 lines)
```
Example variable values for:
- Project configuration
- Network sizing
- AKS cluster parameters
- ANF storage sizes
- VPN settings
- Additional tags

Usage:
  cp terraform.tfvars.example terraform.tfvars
  # Edit terraform.tfvars with your values
  terraform init
  terraform plan
```

#### **.gitignore** (77 lines)
```
Prevents accidental commits of:
- .terraform/ directories
- *.tfstate files and backups
- *.tfvars and terraform.tfvars.json
- Override files
- Certificates and keys
- Generated scripts
- Kubeconfig files
- IDE and OS-specific files
```

---

## Quick Navigation

### I want to...

**Understand the architecture:**
→ Start with IMPLEMENTATION_SUMMARY.txt, then README.md

**Deploy the infrastructure:**
→ Follow DEPLOYMENT_GUIDE.md step by step

**Find a command:**
→ Search QUICK_REFERENCE.md

**Configure for my environment:**
→ Copy terraform.tfvars.example to terraform.tfvars and edit

**Access the cluster:**
→ Run: `terraform output kubeconfig_command`

**Get ANF mount path:**
→ Run: `terraform output -raw anf_model_weights_nfs_mount_path`

**Scale GPU nodes:**
→ Run: `terraform apply -var="aks_gpu_pool_max_count=4"`

**Troubleshoot:**
→ See QUICK_REFERENCE.md troubleshooting table

**Understand costs:**
→ See DEPLOYMENT_GUIDE.md cost estimation section

---

## Key Infrastructure Details

### Network Architecture
```
VNet: 10.1.0.0/16
├── AKS Subnet: 10.1.1.0/24 (System + GPU nodes)
├── ANF Subnet: 10.1.2.0/26 (Delegated, NFS storage)
└── Gateway Subnet: 10.1.255.0/27 (VPN/ExpressRoute)

Cross-cloud: 
└── AWS VPC: 10.0.0.0/16 (via VPN)
```

### Compute Architecture
```
AKS Cluster (Kubernetes 1.29)
├── System Pool: 2x Standard_D4s_v5 (always running)
│   └── Taint: CriticalAddonsOnly=true:NoSchedule
└── GPU Pool: 0-2x Standard_ND96asr_v4 (auto-scaling)
    ├── Taints: nvidia.com/gpu=present:NoSchedule
    └── GPU Operator: Installed via Helm
```

### Storage Architecture
```
Azure NetApp Files
├── Capacity Pool: 4 TiB, Ultra tier (250 MiB/s)
└── Model Weights Volume: 500 GiB, NFSv4.1
    └── Mount: <IP>:/model-weights
    └── Access: AKS subnet + AWS CIDR
    └── Security: UNIX POSIX permissions
```

### Connectivity Architecture
```
VPN Gateway (VpnGw2)
├── Public IP: <static-ip>
├── Site-to-Site to AWS
│   └── BGP ASN: Azure 65000, AWS 65001
│   └── Encryption: AES256, IKEv2
└── Support for on-premises (optional)
```

---

## Deployment Timeline

| Component | Time | Notes |
|-----------|------|-------|
| Initialize | <1 min | `terraform init` |
| Validate | <1 min | `terraform validate` |
| Plan | 1-2 min | `terraform plan` |
| Resource Group | <1 min | Instant |
| Virtual Network | 1-2 min | Fast |
| AKS Cluster | 10-15 min | Largest |
| ANF | 2-5 min | Fast |
| VPN Gateway | 30-45 min | Optional, slowest |
| **Total** | **15-25 min** | Without VPN |

---

## Cost Summary

**Monthly Costs** (approximate):
- System Pool (2x D4s): $216
- GPU Node (1x ND96a, 24/7): $9,000
- ANF Ultra 4TB: $10,240
- VPN Gateway: $50
- Public IPs: $3
- **Total with GPU**: $19,509
- **Total without GPU**: $10,509

**Cost Optimization:**
- Set `aks_gpu_pool_min_count=0` → auto-scale to zero
- Use Standard/Premium ANF if <1ms not required
- Disable VPN if not needed
- Use spot instances for non-critical workloads

---

## Security Checklist

- [x] Network Security Group with granular rules
- [x] Subnet delegation for ANF
- [x] Workload identity (no service account keys)
- [x] OIDC issuer for pod authentication
- [x] VPN encryption (AES256, IKEv2)
- [x] Resource tagging for audit
- [x] .gitignore for sensitive files
- [x] Kubeconfig marked sensitive
- [ ] Enable Azure Policy (post-deployment)
- [ ] Configure Azure Defender (post-deployment)
- [ ] Set up monitoring (post-deployment)
- [ ] Configure backup/DR (post-deployment)

---

## Version Requirements

```
Terraform:       >= 1.6.0
AzureRM:         ~> 3.100
Kubernetes:      ~> 2.25
Helm:            ~> 2.12
Kubernetes Ver:  1.29 (configurable)
NVIDIA Operator: v23.9.2
```

---

## Support Resources

- **Terraform**: https://registry.terraform.io/providers/hashicorp/azurerm
- **AKS**: https://learn.microsoft.com/en-us/azure/aks/
- **ANF**: https://learn.microsoft.com/en-us/azure/azure-netapp-files/
- **VPN**: https://learn.microsoft.com/en-us/azure/vpn-gateway/

---

## Getting Started

1. **Read**: IMPLEMENTATION_SUMMARY.txt (overview)
2. **Plan**: DEPLOYMENT_GUIDE.md (steps 1-4)
3. **Copy**: `cp terraform.tfvars.example terraform.tfvars`
4. **Edit**: Update terraform.tfvars for your environment
5. **Deploy**: Follow DEPLOYMENT_GUIDE.md (steps 5-6)
6. **Verify**: Use QUICK_REFERENCE.md validation commands
7. **Reference**: Use QUICK_REFERENCE.md for ongoing operations

---

**Status**: Production-Ready  
**Last Updated**: 2026-04-10  
**Next Step**: Read IMPLEMENTATION_SUMMARY.txt

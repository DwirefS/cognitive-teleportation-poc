# Azure Infrastructure Deployment Guide

## Quick Deployment Summary

This Terraform configuration provides a complete, production-ready Azure infrastructure for the Cognitive Teleportation PoC with the following components:

### Infrastructure Components

#### 1. Resource Group & Virtual Network
- **Location**: eastus2
- **VNet CIDR**: 10.1.0.0/16
- **Subnets**:
  - AKS: 10.1.1.0/24 (General purpose, AKS node pools)
  - ANF: 10.1.2.0/26 (Delegated to Microsoft.NetApp/volumes)
  - Gateway: 10.1.255.0/27 (VPN/ExpressRoute)

#### 2. Azure Kubernetes Service (AKS)
- **Kubernetes Version**: 1.29
- **Networking**: Azure CNI (pod IP from VNet)
- **Workload Identity**: Enabled (OIDC-based pod authentication)

**System Node Pool** (always running):
- VM Size: Standard_D4s_v5 (4 vCPU, 16 GiB RAM)
- Node Count: 2
- Auto-scaling: 2-3 nodes
- Taints: `CriticalAddonsOnly=true:NoSchedule`

**GPU Node Pool** (auto-scales for cost optimization):
- VM Size: Standard_ND96asr_v4 (96 vCPU, 8x V100 GPUs, 900 GiB RAM)
- Node Count: 0-2 (min 0, max 2, default 1)
- Auto-scaling: Enabled
- Taints: `nvidia.com/gpu=present:NoSchedule`
- GPU Operator: Installed via Helm (driver disabled - AKS pre-configured)

#### 3. Azure NetApp Files (ANF)
- **Capacity Pool**: 4 TiB, Ultra tier (250 MiB/s throughput)
- **Model Weights Volume**:
  - Size: 500 GiB
  - Protocol: NFSv4.1
  - Export Path: /model-weights
  - Security Style: UNIX (POSIX permissions)
  - Access: AKS subnet (10.1.1.0/24) + AWS (10.0.0.0/16)
- **Cache Volume**: Support for preview cache volumes (setup script included)

#### 4. Network Security
- **NSG for ANF**: Allows specific ports from AKS and AWS
  - TCP 2049 (NFS)
  - TCP 11104, 11105 (ANF management)
  - TCP 443 (HTTPS)
  - ICMP (diagnostics)

#### 5. VPN Gateway
- **SKU**: VpnGw2 (50-100 Mbps throughput)
- **Type**: Route-based IPSec
- **Protocols**: IKEv2/IKEv1
- **BGP**: Enabled for dynamic routing
- **AWS Connection**: Configured (requires AWS VPN setup)

### Deployment Timeline

| Component | Duration | Notes |
|-----------|----------|-------|
| Resource Group | <1 min | Instant |
| Virtual Network | 1-2 min | Instant |
| AKS Cluster | 10-15 min | Largest component |
| ANF Account/Pool | 2-3 min | Fast provisioning |
| ANF Volume | 2-5 min | Depends on size |
| VPN Gateway | 30-45 min | Longest running |
| **Total** | **15-25 min** | ANF faster than VPN |

## Step-by-Step Deployment

### 1. Prerequisites Setup

```bash
# Install required tools
brew install terraform azure-cli kubectl helm  # macOS
# or apt-get on Linux

# Authenticate to Azure
az login
az account set --subscription <your-subscription-id>

# Verify permissions
az account show
```

### 2. Configure Variables

```bash
cd infrastructure/azure/terraform
cp terraform.tfvars.example terraform.tfvars

# Edit terraform.tfvars with your values:
# - Project name
# - Environment (dev/staging/prod)
# - Region
# - AKS configuration
# - VPN settings
```

### 3. Initialize Terraform

```bash
# Download providers and modules
terraform init

# Verify initialization
terraform version
terraform fmt -check .
```

### 4. Review Deployment Plan

```bash
# Create plan file
terraform plan -out=tfplan

# Review plan (dry-run)
terraform show tfplan | head -100
```

### 5. Apply Configuration

```bash
# Deploy infrastructure
terraform apply tfplan

# Wait for completion (15-25 minutes)
# Monitor progress in Azure Portal
```

### 6. Post-Deployment Steps

```bash
# Configure kubectl access
az aks get-credentials \
  --resource-group $(terraform output -raw resource_group_name) \
  --name $(terraform output -raw aks_cluster_name)

# Verify cluster access
kubectl get nodes
kubectl get pods -A

# Verify ANF volume
kubectl apply -f anf-pvc.yaml
kubectl get pvc
```

## Key Features

### ✅ Production-Ready
- Multi-zone capable (can enable via AZ configuration)
- Auto-scaling for both system and GPU pools
- Network policies via Azure CNI
- Workload identity for secure pod authentication
- Comprehensive tagging and resource organization

### ✅ High Performance
- Ultra tier ANF (250 MiB/s, <1ms latency)
- GPU node pool for ML inference
- Dedicated system pool for cluster stability
- Direct pod-to-ANF networking via VNet

### ✅ Cross-Cloud Ready
- VPN Gateway configured for AWS connectivity
- BGP-based dynamic routing
- Network architecture supports multi-cloud

### ✅ Cost Optimized
- GPU nodes auto-scale to 0 when not needed
- Configurable ANF tier (Standard/Premium/Ultra)
- Right-sized system pool (2 nodes minimum)
- Optional VPN Gateway enablement

## Configuration Examples

### Scale GPU Nodes Up
```bash
terraform apply -var="aks_gpu_pool_max_count=4"
```

### Downgrade ANF Tier (Cost Savings)
```bash
terraform apply -var="anf_capacity_pool_size_tb=2" \
  -var="anf_volume_size_gb=250"
```

### Change Kubernetes Version
```bash
terraform apply -var="kubernetes_version=1.30"
```

### Disable VPN (Dev Environment)
```bash
terraform apply -var="enable_vpn_gateway=false"
```

## Outputs & Access

After deployment, retrieve important values:

```bash
# Get kubeconfig command
terraform output -raw kubeconfig_command

# Get ANF NFS mount path
terraform output -raw anf_model_weights_nfs_mount_path

# Get VPN Gateway public IP
terraform output -raw vpn_gateway_public_ip

# Get full deployment summary
terraform output deployment_summary
```

## Validation Checks

```bash
# Verify AKS cluster
kubectl get nodes -o wide
kubectl top nodes
kubectl get pods -A

# Verify GPU availability
kubectl get nodes -L nvidia.com/gpu
kubectl run gpu-test --image=nvidia/cuda:12.0.1-runtime-ubuntu22.04 \
  --limits=nvidia.com/gpu=1 --rm -it -- nvidia-smi

# Verify ANF connectivity
kubectl run -it --image=ubuntu:22.04 --rm test-nfs -- bash
# Inside pod:
apt-get update && apt-get install -y nfs-common
mount -t nfs4 <anf-ip>:/ /mnt/test
df -h /mnt/test
```

## Cost Estimation

### Monthly Costs (Approximate)

| Component | Quantity | Rate | Monthly Cost |
|-----------|----------|------|--------------|
| AKS System Pool | 2 nodes D4s | $0.30/h | $216 |
| GPU Node (when running) | 1 node ND96a | $12.50/h | $9,000* |
| ANF Ultra 4TiB | 4 TiB | $2.50/GB | $10,240 |
| VPN Gateway | VpnGw2 | $50/month | $50 |
| Public IPs | 1 | $3/month | $3 |
| Virtual Network | 1 | Free | $0 |
| **Total (1 GPU 24/7)** | | | **$19,509** |
| **Total (0 GPUs)** | | | **$10,509** |

*GPU costs scale: each node 24/7 = ~$9,000/month
To minimize costs, configure min_count=0 for GPU pool

## Monitoring

### CLI Monitoring

```bash
# Check AKS status
az aks show --resource-group <rg-name> --name <cluster-name>

# Monitor ANF volume
az netappfiles volume show \
  --resource-group <rg-name> \
  --account-name <account-name> \
  --pool-name <pool-name> \
  --volume-name <volume-name>
```

### Recommended Azure Services

- **Azure Monitor**: Container Insights for AKS
- **Log Analytics**: Centralized logging
- **Azure Policy**: Compliance enforcement
- **Cost Management**: Track spending

## Common Operations

### Scale System Pool
```bash
# Increase replicas (2-5 nodes)
az aks nodepool scale \
  --resource-group <rg-name> \
  --cluster-name <cluster-name> \
  --name system \
  --node-count 3
```

### Upgrade Kubernetes
```bash
az aks upgrade \
  --resource-group <rg-name> \
  --name <cluster-name> \
  --kubernetes-version 1.30
```

### Increase ANF Volume
```bash
terraform apply -var="anf_volume_size_gb=1000"
```

## Troubleshooting

### AKS won't start
```bash
# Check resource quotas
az vm list-usage --location eastus2 -o table

# Request quota increase if needed
# Azure Portal > Subscriptions > Usage + quotas
```

### ANF mount fails
```bash
# Verify subnet delegation
az network vnet subnet show \
  --resource-group <rg-name> \
  --vnet-name <vnet-name> \
  --name <subnet-name>

# Check export policy
az netappfiles volume show --query 'exportPolicy'
```

### VPN connection down
```bash
# Check connection status
az network vpn-connection show \
  --resource-group <rg-name> \
  --name <connection-name> \
  --query connectionStatus
```

## Security Considerations

1. **Networking**: NSG rules restrict ANF access to AKS/AWS only
2. **Authentication**: Workload identity avoids secret management
3. **Encryption**: VPN uses IKEv2/IPSec encryption
4. **Access Control**: RBAC for AKS and Azure resources
5. **Secrets**: Never commit terraform.tfvars to git

## Next Steps

1. ✅ Deploy infrastructure (this guide)
2. → Install application workloads
3. → Configure monitoring/logging
4. → Set up CI/CD pipelines
5. → Establish backup/disaster recovery
6. → Optimize costs based on usage patterns

## Support Resources

- Terraform Docs: https://registry.terraform.io/providers/hashicorp/azurerm
- AKS Docs: https://docs.microsoft.com/en-us/azure/aks/
- ANF Docs: https://docs.microsoft.com/en-us/azure/azure-netapp-files/
- VPN Docs: https://docs.microsoft.com/en-us/azure/vpn-gateway/

---

**Last Updated**: 2026-04-10
**Terraform Version**: >= 1.6.0
**AzureRM Provider**: ~> 3.100

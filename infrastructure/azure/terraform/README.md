# Cognitive Teleportation PoC - Azure Infrastructure

Production-grade Terraform configuration for deploying the complete Azure infrastructure for the Cognitive Teleportation Proof of Concept.

## Architecture Overview

This Terraform configuration deploys:

- **Azure Kubernetes Service (AKS)**: Kubernetes cluster with GPU support
  - System node pool: Standard_D4s_v5 (CPU workloads)
  - GPU node pool: Standard_ND96asr_v4 (ML/inference workloads)
  - Kubernetes 1.29
  - Azure CNI networking
  - Workload identity enabled

- **Azure NetApp Files (ANF)**: High-performance NFS storage
  - Ultra tier capacity pool (4 TiB)
  - Model weights volume (500 GiB, NFSv4.1)
  - Support for cache volumes (preview feature)

- **Virtual Network**: Multi-subnet design
  - AKS subnet (10.1.1.0/24)
  - ANF delegated subnet (10.1.2.0/26)
  - Gateway subnet (10.1.255.0/27) for VPN/ExpressRoute

- **VPN Gateway**: Cross-cloud connectivity
  - Support for Site-to-Site connections to AWS
  - BGP-based dynamic routing
  - Extensible for on-premises connectivity

- **Network Security**: Granular access controls
  - NSG rules for ANF traffic
  - Support for both AKS and AWS CIDR blocks

## Prerequisites

### Required Software

- Terraform >= 1.6.0
- Azure CLI 2.50.0 or later
- kubectl (for post-deployment configuration)
- helm (optional, for package management)

Install Terraform:
```bash
# macOS
brew install terraform

# Linux
curl -fsSL https://apt.releases.hashicorp.com/gpg | sudo apt-key add -
sudo apt-add-repository "deb [arch=amd64] https://apt.releases.hashicorp.com $(lsb_release -cs) main"
sudo apt-get update && sudo apt-get install terraform
```

Install Azure CLI:
```bash
# macOS
brew install azure-cli

# Linux
curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash
```

### Azure Subscription

1. Create or use existing Azure subscription
2. Authenticate:
   ```bash
   az login
   az account set --subscription <subscription-id>
   ```
3. Verify permissions:
   - Contributor role or equivalent
   - NetApp Contributor role (for ANF)
   - Network Contributor role (for VPN)

### Resource Quotas

Verify your subscription has sufficient quotas:
- Standard_D4s_v5: 2 vCPUs minimum
- Standard_ND96asr_v4: 96 vCPUs per GPU node (request quota increase if needed)
- Public IP addresses: 1 (for VPN Gateway)
- Virtual Networks: 1
- Network Security Groups: 2

Request quota increases:
```bash
az vm list-usage --location eastus2 -o table
```

## Quick Start

### 1. Prepare Configuration

```bash
# Clone repository and navigate to Terraform directory
cd infrastructure/azure/terraform

# Copy example variables file
cp terraform.tfvars.example terraform.tfvars

# Edit with your values
vi terraform.tfvars
```

### 2. Initialize Terraform

```bash
terraform init
```

This downloads required providers (azurerm, kubernetes, helm).

### 3. Review Plan

```bash
terraform plan -out=tfplan
```

Review the proposed changes before applying.

### 4. Apply Configuration

```bash
terraform apply tfplan
```

Deployment typically takes 15-25 minutes:
- 5-10 min: Resource Group and Virtual Network
- 10-15 min: AKS cluster initialization
- 2-5 min: ANF account and volume creation

### 5. Configure kubectl

```bash
# Configure kubeconfig for cluster access
az aks get-credentials \
  --resource-group cognitive-teleportation-poc-rg-dev \
  --name cognitive-teleportation-poc-aks-dev

# Verify cluster access
kubectl get nodes
```

## Variable Configuration

### Essential Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `project_name` | cognitive-teleportation-poc | Project identifier |
| `environment` | dev | Deployment environment (dev/staging/prod) |
| `azure_region` | eastus2 | Azure region for resources |
| `kubernetes_version` | 1.29 | Kubernetes version |

### Networking Variables

| Variable | Default | Purpose |
|----------|---------|---------|
| `vnet_cidr` | 10.1.0.0/16 | Virtual Network address space |
| `aks_subnet_cidr` | 10.1.1.0/24 | AKS node subnet |
| `anf_subnet_cidr` | 10.1.2.0/26 | ANF delegated subnet |
| `gateway_subnet_cidr` | 10.1.255.0/27 | VPN/ExpressRoute gateway |
| `aws_cidr` | 10.0.0.0/16 | AWS VPC CIDR (for cross-cloud) |

### AKS Variables

| Variable | Default | Purpose |
|----------|---------|---------|
| `aks_system_pool_vm_size` | Standard_D4s_v5 | System pool VM type |
| `aks_system_pool_node_count` | 2 | System pool nodes |
| `aks_gpu_pool_vm_size` | Standard_ND96asr_v4 | GPU node VM type |
| `aks_gpu_pool_min_count` | 0 | GPU autoscale minimum |
| `aks_gpu_pool_max_count` | 2 | GPU autoscale maximum |
| `aks_gpu_pool_desired_count` | 1 | Initial GPU nodes |

### ANF Variables

| Variable | Default | Purpose |
|----------|---------|---------|
| `anf_capacity_pool_size_tb` | 4 | Capacity pool size in TiB |
| `anf_volume_size_gb` | 500 | Model weights volume size |
| `anf_volume_path` | /model-weights | NFS export path |

## Post-Deployment Configuration

### 1. Install GPU Operator

The NVIDIA GPU Operator is automatically installed via Helm. Verify installation:

```bash
kubectl get pods -n gpu-operator-system
```

Expected output:
```
NAME                                                   READY   STATUS    RESTARTS
gpu-operator-dcgm-exporter-xxxxx                       1/1     Running   0
gpu-operator-device-plugin-xxxxx                       1/1     Running   0
gpu-operator-driver-xxx                                1/1     Running   0
gpu-operator-toolkit-xxxxx                             1/1     Running   0
```

### 2. Verify GPU Availability

```bash
# Check GPU node pool
kubectl get nodes -L nvidia.com/gpu

# Test GPU access
kubectl run gpu-test --image=nvidia/cuda:12.0.1-runtime-ubuntu22.04 \
  --limits=nvidia.com/gpu=1 --rm -it -- nvidia-smi
```

### 3. Mount ANF Volume in AKS

Create PersistentVolume and PersistentVolumeClaim:

```bash
# Get ANF mount IP and path from outputs
ANF_MOUNT=$(terraform output -raw anf_model_weights_nfs_mount_path)

# Create PV/PVC manifest
cat > anf-pvc.yaml <<EOF
apiVersion: v1
kind: PersistentVolume
metadata:
  name: model-weights-pv
spec:
  capacity:
    storage: 500Gi
  accessModes:
    - ReadWriteMany
  storageClassName: azurefile-nfs
  nfs:
    server: $(echo $ANF_MOUNT | cut -d: -f1)
    path: $(echo $ANF_MOUNT | cut -d: -f2)

---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: model-weights-pvc
spec:
  accessModes:
    - ReadWriteMany
  storageClassName: azurefile-nfs
  resources:
    requests:
      storage: 500Gi
EOF

kubectl apply -f anf-pvc.yaml
```

### 4. Configure Cross-Cloud VPN (Optional)

To enable AWS connectivity:

1. **In AWS**: Create Virtual Private Gateway and Customer Gateway
2. **In Azure**: Update `vpn.tf` with AWS details:
   - AWS VPN Gateway public IP
   - AWS VPC CIDR
   - AWS BGP ASN
   - Pre-shared key

Update local network gateway:
```hcl
resource "azurerm_local_network_gateway" "aws" {
  gateway_address = "aws-vpn-ip"  # AWS VGW public IP
  address_space   = ["10.0.0.0/16"]  # AWS VPC CIDR
  bgp_settings {
    asn                = 65001
    bgp_peering_address = "169.254.10.1"  # From AWS config
  }
}
```

Apply changes:
```bash
terraform apply -var="enable_vpn_gateway=true"
```

## Azure NetApp Files Cache Volume (Preview)

Cache volumes provide transparent caching of cloud data. Setup script available:

```bash
# Run cache volume setup script
bash anf_cache_setup.sh
```

Configure:
- External origin (S3, Azure Blob, HTTPS)
- Cache size (typically 1-10% of source)
- Change detection frequency

## Monitoring and Maintenance

### Cluster Health

```bash
# Check cluster status
az aks show -g cognitive-teleportation-poc-rg-dev \
  -n cognitive-teleportation-poc-aks-dev

# View node pool status
az aks nodepool list -g cognitive-teleportation-poc-rg-dev \
  --cluster-name cognitive-teleportation-poc-aks-dev
```

### Storage Monitoring

```bash
# Check ANF volume usage
az netappfiles volume show \
  --resource-group cognitive-teleportation-poc-rg-dev \
  --account-name cognitiveteleopocdev \
  --pool-name cognitive-teleportation-poc-cp-dev \
  --volume-name cognitive-teleportation-poc-mw-vol-dev
```

### Network Monitoring

```bash
# Check VPN connection status
az network vpn-connection show \
  --resource-group cognitive-teleportation-poc-rg-dev \
  --name cognitive-teleportation-poc-aws-s2s-dev
```

## Cost Optimization

### GPU Node Autoscaling

GPU nodes are expensive. Configure autoscaling to minimize costs:

```hcl
aks_gpu_pool_min_count     = 0    # Scale to 0 when not in use
aks_gpu_pool_max_count     = 2    # Never exceed 2 nodes
aks_gpu_pool_desired_count = 1    # Start with 1 node
```

### ANF Tier Selection

- **Standard**: $0.50/GiB/month (suitable for batch processing)
- **Premium**: $1.50/GiB/month (good for mixed workloads)
- **Ultra**: $2.50/GiB/month (required for <100ms latency)

Current config uses Ultra tier. Adjust in `anf.tf`:
```hcl
service_level = "Ultra"  # Change to "Premium" or "Standard"
```

### VPN Gateway Sizing

VPN Gateway SKUs:
- VpnGw1: $32/month (good for dev/test)
- VpnGw2: $50/month (production standard)
- VpnGw3: $65/month (high throughput)

## Troubleshooting

### AKS Cluster Issues

```bash
# Check cluster status and events
kubectl get nodes -o wide
kubectl describe nodes

# View system pods
kubectl get pods -n kube-system

# Check kubelet logs on node
az aks command invoke \
  -g cognitive-teleportation-poc-rg-dev \
  -n cognitive-teleportation-poc-aks-dev \
  -c "kubectl logs -n kube-system -l k8s-app=kubelet"
```

### ANF Mount Issues

```bash
# Test NFS connectivity from AKS node
kubectl run -it --image=ubuntu:22.04 --rm test-nfs -- bash
apt-get update && apt-get install -y nfs-common
mount -t nfs4 <anf-ip>:/ /mnt/test

# Check ANF volume export policy
az netappfiles volume show \
  --resource-group cognitive-teleportation-poc-rg-dev \
  --account-name cognitiveteleopocdev \
  --pool-name cognitive-teleportation-poc-cp-dev \
  --volume-name cognitive-teleportation-poc-mw-vol-dev \
  --query 'exportPolicy'
```

### VPN Connection Issues

```bash
# Check connection status
az network vpn-connection show \
  --resource-group cognitive-teleportation-poc-rg-dev \
  --name cognitive-teleportation-poc-aws-s2s-dev \
  --query 'connectionStatus'

# View diagnostic logs
az network vpn-connection list-ike-sas \
  --resource-group cognitive-teleportation-poc-rg-dev \
  --name cognitive-teleportation-poc-aws-s2s-dev
```

## Cleanup

To destroy all resources:

```bash
terraform destroy
```

**WARNING**: This permanently deletes all resources including:
- AKS cluster and data
- ANF volumes and data
- VPN Gateway
- Virtual Network and subnets

Backup important data before destruction.

## File Structure

```
infrastructure/azure/terraform/
├── main.tf                    # Provider, resource group
├── variables.tf               # Variable definitions
├── vnet.tf                    # Virtual Network, subnets, NSGs
├── aks.tf                     # AKS cluster, node pools, NVIDIA operator
├── anf.tf                     # NetApp account, volumes, cache setup
├── vpn.tf                     # VPN gateway, connections
├── outputs.tf                 # Output values
├── terraform.tfvars.example   # Example variables
├── README.md                  # This file
├── anf_cache_setup.sh         # Cache volume setup script (generated)
└── .gitignore                 # Git ignore patterns
```

## Production Deployment Checklist

- [ ] Configure remote state backend in S3/Azure Blob
- [ ] Enable state locking
- [ ] Set up Azure DevOps/GitHub Actions pipeline
- [ ] Configure Azure Policy for compliance
- [ ] Enable Azure Monitor/Log Analytics
- [ ] Set up alerting for cluster health
- [ ] Configure private endpoint for API server
- [ ] Implement Azure RBAC for access control
- [ ] Enable network policies for pod-to-pod security
- [ ] Configure backup/disaster recovery
- [ ] Review and approve cost projections
- [ ] Plan capacity growth
- [ ] Document runbooks for common operations

## Support and Documentation

- [Terraform Azure Provider Documentation](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs)
- [Azure Kubernetes Service Documentation](https://docs.microsoft.com/en-us/azure/aks/)
- [Azure NetApp Files Documentation](https://docs.microsoft.com/en-us/azure/azure-netapp-files/)
- [Azure VPN Gateway Documentation](https://docs.microsoft.com/en-us/azure/vpn-gateway/)

## License

This Terraform configuration is part of the Cognitive Teleportation PoC project.

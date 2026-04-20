# Terraform Quick Reference

## File Organization

```
terraform/
├── main.tf                     # Azure provider, resource group, locals
├── variables.tf                # Variable definitions with defaults & validation
├── vnet.tf                     # VNet, subnets (AKS, ANF, Gateway), NSG
├── aks.tf                      # AKS cluster, system/GPU node pools, GPU Operator
├── anf.tf                      # NetApp account, capacity pool, volumes
├── vpn.tf                      # VPN gateway, site-to-site connections
├── outputs.tf                  # Output values for cluster access & info
├── terraform.tfvars.example    # Example variable values (copy & customize)
├── .gitignore                  # Prevent committing secrets & state files
├── README.md                   # Comprehensive documentation
├── DEPLOYMENT_GUIDE.md         # Step-by-step deployment instructions
└── QUICK_REFERENCE.md          # This file
```

## Key Resources Created

### Networking
- Resource Group (eastus2)
- Virtual Network (10.1.0.0/16)
- AKS Subnet (10.1.1.0/24)
- ANF Subnet (10.1.2.0/26) - delegated
- Gateway Subnet (10.1.255.0/27)
- Network Security Group (ANF traffic control)

### Compute
- AKS Cluster (Kubernetes 1.29)
  - System node pool: 2x Standard_D4s_v5
  - GPU node pool: 0-2x Standard_ND96asr_v4 (auto-scaling)
  - Workload identity enabled
  - Azure CNI networking
- NVIDIA GPU Operator (Helm)

### Storage
- NetApp Account
- Capacity Pool (4 TiB, Ultra tier)
- Model Weights Volume (500 GiB, NFSv4.1)
- Cache Volume support (preview, setup script)

### Connectivity
- VPN Gateway (VpnGw2, 50-100 Mbps)
- Public IP
- Site-to-Site VPN (AWS configured)
- BGP routing

## Common Commands

### Initialize & Plan
```bash
terraform init                          # Download providers
terraform fmt -r .                      # Format code
terraform validate                      # Check syntax
terraform plan -out=tfplan             # Create plan
terraform show tfplan                  # View plan
```

### Deploy & Manage
```bash
terraform apply tfplan                 # Deploy infrastructure
terraform output                        # View all outputs
terraform output -raw anf_model_weights_nfs_mount_path  # Get NFS mount
terraform state list                    # List all resources
terraform state show azurerm_kubernetes_cluster.main    # Show specific resource
```

### Update Configuration
```bash
terraform apply -var="aks_gpu_pool_max_count=4"         # Scale GPU nodes
terraform apply -var="enable_vpn_gateway=false"         # Disable VPN
terraform apply -var="kubernetes_version=1.30"         # Upgrade K8s
```

### Cleanup
```bash
terraform destroy                       # Delete all resources
terraform destroy -auto-approve         # Destroy without confirmation
```

## Variable Quick Reference

### Essential Variables
```hcl
project_name      = "cognitive-teleportation-poc"
environment       = "dev"              # dev/staging/prod
azure_region      = "eastus2"
kubernetes_version = "1.29"
```

### Sizing Variables
```hcl
vnet_cidr             = "10.1.0.0/16"
aks_subnet_cidr       = "10.1.1.0/24"
anf_subnet_cidr       = "10.1.2.0/26"
gateway_subnet_cidr   = "10.1.255.0/27"
aws_cidr              = "10.0.0.0/16"
```

### AKS Sizing
```hcl
aks_system_pool_vm_size    = "Standard_D4s_v5"    # 4 vCPU, 16 GB
aks_system_pool_node_count = 2
aks_gpu_pool_vm_size       = "Standard_ND96asr_v4" # 8x V100 GPUs
aks_gpu_pool_min_count     = 0                     # Auto-scale to 0
aks_gpu_pool_max_count     = 2
aks_gpu_pool_desired_count = 1
```

### ANF Sizing
```hcl
anf_capacity_pool_size_tb = 4     # TiB
anf_volume_size_gb        = 500   # GiB
anf_volume_path           = "/model-weights"
```

### VPN Configuration
```hcl
vpn_gateway_sku   = "VpnGw2"
enable_vpn_gateway = true
```

## Critical Outputs

### Cluster Access
```bash
# Set kubeconfig
az aks get-credentials \
  --resource-group $(terraform output -raw resource_group_name) \
  --name $(terraform output -raw aks_cluster_name)

# Verify access
kubectl get nodes
```

### ANF Mount Information
```bash
terraform output -raw anf_model_weights_nfs_mount_path
# Output: <ip-address>:/model-weights

# Use in Kubernetes
nfs:
  server: <ip-address>
  path: /model-weights
```

### VPN Details
```bash
terraform output vpn_gateway_public_ip
terraform output vpn_gateway_bgp_asn
terraform output vpn_gateway_bgp_peering_address
```

## Post-Deployment Checklist

- [ ] Configure kubectl: `az aks get-credentials ...`
- [ ] Verify cluster: `kubectl get nodes`
- [ ] Check GPU availability: `kubectl get nodes -L nvidia.com/gpu`
- [ ] Mount ANF volume: Create PVC with NFS config
- [ ] Configure VPN connection to AWS (if needed)
- [ ] Deploy GPU Operator (auto-deployed by Terraform)
- [ ] Set up monitoring (Azure Monitor)
- [ ] Configure backup/disaster recovery
- [ ] Review cost projections
- [ ] Lock Terraform state file

## Troubleshooting Quick Links

| Issue | Command |
|-------|---------|
| AKS node issues | `az aks show -g <rg> -n <cluster>` |
| GPU not available | `kubectl get nodes -L nvidia.com/gpu` |
| ANF not mounting | `kubectl describe pvc model-weights-pvc` |
| VPN not connecting | `az network vpn-connection show --query connectionStatus` |
| State file issues | `terraform state list` / `terraform refresh` |

## State Management

### Remote State (Production)
Configure in `main.tf`:
```hcl
backend "azurerm" {
  resource_group_name  = "terraform"
  storage_account_name = "tfstate"
  container_name       = "tfstate"
  key                  = "azure.tfstate"
}
```

### State Locking
State file is locked during apply to prevent concurrent modifications.

### Sensitive Outputs
- Kubeconfig is sensitive (don't log/commit)
- Use: `terraform output aks_kubeconfig` with care

## Cost Optimization Tips

1. **GPU Nodes**: Set `min_count=0` to auto-scale to zero
2. **ANF Tier**: Use Standard/Premium instead of Ultra if latency permits
3. **VPN Gateway**: Disable if not needed: `enable_vpn_gateway=false`
4. **System Pool**: Keep at 2 nodes minimum (HA requirement)
5. **Regional**: eastus2 is lower cost than westus2

## Security Notes

1. Never commit `terraform.tfvars` to git
2. Rotate VPN pre-shared keys regularly
3. Use RBAC for AKS access control
4. Enable Azure Policy for compliance
5. Use workload identity instead of service account keys
6. Regularly update Kubernetes version
7. Review and minimize NSG rules
8. Enable Azure Defender for container security

## Version Requirements

```
Terraform >= 1.6.0
AzureRM Provider ~> 3.100
Kubernetes Provider ~> 2.25
Helm Provider ~> 2.12
```

Update providers:
```bash
terraform init -upgrade
```

## Documentation Links

- **Terraform Registry**: https://registry.terraform.io/providers/hashicorp/azurerm
- **AKS**: https://learn.microsoft.com/en-us/azure/aks/
- **ANF**: https://learn.microsoft.com/en-us/azure/azure-netapp-files/
- **VPN Gateway**: https://learn.microsoft.com/en-us/azure/vpn-gateway/
- **Kubernetes Workload Identity**: https://learn.microsoft.com/en-us/azure/aks/workload-identity-overview

## Quick Troubleshooting

```bash
# Validate Terraform syntax
terraform validate

# Format check
terraform fmt -check -r .

# Check what would change
terraform plan -detailed-exitcode

# View specific resource
terraform show -json | jq '.resources[] | select(.address=="azurerm_kubernetes_cluster.main")'

# Recreate specific resource
terraform taint azurerm_kubernetes_cluster.main
terraform apply

# Debug provider
TF_LOG=DEBUG terraform apply
```

## Standard Variable Override Pattern

Copy any variable to override:
```bash
# Single override
terraform apply -var="aks_gpu_pool_max_count=4"

# Multiple overrides
terraform apply \
  -var="kubernetes_version=1.30" \
  -var="aks_gpu_pool_max_count=4" \
  -var="enable_vpn_gateway=false"
```

## Implementation Notes

- AKS uses Azure CNI (pods get IPs from VNet)
- GPU driver is pre-installed on GPU nodes; GPU Operator adds CUDA/toolkit
- ANF uses NFSv4.1 with Unix security style (POSIX permissions)
- VPN uses IKEv2 with AES256 encryption
- All resources tagged with project/environment for tracking
- System pool has CriticalAddonsOnly taint; GPU pool has nvidia.com/gpu taint
- Workload identity allows pod auth without managing secrets


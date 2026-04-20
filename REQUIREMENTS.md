# REQUIREMENTS.md — Prerequisites, Dependencies, and Versions

This document lists every prerequisite needed to deploy the Cognitive Teleportation PoC. All versions are current as of April 2026. Pin to these versions or newer.

---

## 1. Cloud Accounts and Access

### AWS
- [ ] AWS account with billing enabled
- [ ] IAM user or role with permissions for: EKS, FSxN, EC2 (GPU instances), VPC, Direct Connect, IAM, S3, SageMaker (optional)
- [ ] Service quotas approved for GPU instances:
  - `p4d.24xlarge`: At least 1 instance (96 vCPUs)
  - Or `p5.48xlarge`: At least 1 instance (192 vCPUs)
  - Check: `aws service-quotas get-service-quota --service-code ec2 --quota-code L-417A185B`
- [ ] Region: `us-east-1` recommended (best GPU availability and peering options)

### Azure
- [ ] Azure subscription with billing enabled
- [ ] Service Principal or Managed Identity with permissions for: AKS, ANF, Virtual Network, ExpressRoute, Resource Groups
- [ ] Quota approved for GPU VMs:
  - `Standard_ND96asr_v4` (A100): At least 96 vCPUs in ND family
  - Or `Standard_ND96isr_H100_v5` (H100): At least 96 vCPUs
  - Check: Azure Portal > Subscription > Usage + quotas
- [ ] **ANF Cache Volume preview feature registered**:
  ```bash
  az feature register --namespace Microsoft.NetApp --name ANFCacheVolumesExternal
  az provider register --namespace Microsoft.NetApp
  ```
- [ ] Region: `eastus2` recommended (ANF availability, peering options)

### NVIDIA
- [ ] NGC account (https://ngc.nvidia.com)
- [ ] NGC API Key for pulling NIM containers:
  ```bash
  export NGC_API_KEY=nvapi-xxxxxxxxxx
  ```
- [ ] NVIDIA AI Enterprise license (for production NIM deployment; evaluation available)

---

## 2. CLI Tools (Local Machine)

| Tool | Minimum Version | Installation | Purpose |
|------|----------------|--------------|---------|
| `terraform` | >= 1.6.0 | https://developer.hashicorp.com/terraform/install | Infrastructure provisioning |
| `aws` (AWS CLI) | >= 2.15.0 | `brew install awscli` or https://aws.amazon.com/cli/ | AWS resource management |
| `az` (Azure CLI) | >= 2.60.0 | `brew install azure-cli` or https://learn.microsoft.com/en-us/cli/azure/install-azure-cli | Azure resource management |
| `kubectl` | >= 1.29.0 | `brew install kubectl` | Kubernetes cluster management |
| `eksctl` | >= 0.175.0 | `brew install eksctl` | EKS cluster creation |
| `helm` | >= 3.14.0 | `brew install helm` | Kubernetes package management |
| `docker` | >= 25.0.0 | https://docs.docker.com/get-docker/ | Container building and testing |
| `jq` | >= 1.7 | `brew install jq` | JSON processing in scripts |
| `python` | >= 3.10 | https://www.python.org/downloads/ | Fine-tuning scripts, utilities |
| `pip` | >= 23.0 | Included with Python | Python package management |

### Kubectl Context Setup
```bash
# AWS EKS context
aws eks update-kubeconfig --name cognitive-teleportation --region us-east-1 --alias aws

# Azure AKS context
az aks get-credentials --resource-group $RG --name cognitive-teleportation --context azure
```

---

## 3. Terraform Providers

### AWS Provider
```hcl
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.40"
    }
  }
}
```

### Azure Provider
```hcl
terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.100"
    }
  }
}
```

### Helm Provider (for both)
```hcl
terraform {
  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.12"
    }
  }
}
```

---

## 4. Kubernetes Components

### NVIDIA GPU Operator
- **Version**: >= 24.6.2
- **Helm chart**: `nvidia/gpu-operator`
- **Helm repo**: `https://helm.ngc.nvidia.com/nvidia`
- **Prerequisites**: GPU-capable node pool created first

### NetApp Astra Trident
- **Version**: >= 24.02
- **Helm chart**: `netapp-trident/trident-operator`
- **Helm repo**: `https://netapp.github.io/trident-helm-chart`
- **On EKS**: Also available as EKS managed add-on via AWS Marketplace
- **On AKS**: Install via Helm

### NIM Operator (Optional — for production-style deployment)
- **Repository**: `https://github.com/NVIDIA/k8s-nim-operator`
- **Helm chart**: Available in NIM operator repo
- **Alternative**: Direct YAML manifests or Helm charts from `nim-deploy` repo

---

## 5. Storage Requirements

### FSx for NetApp ONTAP (AWS)
| Parameter | Requirement |
|-----------|------------|
| Deployment type | Multi-AZ (recommended) or Single-AZ |
| Storage capacity | >= 1 TiB SSD |
| Throughput capacity | >= 512 MB/s (1024 MB/s recommended) |
| SVM count | 1 (default) |
| NFS versions | NFSv4.1 enabled |
| Intercluster LIFs | Configured for FlexCache peering |
| ONTAP version | 9.15.1P5+ for write-back (9.17.1P1+ recommended) |

### Azure NetApp Files
| Parameter | Requirement |
|-----------|------------|
| Service level | Ultra (128 MB/s per TiB) |
| Capacity pool | >= 4 TiB (ANF minimum) |
| Volume size | >= 500 GiB for model weights |
| Delegated subnet | /26 or larger (minimum 7 free IPs for cache volumes) |
| NFS version | NFSv4.1 |
| Cache volume | External origin feature flag registered |

---

## 6. Network Requirements

### Cross-Cloud Connectivity
| Component | Requirement |
|-----------|------------|
| AWS Direct Connect | 1 Gbps or 10 Gbps dedicated connection |
| Azure ExpressRoute | 1 Gbps or 10 Gbps circuit |
| Colocation exchange | Megaport, Equinix Fabric, or Console Connect |
| WAN RTT | < 100ms (for write-back; < 40ms recommended) |

### PoC Alternative (VPN)
| Component | Requirement |
|-----------|------------|
| AWS VPN Gateway | Configured in FSxN VPC |
| Azure VPN Gateway | VpnGw2 or higher |
| IPsec tunnels | 2 (for redundancy) |

### VNet/VPC Requirements
| Cloud | CIDR | Notes |
|-------|------|-------|
| AWS VPC | 10.0.0.0/16 | EKS + FSxN subnets |
| Azure VNet | 10.1.0.0/16 | AKS + ANF delegated subnet |
| No overlap | Ensure CIDRs don't conflict | Required for peering/VPN |

### Security Groups / NSG Rules
| Direction | Protocol | Port | Purpose |
|-----------|----------|------|---------|
| Bidirectional | TCP | 11104 | ONTAP intercluster |
| Bidirectional | TCP | 11105 | ONTAP data transfer |
| Bidirectional | HTTPS | 443 | Management API |
| Bidirectional | ICMP | - | Health checks |
| Inbound (K8s) | TCP | 2049 | NFS mount |
| Inbound (UI) | TCP | 7860 | Gradio chat interface |
| Inbound (NIM) | TCP | 8000 | NIM API (internal only) |

---

## 7. Python Dependencies

### Fine-Tuning Environment
```
# fine-tuning/requirements.txt
torch>=2.2.0
transformers>=4.40.0
peft>=0.10.0
datasets>=2.18.0
accelerate>=0.28.0
bitsandbytes>=0.43.0
safetensors>=0.4.2
nemo-toolkit[all]>=2.0.0
sentencepiece>=0.2.0
protobuf>=4.25.0
wandb>=0.16.0
```

### Chat UI
```
# chat-ui/requirements.txt
gradio>=4.25.0
openai>=1.14.0
```

### Utility Scripts
```
# scripts/requirements.txt
boto3>=1.34.0
azure-identity>=1.15.0
azure-mgmt-netapp>=12.0.0
kubernetes>=29.0.0
rich>=13.7.0
```

---

## 8. Container Images

| Image | Tag | Source | Purpose |
|-------|-----|--------|---------|
| `nvcr.io/nvidia/nim/nemotron-3-nano-30b-a3b` | Latest stable | NGC | Inference |
| `nvcr.io/nvidia/nemo` | `25.11.nemotron_3_nano` or `dev` | NGC | Fine-tuning |
| `python` | `3.11-slim` | Docker Hub | Chat UI base |
| `nvidia/gpu-operator` | `v24.6.2` | NGC Helm | GPU management |
| `netapp/trident-operator` | `24.02` | NetApp Helm | Storage CSI |

### NGC Authentication for Pulling Images
```bash
docker login nvcr.io -u '$oauthtoken' -p $NGC_API_KEY

# For Kubernetes (create image pull secret)
kubectl create secret docker-registry ngc-secret \
  --docker-server=nvcr.io \
  --docker-username='$oauthtoken' \
  --docker-password=$NGC_API_KEY \
  --namespace cognitive-teleportation
```

---

## 9. GPU Hardware Minimum Requirements

### For Nemotron-3-Nano-30B Inference
| Precision | Minimum VRAM | Recommended GPU | Min GPU Count |
|-----------|-------------|-----------------|---------------|
| BF16 | 64GB | H100 80GB | 1 |
| FP8 | 32GB | A100 40GB | 1 |
| NVFP4 | 20GB | A100 40GB or L40S | 1 |

### For LoRA Fine-Tuning (Nemotron-3-Nano-30B)
| Method | Minimum VRAM | Recommended Setup |
|--------|-------------|-------------------|
| LoRA (rank 16) | 40GB | 1x A100 80GB |
| QLoRA (rank 16) | 24GB | 1x A100 40GB |
| Full SFT | 640GB | 8x A100 80GB |

---

## 10. Cost Budget

### Minimum PoC Budget
| Component | Cost | Duration | Total |
|-----------|------|----------|-------|
| GPU compute (AWS + Azure) | ~$60/hr combined | 20 hours | $1,200 |
| FSxN storage | ~$6/day | 5 days | $30 |
| ANF storage | ~$8/day | 5 days | $40 |
| Cross-cloud networking (VPN) | ~$5/day | 5 days | $25 |
| NGC / NVIDIA (eval license) | Free | - | $0 |
| **Total minimum PoC** | | | **~$1,300** |

### Production-Realistic Budget
| Component | Cost | Duration | Total |
|-----------|------|----------|-------|
| GPU compute (AWS + Azure) | ~$120/hr combined | 40 hours | $4,800 |
| FSxN storage (2TB) | ~$12/day | 30 days | $360 |
| ANF storage (2TB Ultra) | ~$16/day | 30 days | $480 |
| ExpressRoute + Direct Connect | ~$50/day | 30 days | $1,500 |
| **Total 30-day pilot** | | | **~$7,140** |

---

## 11. Pre-Flight Checklist

Run this checklist before starting deployment:

```bash
# 1. Verify CLI tools
terraform version     # >= 1.6.0
aws --version         # >= 2.15.0
az version            # >= 2.60.0
kubectl version       # >= 1.29.0
eksctl version        # >= 0.175.0
helm version          # >= 3.14.0
docker version        # >= 25.0.0
python3 --version     # >= 3.10

# 2. Verify cloud authentication
aws sts get-caller-identity
az account show
docker login nvcr.io -u '$oauthtoken' -p $NGC_API_KEY

# 3. Verify GPU quotas
aws service-quotas get-service-quota --service-code ec2 --quota-code L-417A185B --region us-east-1
az vm list-usage --location eastus2 -o table | grep -i "ND\|NC"

# 4. Verify ANF cache volume feature flag
az feature show --namespace Microsoft.NetApp --name ANFCacheVolumesExternal --query properties.state

# 5. Verify NGC API key works
curl -s -H "Authorization: Bearer $NGC_API_KEY" https://api.ngc.nvidia.com/v2/org | jq .requestStatus
```

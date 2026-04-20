# CLAUDE.md — Cognitive Teleportation PoC

## Project Overview

This repository implements a proof-of-concept for the "Cross-Cloud Cognitive Persistence Layer" architecture described in the blog post "The Cross-Cloud Cognitive Persistence Layer: How FlexCache Technology Enables Hybrid Multi-Cloud AI Model Weight Sharing and Version Control."

The PoC demonstrates that model weights fine-tuned in one cloud can be served for inference in another cloud through NetApp FlexCache-based caching — with zero file copies, zero code changes to inference engines, and zero custom middleware.

## Architecture Summary

```
AWS (Training + Origin)                    Azure (Inference + Cache)
┌─────────────────────────┐                ┌─────────────────────────┐
│ EKS Cluster             │                │ AKS Cluster             │
│ ┌─────────────────────┐ │                │ ┌─────────────────────┐ │
│ │ NeMo Fine-Tuning    │ │                │ │ NIM Inference Pod   │ │
│ │ (GPU Node Pool)     │ │                │ │ (GPU Node Pool)     │ │
│ └────────┬────────────┘ │                │ └────────┬────────────┘ │
│          │ writes        │                │          │ reads         │
│ ┌────────▼────────────┐ │  FlexCache     │ ┌────────▼────────────┐ │
│ │ FSx for NetApp      │ │◄──────────────►│ │ ANF Cache Volume    │ │
│ │ ONTAP (Origin)      │ │  (on-demand)   │ │ (External Origin)   │ │
│ └─────────────────────┘ │                │ └─────────────────────┘ │
│                         │                │                         │
│ ┌─────────────────────┐ │                │ ┌─────────────────────┐ │
│ │ Gradio Chat UI      │ │                │ │ Gradio Chat UI      │ │
│ └─────────────────────┘ │                │ └─────────────────────┘ │
└─────────────────────────┘                └─────────────────────────┘
         │                                          │
         └──── ExpressRoute + Direct Connect ───────┘
              (via Megaport/Equinix Fabric)
```

## What This Proves

1. **Cognitive Teleportation**: Model weights fine-tuned on AWS appear in Azure without copying
2. **Zero Code Changes**: NIM loads weights from NFS path — doesn't know or care it's a cache volume
3. **LoRA Adapter Mobility**: Small adapter files (~300-500MB) transfer near-instantly through cache
4. **Bidirectional Flow**: Azure fine-tuning writes back to FSxN origin, available to AWS
5. **Git for Cognition**: ONTAP snapshots provide version control for model weight directories

## Key Model

**Nemotron-3-Nano-30B-A3B** (NVIDIA)
- 31.6B total parameters, 3.2B active (Mixture of Experts)
- 64GB VRAM in BF16 (single H100 80GB)
- Available as NIM container and in NeMo Framework format
- Supports LoRA fine-tuning and NIM_PEFT_SOURCE adapter loading
- 1M token context length

## Technology Stack

| Layer | AWS | Azure |
|-------|-----|-------|
| Kubernetes | EKS | AKS |
| GPU Instances | P4d (A100) / P5 (H100) | ND A100 v4 / ND H100 v5 |
| GPU Management | NVIDIA GPU Operator | NVIDIA GPU Operator |
| Storage | FSx for NetApp ONTAP | Azure NetApp Files |
| CSI Driver | Astra Trident (EKS add-on) | Astra Trident |
| Inference | NVIDIA NIM | NVIDIA NIM |
| Fine-Tuning | NeMo Framework on EKS | Azure ML / NeMo on AKS |
| Chat UI | Gradio | Gradio |
| Cross-Cloud Network | Direct Connect | ExpressRoute |
| Peering Exchange | Megaport / Equinix Fabric | Megaport / Equinix Fabric |

## Coding Standards

### Infrastructure as Code
- **Terraform** for all cloud infrastructure (EKS, AKS, FSxN, ANF, networking)
- Terraform version: >= 1.6.0
- Use modules for reusable components
- State stored in remote backend (S3 for AWS, Azure Storage for Azure)
- All resources tagged with `project: cognitive-teleportation-poc`, `environment: dev`

### Kubernetes Manifests
- YAML format, one resource per file
- Namespace: `cognitive-teleportation` on both clusters
- Use Kustomize overlays for environment-specific config
- PersistentVolumeClaims reference Trident StorageClasses
- GPU resource requests use `nvidia.com/gpu: 1` (or more as needed)

### Scripts
- Bash scripts for orchestration and setup
- `set -euo pipefail` at the top of every script
- All scripts idempotent (safe to re-run)
- Logging to stdout with timestamps
- Exit codes: 0 = success, 1 = error, 2 = prerequisite missing

### Python
- Python >= 3.10
- Use `requirements.txt` with pinned versions
- Type hints on all function signatures
- Docstrings on all public functions

### Security
- No credentials in code or config files — use cloud-native identity (IAM roles, managed identity)
- NFS export policies restrict access to specific subnets
- Kubernetes NetworkPolicies isolate namespaces
- ONTAP intercluster peering uses encrypted connections
- All container images pinned to specific digests, not `latest`

## Directory Structure

```
cognitive-teleportation-poc/
├── CLAUDE.md              # This file — project context for Claude
├── SKILLS.md              # Technology reference for all components
├── REQUIREMENTS.md        # Prerequisites, versions, and dependencies
├── README.md              # User-facing documentation
├── LICENSE
├── docs/
│   ├── architecture.md    # Detailed architecture documentation
│   ├── whitepaper.md      # Technical whitepaper
│   ├── prerequisites.md   # Setup prerequisites
│   └── demo-walkthrough.md
├── infrastructure/
│   ├── aws/terraform/     # EKS, FSxN, networking
│   ├── azure/terraform/   # AKS, ANF, cache volumes, networking
│   └── networking/        # Cross-cloud peering documentation
├── kubernetes/
│   ├── aws/               # NIM, PVCs, Gradio for AWS
│   ├── azure/             # NIM, PVCs, Gradio for Azure
│   └── common/            # GPU Operator, Trident, shared configs
├── fine-tuning/
│   ├── aws/               # NeMo fine-tuning jobs for EKS
│   ├── azure/             # Azure ML / NeMo fine-tuning for AKS
│   └── dataset/           # Sample training data
├── chat-ui/
│   ├── Dockerfile
│   ├── app.py             # Gradio chat interface
│   └── requirements.txt
├── scripts/               # Setup, deployment, and demo scripts
└── .github/workflows/     # CI validation
```

## Important Caveats

- **ANF Cache Volumes with external origins are in preview** (feature flag: `ANFCacheVolumesExternal`). Feature behavior may change before GA.
- **Write-back mode** requires the origin to run ONTAP 9.15.1P5+ (9.17.1P1+ recommended for production).
- **Write-back file size boundary**: 100GB per file. Use sharded SafeTensors for larger models.
- **Cross-cloud networking** requires ExpressRoute + Direct Connect via colocation exchange. For PoC/dev, VPN is acceptable but slower.
- **GPU availability** may require quota increases in both AWS and Azure.

## Commands Reference

```bash
# Setup AWS infrastructure
cd infrastructure/aws/terraform && terraform init && terraform apply

# Setup Azure infrastructure
cd infrastructure/azure/terraform && terraform init && terraform apply

# Install GPU Operator and Trident on both clusters
./scripts/setup-aws.sh
./scripts/setup-azure.sh

# Deploy NIM and Gradio on AWS
kubectl --context aws apply -k kubernetes/aws/

# Run fine-tuning on AWS
kubectl --context aws apply -f fine-tuning/aws/nemo-finetune-job.yaml

# Verify cache sync on Azure
./scripts/verify-cache-sync.sh

# Deploy NIM and Gradio on Azure
kubectl --context azure apply -k kubernetes/azure/

# Run end-to-end demo
./scripts/demo-e2e.sh
```

## Cost Estimates (PoC)

| Resource | Estimated Cost/Hour | Notes |
|----------|-------------------|-------|
| AWS P4d.24xlarge (8x A100) | ~$32/hr | Fine-tuning |
| AWS P4d.24xlarge (inference) | ~$32/hr | Can use smaller instance |
| Azure ND96asr_v4 (8x A100) | ~$27/hr | Inference |
| FSxN (1TB, SSD) | ~$0.25/hr | Origin storage |
| ANF (1TB, Premium) | ~$0.35/hr | Cache volume |
| ExpressRoute (1Gbps) | ~$0.07/hr | Cross-cloud link |
| **Total PoC runtime** | **~$92/hr** | **Tear down when not in use** |

Estimated total for a 2-day PoC: ~$1,500-2,000 (assuming 16-20 hours of active use).

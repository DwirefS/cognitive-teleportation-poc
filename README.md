# Cognitive Teleportation PoC

**Cross-Cloud AI Model Weight Sharing Using FlexCache Technology**

This repository implements a proof-of-concept for the architecture described in the blog post [The Cross-Cloud Cognitive Persistence Layer](https://www.linkedin.com/newsletters/agentic-ai-and-data-persistence). It demonstrates that AI model weights fine-tuned in one cloud can serve inference in another cloud through NetApp FlexCache-based caching — with zero file copies, zero code changes, and zero custom middleware.

---

## What This Demonstrates

1. **Cognitive Teleportation** — Model intelligence appears in a new cloud without copying the underlying data
2. **Zero Code Changes** — NVIDIA NIM loads weights from an NFS path; it doesn't know it's a cache volume
3. **LoRA Adapter Mobility** — Fine-tuned adapters (~300MB) transfer between clouds in seconds
4. **Bidirectional Flow** — Fine-tune on AWS, serve on Azure. Fine-tune on Azure, write-back to AWS.
5. **Git for Cognition** — ONTAP snapshots provide instant version control for model weights

## Architecture

```
┌─────────── AWS ───────────┐         ┌────────── Azure ──────────┐
│                            │         │                            │
│  EKS + GPU Nodes           │         │  AKS + GPU Nodes           │
│  ┌──────────────────────┐  │         │  ┌──────────────────────┐  │
│  │ NIM (Nemotron-3 30B) │  │         │  │ NIM (Nemotron-3 30B) │  │
│  │ + LoRA Adapters      │  │         │  │ + LoRA Adapters      │  │
│  └──────────┬───────────┘  │         │  └──────────┬───────────┘  │
│             │               │         │             │               │
│  ┌──────────▼───────────┐  │         │  ┌──────────▼───────────┐  │
│  │ FSxN (Origin)        │◄─┼─────────┼─►│ ANF Cache Volume     │  │
│  │ Model Weights        │  │FlexCache│  │ (External Origin)    │  │
│  │ LoRA Adapters        │  │         │  │                      │  │
│  │ Snapshots            │  │         │  │ Write-back enabled   │  │
│  └──────────────────────┘  │         │  └──────────────────────┘  │
│                            │         │                            │
│  Gradio Chat UI            │         │  Gradio Chat UI            │
└────────────────────────────┘         └────────────────────────────┘
```

## Quick Start

### Prerequisites
See [REQUIREMENTS.md](REQUIREMENTS.md) for complete prerequisites, versions, and GPU quota requirements.

### 1. Provision Infrastructure
```bash
# AWS
cd infrastructure/aws/terraform
terraform init && terraform apply

# Azure
cd infrastructure/azure/terraform
terraform init && terraform apply
```

### 2. Configure Kubernetes
```bash
./scripts/setup-aws.sh      # GPU Operator + Trident on EKS
./scripts/setup-azure.sh    # GPU Operator + Trident on AKS
```

### 3. Deploy Inference + Chat UI
```bash
kubectl --context aws apply -k kubernetes/aws/
kubectl --context azure apply -k kubernetes/azure/
```

### 4. Fine-Tune and Demonstrate
```bash
./scripts/demo-e2e.sh       # Full end-to-end demonstration
```

## Repository Structure

```
cognitive-teleportation-poc/
├── CLAUDE.md              # AI assistant context file
├── SKILLS.md              # Technology reference (all 15 technologies)
├── REQUIREMENTS.md        # Prerequisites, versions, dependencies
├── SECURITY.md            # Security model and compliance
├── docs/
│   └── whitepaper.md      # Technical whitepaper
├── infrastructure/        # Terraform for AWS + Azure
├── kubernetes/            # K8s manifests (NIM, PVCs, Gradio)
├── fine-tuning/           # NeMo training jobs + datasets
├── chat-ui/               # Gradio chat interface
└── scripts/               # Setup and demo automation
```

## Key Technologies

| Technology | Role |
|-----------|------|
| NVIDIA Nemotron-3-Nano-30B | Foundation model (31.6B params, 3.2B active) |
| NVIDIA NIM | Optimized inference container |
| NVIDIA NeMo Framework | Fine-tuning framework (LoRA) |
| FSx for NetApp ONTAP | Model weight origin storage (AWS) |
| Azure NetApp Files | Cache volume + inference storage (Azure) |
| FlexCache | On-demand cross-cloud caching |
| Astra Trident | Kubernetes CSI driver for NetApp storage |
| ONTAP Snapshots/Clones | Version control for model weights |

## Cost Estimate

Minimum PoC (20 hours active use): **~$1,300**
See [REQUIREMENTS.md](REQUIREMENTS.md) for detailed cost breakdown.

## Blog Post

This PoC accompanies the blog post published on the [Agentic AI and Data Persistence](https://www.linkedin.com/newsletters/agentic-ai-and-data-persistence) LinkedIn newsletter.

## License

Apache 2.0 — See [LICENSE](LICENSE)

## Disclaimer

This is a proof-of-concept implementation. ANF Cache Volumes with external origins are currently in preview (feature flag: `ANFCacheVolumesExternal`). Feature behavior and SLA coverage may change before general availability. Performance numbers cited are illustrative and environment-dependent. This implementation does not constitute an endorsement or guarantee by NetApp, NVIDIA, Microsoft, or Amazon. Validate all configurations in your environment before production deployment.

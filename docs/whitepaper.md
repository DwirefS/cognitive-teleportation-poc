# Cognitive Teleportation: A Reference Implementation for Cross-Cloud AI Model Weight Sharing Using FlexCache Technology

## Technical Whitepaper — Proof of Concept

**Author**: D — Enterprise/Cloud/AI Architect, NetApp
**Date**: April 2026
**Version**: 1.0
**Status**: PoC Reference Architecture

---

## Abstract

This whitepaper describes the reference implementation for a cross-cloud AI model weight sharing architecture using Azure NetApp Files (ANF) Cache Volumes with FSx for NetApp ONTAP (FSxN) as the origin. The implementation deploys NVIDIA Nemotron-3-Nano-30B across two clouds (AWS and Azure), fine-tunes the model using LoRA adapters, and demonstrates that fine-tuned intelligence transfers between clouds through the cache layer without file copies, custom pipelines, or application code changes.

The PoC validates three core concepts introduced in the companion blog post: Cognitive Teleportation (on-demand model weight availability across cloud boundaries), Git for Cognition (snapshot-based version control for model weight directories), and the Cross-Cloud Cognitive Persistence Layer (FlexCache as a transparent, storage-native data plane for AI model lifecycle management).

---

## 1. Problem Statement

### 1.1 The Multi-Cloud AI Challenge

Enterprises deploying AI across multiple clouds face a fundamental data logistics problem. Model weights — the binary artifacts encoding a model's learned intelligence — must be accessible wherever inference or fine-tuning occurs. Today, this typically involves:

- Copying model weight files between clouds via S3 sync, rsync, or custom ETL pipelines
- Maintaining versioned copies in each cloud's native object store
- Building synchronization logic to keep copies consistent
- Managing egress costs, pipeline failures, and version drift

For a portfolio of 50-100 specialized models ranging from 3GB to 230GB each, the storage redundancy, egress costs, and operational complexity are substantial.

### 1.2 What This PoC Demonstrates

This implementation proves that FlexCache-based cache volumes can replace the entire copy-and-sync paradigm with a transparent, on-demand caching layer that operates below the application and is invisible to the AI frameworks consuming the model weights.

**Specific claims validated:**

1. NVIDIA NIM loads model weights from an NFS-mounted ANF cache volume identically to how it loads from local storage — zero code changes
2. LoRA adapters fine-tuned on AWS and saved to FSxN appear in Azure through the cache volume and are loadable by NIM via NIM_PEFT_SOURCE
3. Write-back mode allows fine-tuning outputs in Azure to propagate to the FSxN origin, making them available to the AWS deployment
4. ONTAP snapshots provide instant, zero-copy version control for the model weight directory
5. Cache volume deletion removes the cached data surface from Azure — no permanent copies remain (aside from operational artifacts like compiled inference engines on local NVMe)

---

## 2. Architecture

### 2.1 Component Overview

The architecture spans two clouds connected by dedicated cross-cloud networking:

**AWS (Training + Origin)**
- Amazon EKS cluster with GPU-enabled node pool (P4d or P5 instances)
- FSx for NetApp ONTAP as persistent storage for model weights and adapters
- Astra Trident CSI driver providing PersistentVolume access to FSxN
- NVIDIA NeMo Framework for LoRA fine-tuning jobs
- NVIDIA NIM for inference
- Gradio-based chat UI for interactive validation

**Azure (Inference + Cache)**
- Azure Kubernetes Service with GPU-enabled node pool (ND A100 v4 or ND H100 v5)
- Azure NetApp Files with cache volume pointing at FSxN as external origin
- Astra Trident CSI driver providing PersistentVolume access to ANF
- NVIDIA NIM for inference with LoRA adapter support
- Azure ML for optional fine-tuning (write-back to origin)
- Gradio-based chat UI for interactive validation

**Cross-Cloud Networking**
- AWS Direct Connect peered with Azure ExpressRoute through a colocation exchange (Megaport or Equinix Fabric)
- Alternative for PoC: Site-to-site VPN between VPCs

### 2.2 Data Flow

```
Phase 1: Training (AWS)
  NeMo fine-tuning job → writes adapter to FSxN PV → adapter saved as SafeTensors

Phase 2: Cache Sync (Automatic)
  FSxN origin ← ANF cache volume metadata sync → Azure sees new adapter in directory listing

Phase 3: Inference (Azure)
  NIM pod mounts ANF cache volume → reads adapter → FlexCache fetches from FSxN on first access
  → subsequent reads served from Azure-local cache

Phase 4: Bidirectional (Azure → AWS)
  Azure ML fine-tuning → writes adapter to ANF cache volume (write-back enabled)
  → acknowledged locally at ~3ms → async replication to FSxN origin
  → AWS NIM picks up new adapter

Phase 5: Version Control
  ONTAP snapshot of FSxN model weight volume → instant, zero-copy
  → rollback by reverting to snapshot → branching by cloning from snapshot
```

### 2.3 Why Nemotron-3-Nano-30B

The model was selected for the PoC based on these criteria:

| Criterion | Nemotron-3-Nano-30B-A3B |
|-----------|-------------------------|
| Parameter count | 31.6B total / 3.2B active — substantial enough to be realistic |
| VRAM requirement | 64GB BF16, 32GB FP8 — fits on single H100 or A100 80GB |
| NIM availability | Yes — pre-built NIM container on NGC |
| LoRA support | Yes — via NeMo Framework and NIM NIM_PEFT_SOURCE |
| SageMaker availability | Yes — available in JumpStart catalog |
| Weight format | SafeTensors (standard) and .nemo (NVIDIA native) |
| Context length | 1M tokens — enterprise-grade |
| Architecture | Hybrid MoE — demonstrates modern model architecture |
| Open weights | Yes — can be self-hosted without license restrictions |

### 2.4 Why LoRA (Not Full Fine-Tuning) for the PoC

LoRA is the optimal choice for demonstrating cross-cloud weight sharing because:

1. **Small adapter files** (~200-500MB) transfer near-instantly through the cache, making the demo visually compelling
2. **Fast training** (hours, not days) keeps the PoC cycle time manageable
3. **Base model stays frozen** — only adapters move between clouds, which is the most common enterprise pattern
4. **Multiple adapters can coexist** — demonstrate domain-specific adapters (legal, medical, financial) all loaded simultaneously via NIM_PEFT_SOURCE
5. **NIM hot-reload** via NIM_PEFT_REFRESH_INTERVAL shows dynamic adapter discovery without restart

---

## 3. Implementation Details

### 3.1 Infrastructure Provisioning

All infrastructure is provisioned via Terraform with modular structure:

**AWS Module** provisions:
- VPC with public/private subnets across 2 AZs
- EKS cluster (Kubernetes 1.29+) with managed node groups
- GPU node group (P4d.24xlarge) with NVIDIA GPU Operator
- CPU node group for non-GPU workloads (Gradio, system pods)
- FSx for NetApp ONTAP filesystem (Multi-AZ, 1TB SSD, 512 MB/s throughput)
- SVM with NFS enabled, export policies configured
- Security groups for NFS (2049), ONTAP intercluster (11104, 11105), and management (443)
- Direct Connect or VPN gateway for cross-cloud connectivity

**Azure Module** provisions:
- Resource Group and Virtual Network with subnets
- AKS cluster (Kubernetes 1.29+) with system and GPU node pools
- GPU node pool (Standard_ND96asr_v4) with `--gpu-driver none` for GPU Operator management
- ANF account, capacity pool (Ultra tier, 4TB), and volumes
- ANF cache volume with external origin pointing to FSxN
- Delegated subnet for ANF (/26 with 7+ free IPs)
- ExpressRoute circuit or VPN gateway
- Network Security Group rules for ONTAP intercluster traffic

### 3.2 Kubernetes Configuration

**Namespace**: `cognitive-teleportation` (both clusters)

**Storage Classes**:
- AWS: `fsxn-rwx` — Trident backend for FSxN, NFS, ReadWriteMany
- Azure: `anf-ultra-rwx` — Trident backend for ANF, NFS Ultra tier, ReadWriteMany

**PersistentVolumeClaims**:
- `model-weights-pvc` — 500GB, ReadWriteMany — mounted at `/models` in NIM pods
- `adapters-pvc` — 50GB, ReadWriteMany — mounted at `/adapters` in NIM pods

**NIM Deployment** (identical structure on both clouds, different PVC backends):
- Image: `nvcr.io/nvidia/nim/nemotron-3-nano-30b-a3b`
- GPU resources: `nvidia.com/gpu: 1`
- Volume mounts: `/models` (weights) and `/adapters` (LoRA)
- Environment: `NIM_PEFT_SOURCE=/adapters`, `NIM_PEFT_REFRESH_INTERVAL=30`
- Service: ClusterIP on port 8000 (internal to cluster)
- Health check: `/v1/health/ready`

**Gradio Deployment**:
- Image: Custom build from `chat-ui/Dockerfile`
- No GPU required — runs on CPU node pool
- Connects to NIM via internal service: `http://nim-service:8000/v1`
- Exposed via LoadBalancer or Ingress on port 7860

### 3.3 Fine-Tuning Pipeline

**AWS (NeMo on EKS)**:
1. Kubernetes Job launches NeMo container with GPU resources
2. Training data mounted from FSxN PV at `/data`
3. Base model loaded from FSxN PV at `/models/nemotron-30b`
4. LoRA fine-tuning runs with configurable rank, alpha, target modules
5. Adapter output written to FSxN PV at `/models/adapters/{adapter-name}/`
6. Job completes, adapter is immediately available to NIM pods

**Azure (NeMo on AKS or Azure ML)**:
1. Same NeMo container pattern on AKS, writing to ANF PV
2. Or: Azure ML training job with ANF datastore mount
3. Output adapter written to ANF cache volume
4. Write-back mode replicates adapter to FSxN origin
5. AWS NIM detects new adapter via NIM_PEFT_REFRESH_INTERVAL

### 3.4 Training Dataset

The PoC uses a synthetic domain-specific Q&A dataset designed to produce measurable behavioral change in the model. The dataset should:

- Be small enough for fast training (1,000-5,000 examples)
- Cover a specific domain not well-represented in the base model's training data
- Have clear, verifiable answers that differ from the base model's responses
- Be in JSONL format compatible with NeMo SFT training

Recommended domain: A fictional company's internal knowledge base (product names, policies, org structure) — this guarantees the base model can't answer correctly without fine-tuning, making the demo unambiguous.

### 3.5 Demo Validation Script

The end-to-end demo script (`scripts/demo-e2e.sh`) executes this sequence:

1. **Baseline**: Query both AWS and Azure NIM instances with domain questions → both give generic answers
2. **Fine-tune on AWS**: Run LoRA training job on EKS → adapter saved to FSxN
3. **Verify on AWS**: Query AWS NIM → now gives domain-specific answers (proves fine-tuning worked)
4. **Cache sync verification**: Check ANF cache volume directory listing → adapter file visible
5. **Verify on Azure**: Query Azure NIM → gives same domain-specific answers (proves cross-cloud transfer via cache)
6. **Measure cold-start**: Time the first adapter load on Azure (cache miss latency)
7. **Measure warm-cache**: Time subsequent adapter loads (should be local ANF latency)
8. **Snapshot**: Create ONTAP snapshot of the model weight directory on FSxN
9. **Fine-tune on Azure**: Run LoRA training on AKS → adapter written to ANF cache volume with write-back
10. **Verify write-back**: Check FSxN for new adapter → proves bidirectional flow
11. **Verify on AWS**: Query AWS NIM with new adapter → gives Azure-trained answers
12. **Rollback**: Revert FSxN to previous snapshot → previous adapter state restored

---

## 4. Security and Governance

### 4.1 Identity and Access Management

**AWS**:
- EKS pods use IAM Roles for Service Accounts (IRSA) — no static credentials
- FSxN SVM credentials stored in Kubernetes Secrets (encrypted at rest)
- Trident accesses FSxN via SVM management credentials

**Azure**:
- AKS pods use Azure Managed Identity (workload identity federation)
- ANF access via Service Principal with least-privilege permissions
- Trident uses Service Principal credentials stored in Kubernetes Secrets

**Cross-Cloud**:
- ONTAP intercluster peering uses cluster-level authentication
- No static credentials traverse the cross-cloud link
- All ONTAP intercluster traffic encrypted in transit

### 4.2 Network Security

- Kubernetes NetworkPolicies restrict pod-to-pod communication
- NIM API (port 8000) is ClusterIP only — not exposed externally
- Gradio UI exposed via LoadBalancer with IP allowlisting (or Ingress with authentication)
- NFS traffic restricted to specific subnets via ONTAP export policies
- Cross-cloud traffic encrypted via IPsec (VPN) or MACsec (ExpressRoute)

### 4.3 Data Governance

- Model weights on FSxN are the single source of truth (origin)
- Cache volumes contain only cached data — no permanent copies
- ONTAP audit logging tracks every file access on the origin
- NFS export policies control which compute instances can access specific model directories
- Snapshots provide immutable point-in-time records for compliance
- Cache volume deletion removes the cached data surface from Azure

### 4.4 Compliance Considerations

- **Data Sovereignty**: Origin volume stays in its regulated location; cache provides temporary compute access
- **EU AI Act (Article 12)**: Snapshot history provides the record-keeping audit trail
- **Model Provenance**: Snapshots timestamp every version of the model weights
- **Access Control**: ONTAP RBAC + NFS export policies + K8s RBAC = defense in depth

---

## 5. Operational Considerations

### 5.1 Monitoring

| Component | Metrics | Tool |
|-----------|---------|------|
| NIM inference | Latency, throughput, GPU utilization, VRAM usage | Prometheus + DCGM Exporter |
| Cache volume | Hit rate, miss rate, eviction rate, origin fetch latency | ONTAP metrics / ANF monitoring |
| FSxN origin | IOPS, throughput, capacity, snapshot count | AWS CloudWatch + ONTAP CLI |
| ANF | IOPS, throughput, capacity, allocated size | Azure Monitor |
| Cross-cloud link | Latency, bandwidth utilization, packet loss | Cloud provider monitoring |
| Fine-tuning jobs | Training loss, epoch progress, GPU utilization | Weights & Biases / TensorBoard |

### 5.2 Cost Optimization

- **GPU instances**: Use spot/preemptible instances for fine-tuning (not for inference serving)
- **Scale to zero**: Tear down GPU node pools when not in use (especially for PoC)
- **Cache warming**: Pre-read model weights before inference window to avoid cold-start penalty during demo
- **Storage tiering**: FSxN capacity pool tiering for infrequently accessed model versions
- **Snapshot cleanup**: Automate snapshot retention policy (keep last N versions)

### 5.3 Failure Modes

| Failure | Impact | Mitigation |
|---------|--------|------------|
| Cross-cloud link down | Cache misses fail; cached data still serves | Redundant peering paths; graceful degradation |
| FSxN origin unavailable | New models can't load; cached models still serve | Multi-AZ FSxN deployment |
| ANF cache volume full | Eviction of cold data; possible performance degradation | Monitor capacity; resize proactively |
| NIM pod crash | Inference unavailable | K8s deployment with replicas; health checks |
| Fine-tuning job failure | No new adapter produced | Job retry logic; checkpoint resume |
| Write-back failure | Azure adapter doesn't reach FSxN | Monitor write-back status; manual SnapMirror fallback |

---

## 6. Limitations and Caveats

### 6.1 Preview Features
- ANF Cache Volumes with external origins are in **preview** (feature flag: `ANFCacheVolumesExternal`). SLA coverage and feature behavior may evolve before GA.
- Write-back mode for external origins requires origin ONTAP 9.15.1P5+ with 9.17.1P1+ recommended for production workloads.

### 6.2 Technical Boundaries
- Write-back file size boundary: **100GB per file**. Models exceeding this must use sharded SafeTensors (e.g., a 230GB model → 23 files of 10GB each).
- Cold-start latency for a 60GB model from empty cache: **~1-2 minutes** over dedicated peering. Mitigate with cache warming.
- ANF-to-ANF caching is **not supported**. The origin must be FSxN, Cloud Volumes ONTAP, or on-premises ONTAP.
- MIXED security style on the origin volume may cause file access issues on the cache volume (use UNIX security style for NFS workloads).

### 6.3 Scope Exclusions
This PoC does not include:
- RAG pipeline or vector database integration
- Inference autoscaling (single replica per cloud for demo)
- Production-grade CI/CD for model deployment
- Multi-tenant model serving
- Comprehensive observability stack (basic monitoring only)
- NVIDIA NeMo Guardrails or safety filtering (separate project)

---

## 7. Future Extensions

### 7.1 Multi-Model Portfolio
Extend from single model to 10-50 specialized models sharing the same cache volume infrastructure, demonstrating the "model weight warehouse" pattern.

### 7.2 LoRA Adapter Marketplace
Internal enterprise catalog of LoRA adapters — legal, medical, financial, regional — all served through the cache volume, selectable per request via NIM routing.

### 7.3 Automated Version Control Pipeline
GitOps-style workflow: fine-tuning job completes → snapshot created automatically → adapter registered in model registry → NIM picks up via refresh interval.

### 7.4 Three-Cloud Extension
Add GCP with Google Cloud NetApp Volumes (GCNV) as a third cache endpoint, demonstrating true multi-cloud model weight federation.

### 7.5 Sovereignty Demo
Demonstrate cache volume deletion removing all model weight data from a cloud region, with ONTAP audit logs proving no data persisted — relevant for EU AI Act compliance demonstrations.

---

## References

1. Microsoft Azure — Configure Azure NetApp Files Cache Volumes: https://learn.microsoft.com/en-us/azure/azure-netapp-files/configure-cache-volumes
2. NVIDIA — NIM for LLMs Deployment Guide: https://docs.nvidia.com/nim/large-language-models/latest/deployment-guide.html
3. NVIDIA — NIM PEFT and LoRA Configuration: https://docs.nvidia.com/nim/large-language-models/latest/peft.html
4. NVIDIA — Nemotron-3 Model Family: https://research.nvidia.com/labs/nemotron/Nemotron-3/
5. NetApp — Astra Trident Documentation: https://docs.netapp.com/us-en/trident/
6. AWS — FSx for NetApp ONTAP User Guide: https://docs.aws.amazon.com/fsx/latest/ONTAPGuide/
7. AWS — Accelerate NeMo on EKS: https://aws.amazon.com/blogs/machine-learning/accelerate-your-generative-ai-distributed-training-workloads-with-the-nvidia-nemo-framework-on-amazon-eks/
8. NVIDIA — GPU Operator on EKS: https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/latest/amazon-eks.html
9. NVIDIA — GPU Operator on AKS: https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/latest/microsoft-aks.html
10. Microsoft Azure — Use GPUs on AKS: https://learn.microsoft.com/en-us/azure/aks/use-nvidia-gpu
11. NVIDIA — NIM Operator for Kubernetes: https://github.com/NVIDIA/k8s-nim-operator
12. NVIDIA — NIM Deployment Reference: https://github.com/NVIDIA/nim-deploy
13. NetApp — Astra Trident as EKS Add-On: https://www.netapp.com/learn/aws-fsxn-blg-astra-trident-now-available-as-an-eks-add-on-with-fsx-for-ontap/
14. Hu et al., 2021 — LoRA: Low-Rank Adaptation of Large Language Models: https://arxiv.org/abs/2106.09685

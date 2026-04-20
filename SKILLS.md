# SKILLS.md — Technology Reference

This file contains the technical knowledge base for every technology used in the Cognitive Teleportation PoC. Use this as a reference when implementing, debugging, or extending the project.

---

## 1. NVIDIA Nemotron-3 Model Family

### Nemotron-3-Nano-30B-A3B (Primary Model for PoC)
- **Architecture**: Hybrid Mamba-Transformer with Mixture of Experts (MoE)
- **Total Parameters**: 31.6 billion
- **Active Parameters**: 3.2 billion per token (3.6B with embeddings)
- **Context Length**: 1,000,000 tokens
- **Training Data**: ~25 trillion tokens
- **Precision Options**:
  - BF16: 64GB VRAM
  - FP8: 32GB VRAM
  - NVFP4: 20GB VRAM
- **Container**: Available as NIM from `nvcr.io/nvidia/nim`
- **Hugging Face**: `nvidia/NVIDIA-Nemotron-3-Nano-30B-A3B`
- **SageMaker JumpStart**: Available (model ID in JumpStart catalog)

### Key Nemotron-3 Family Details
| Variant | Total Params | Active Params | VRAM (BF16) | Architecture |
|---------|-------------|---------------|-------------|--------------|
| Nano 4B | 4B | 4B (dense) | 5GB | Dense Transformer |
| Nano 30B | 31.6B | 3.2B | 64GB | Hybrid MoE |
| Super 120B | 120B | 12B | Multi-GPU | Hybrid MoE + LatentMoE |
| Ultra 500B | 500B | ~50B | Multi-GPU | Hybrid MoE + LatentMoE |

### Model Weight Formats
- **SafeTensors** (.safetensors): Preferred format, fast loading, memory-safe, no arbitrary code execution
- **.nemo**: NVIDIA proprietary TAR archive containing config.yaml, .ckpt weights, tokenizer files
- **.qnemo**: Quantized variant containing config.json, rank{i}.safetensors, tokenizer files
- **PyTorch** (.pt, .pth): Legacy format, supported but not preferred
- **Hugging Face format**: Sharded SafeTensors with model index JSON

---

## 2. NVIDIA NIM (Inference Microservices)

### What NIM Is
NIM packages a model with TensorRT-LLM, Triton Inference Server, and all dependencies into a single container optimized for production inference.

### Deployment
```bash
# Pull NIM container (requires NGC_API_KEY)
docker pull nvcr.io/nvidia/nim/nemotron-3-nano-30b-a3b:latest

# Run with local model cache
docker run --gpus all -e NGC_API_KEY=$NGC_API_KEY \
  -v /model-store:/opt/nim/.cache \
  -p 8000:8000 \
  nvcr.io/nvidia/nim/nemotron-3-nano-30b-a3b:latest
```

### API
- OpenAI-compatible: `POST /v1/chat/completions`
- Health check: `GET /v1/health/ready` (returns 200 when model loaded)
- Models list: `GET /v1/models`

### LoRA Adapter Loading
```bash
# Environment variables for PEFT
NIM_PEFT_SOURCE=/adapters           # Path to adapter directory
NIM_PEFT_REFRESH_INTERVAL=60        # Seconds between adapter directory scans

# Adapter directory structure
/adapters/
├── legal-reasoning/
│   ├── adapter_model.safetensors
│   └── adapter_config.json
├── medical-qa/
│   ├── adapter_model.safetensors
│   └── adapter_config.json
```

### NIM on Kubernetes
- **NIM Operator**: Purpose-built K8s operator for lifecycle management (`k8s-nim-operator`)
- **Helm charts**: Available in `nim-deploy` GitHub repository
- **GPU requirement**: Uses `nvidia.com/gpu` resource requests
- **Model storage**: Mount PersistentVolume at `/opt/nim/.cache` or custom path

### Key Environment Variables
| Variable | Purpose | Example |
|----------|---------|---------|
| `NGC_API_KEY` | Authentication for NGC registry | `nvapi-xxxxx` |
| `NIM_PEFT_SOURCE` | LoRA adapter directory path | `/adapters` |
| `NIM_PEFT_REFRESH_INTERVAL` | Adapter hot-reload interval (seconds) | `60` |
| `NIM_MODEL_PROFILE` | Specific model optimization profile | Auto-detected |
| `NIM_MAX_MODEL_LEN` | Maximum sequence length | `4096` |

---

## 3. NVIDIA NeMo Framework (Fine-Tuning)

### What NeMo Is
NeMo is NVIDIA's framework for training, fine-tuning, and aligning large language models. It supports distributed training across multiple GPUs and nodes.

### Container
```bash
# Standard NeMo container
nvcr.io/nvidia/nemo:dev

# Nemotron-3 specific container
nvcr.io/nvidia/nemo:25.11.nemotron_3_nano
```

### Fine-Tuning Methods
| Method | Trainable Params | Output Size (30B model) | GPU Memory | Training Time |
|--------|-----------------|------------------------|------------|---------------|
| Full SFT | 100% (31.6B) | ~60GB | 8x A100 80GB | 3-5 days |
| LoRA (rank 16) | ~0.1% (~3M) | ~300-500MB | 1-2x A100 | 1-2 days |
| QLoRA (rank 16) | ~0.1% (~3M) | ~300-500MB | 1x A100 40GB | 2-3 days |

### NeMo Customizer (Microservice)
- Kubernetes-native microservice for fine-tuning jobs
- REST API for submitting, monitoring, and managing training jobs
- Supports NFS filesystem for model and adapter storage
- Integrates with Volcano scheduler for GPU job orchestration

### Training Data Format
```jsonl
{"input": "What is the capital of France?", "output": "The capital of France is Paris."}
{"input": "Explain quantum computing.", "output": "Quantum computing uses quantum-mechanical phenomena..."}
```

### Checkpoint Output Locations
- NeMo Framework: Configurable via `exp_manager.checkpoint_callback_params.dirpath`
- Default: `./nemo_experiments/{model_name}/checkpoints/`
- Best practice: Mount FSxN/ANF volume at checkpoint directory

---

## 4. NVIDIA GPU Operator

### Purpose
Automates installation and management of NVIDIA software components needed for GPU workloads on Kubernetes: drivers, container toolkit, device plugin, DCGM exporter.

### Installation on EKS
```bash
helm repo add nvidia https://helm.ngc.nvidia.com/nvidia
helm repo update
helm install gpu-operator nvidia/gpu-operator \
  --namespace gpu-operator \
  --create-namespace \
  --set driver.enabled=true \
  --set toolkit.enabled=true
```

### Installation on AKS
```bash
# Create node pool with --gpu-driver none to let GPU Operator manage drivers
az aks nodepool add --name gpunodes \
  --cluster-name $AKS_CLUSTER \
  --resource-group $RG \
  --node-vm-size Standard_ND96asr_v4 \
  --node-count 1 \
  --gpu-driver none

# Install GPU Operator
helm install gpu-operator nvidia/gpu-operator \
  --namespace gpu-operator \
  --create-namespace \
  --set driver.enabled=false \
  --set toolkit.enabled=false \
  --set operator.runtimeClass=nvidia-container-runtime
```

### Verification
```bash
kubectl get pods -n gpu-operator
kubectl describe node <gpu-node> | grep nvidia.com/gpu
```

---

## 5. FSx for NetApp ONTAP (FSxN)

### What FSxN Is
Fully managed NetApp ONTAP file system on AWS. Provides multi-protocol access (NFS, SMB, iSCSI), snapshots, clones, FlexCache, SnapMirror, and all ONTAP data management features.

### Key Specifications
- **ONTAP Version**: 9.11+ (current deployments typically 9.13+)
- **NFS Versions**: NFSv3, NFSv4.0, NFSv4.1 (requires ONTAP 9.15+), NFSv4.2
- **Maximum Throughput**: Up to 72 GB/s with 12 HA pairs (next-gen, July 2024+)
- **Storage Types**: SSD (primary), Capacity Pool (tiering)
- **Multi-AZ**: Supported for HA

### Integration with EKS via Astra Trident
```yaml
# Trident Backend Configuration
apiVersion: trident.netapp.io/v1
kind: TridentBackendConfig
metadata:
  name: backend-fsxn
  namespace: trident
spec:
  version: 1
  storageDriverName: ontap-nas
  managementLIF: svm-management-lif.fsx.amazonaws.com
  dataLIF: svm-nfs-lif.fsx.amazonaws.com
  svm: svm0
  credentials:
    name: fsxn-credentials
```

### FSxN as FlexCache Origin
- ANF cache volumes can point at FSxN as an external origin
- Requires intercluster LIF connectivity between FSxN and ANF
- Network path: FSxN VPC → Direct Connect → Colocation Exchange → ExpressRoute → ANF VNet
- Firewall rules: TCP 11104, TCP 11105, HTTPS 443, ICMP

### ONTAP CLI (via SSH to FSxN management LIF)
```bash
# Check FlexCache relationships
volume flexcache origin show-caches

# Create snapshot (Git for Cognition)
volume snapshot create -volume model_weights -snapshot v1.0-legal-finetune

# Clone from snapshot (zero-copy branching)
volume clone create -flexclone model_weights_experiment -parent-volume model_weights -parent-snapshot v1.0-legal-finetune
```

---

## 6. Azure NetApp Files (ANF)

### What ANF Is
First-party Azure managed NetApp ONTAP storage service. Provides NFS/SMB volumes with enterprise-grade performance, snapshots, and cross-region replication.

### Performance Tiers
| Tier | Throughput | Use Case |
|------|-----------|----------|
| Standard | 16 MB/s per TiB | Backups, cold data |
| Premium | 64 MB/s per TiB | Databases, enterprise apps |
| Ultra | 128 MB/s per TiB | AI/ML workloads, HPC |

### ANF Cache Volumes (Preview)
- **Feature Flag**: `ANFCacheVolumesExternal`
- **Registration**: `az feature register --namespace Microsoft.NetApp --name ANFCacheVolumesExternal`
- **Supported Origins**: FSxN, Cloud Volumes ONTAP, on-premises ONTAP (AFF, FAS, AFX)
- **NOT supported**: ANF-to-ANF caching
- **Write-back**: Supported (origin must run ONTAP 9.15.1P5+, 9.17.1P1+ recommended)
- **Write-back API**: `api-version=2025-09-01-preview` with `"writeBack": "Enabled"` (verify current API version)
- **Write-around**: Default mode (writes go direct to origin)
- **IP Requirements**: 7+ free IPs in delegated subnet

### Integration with AKS via Astra Trident
```yaml
# Trident Backend Configuration
apiVersion: trident.netapp.io/v1
kind: TridentBackendConfig
metadata:
  name: backend-anf
  namespace: trident
spec:
  version: 1
  storageDriverName: azure-netapp-files
  subscriptionID: <azure-subscription-id>
  tenantID: <azure-tenant-id>
  clientID: <service-principal-client-id>
  clientSecret: <service-principal-secret>
  location: eastus2
  serviceLevel: Ultra
  virtualNetwork: aks-vnet
  subnet: anf-subnet
```

### Snapshot Operations (Git for Cognition)
```bash
# Create snapshot via Azure CLI
az netappfiles snapshot create \
  --resource-group $RG \
  --account-name $ANF_ACCOUNT \
  --pool-name $POOL \
  --volume-name model-weights \
  --name v1.0-legal-finetune

# List snapshots
az netappfiles snapshot list \
  --resource-group $RG \
  --account-name $ANF_ACCOUNT \
  --pool-name $POOL \
  --volume-name model-weights

# Restore from snapshot
az netappfiles volume revert \
  --resource-group $RG \
  --account-name $ANF_ACCOUNT \
  --pool-name $POOL \
  --volume-name model-weights \
  --snapshot-id <snapshot-resource-id>
```

---

## 7. NetApp Astra Trident (CSI Driver)

### What Trident Is
Open-source CSI driver that provides dynamic storage provisioning for Kubernetes workloads using NetApp storage backends (ANF, FSxN, ONTAP, Cloud Volumes ONTAP).

### Installation
```bash
# Via Helm
helm repo add netapp-trident https://netapp.github.io/trident-helm-chart
helm install trident netapp-trident/trident-operator \
  --namespace trident \
  --create-namespace

# On EKS: Available as managed add-on
# On AKS: Install via Helm
```

### StorageClass Example
```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: anf-ultra-rwx
provisioner: csi.trident.netapp.io
parameters:
  backendType: azure-netapp-files
  serviceLevel: Ultra
  nasType: nfs
allowVolumeExpansion: true
mountOptions:
  - nfsvers=4.1
  - rsize=1048576
  - wsize=1048576
```

### PersistentVolumeClaim for Model Weights
```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: model-weights-pvc
  namespace: cognitive-teleportation
spec:
  accessModes:
    - ReadWriteMany    # Critical: multiple pods read model weights
  resources:
    requests:
      storage: 500Gi
  storageClassName: anf-ultra-rwx
```

---

## 8. AWS EKS (Elastic Kubernetes Service)

### GPU Instance Types
| Instance | GPUs | GPU Memory | vCPUs | System RAM | Network |
|----------|------|-----------|-------|------------|---------|
| p4d.24xlarge | 8x A100 40GB | 320GB | 96 | 1.1TB | 400 Gbps |
| p4de.24xlarge | 8x A100 80GB | 640GB | 96 | 1.1TB | 400 Gbps |
| p5.48xlarge | 8x H100 80GB | 640GB | 192 | 2TB | 3.2 Tbps |
| g5.xlarge | 1x A10G 24GB | 24GB | 4 | 16GB | 10 Gbps |

### EKS + GPU Setup
```bash
# Create EKS cluster
eksctl create cluster \
  --name cognitive-teleportation \
  --region us-east-1 \
  --version 1.29 \
  --with-oidc

# Add GPU node group
eksctl create nodegroup \
  --cluster cognitive-teleportation \
  --name gpu-nodes \
  --node-type p4d.24xlarge \
  --nodes 1 \
  --nodes-min 0 \
  --nodes-max 2
```

---

## 9. Azure AKS (Azure Kubernetes Service)

### GPU VM Sizes
| VM Size | GPUs | GPU Memory | vCPUs | System RAM |
|---------|------|-----------|-------|------------|
| Standard_ND96asr_v4 | 8x A100 40GB | 320GB | 96 | 900GB |
| Standard_ND96amsr_A100_v4 | 8x A100 80GB | 640GB | 96 | 1.9TB |
| Standard_ND96isr_H100_v5 | 8x H100 80GB | 640GB | 96 | 1.9TB |
| Standard_NC40ads_H100_v5 | 2x H100 NVL 94GB | 188GB | 40 | 320GB |

### AKS + GPU Setup
```bash
# Create AKS cluster
az aks create \
  --resource-group $RG \
  --name cognitive-teleportation \
  --node-count 2 \
  --generate-ssh-keys \
  --network-plugin azure \
  --vnet-subnet-id $SUBNET_ID

# Add GPU node pool (with GPU Operator management)
az aks nodepool add \
  --resource-group $RG \
  --cluster-name cognitive-teleportation \
  --name gpunodes \
  --node-count 1 \
  --node-vm-size Standard_ND96asr_v4 \
  --gpu-driver none
```

---

## 10. Cross-Cloud Networking

### Required Path
```
AWS VPC ──► Direct Connect ──► Colocation Exchange ──► ExpressRoute ──► Azure VNet
              (1-10 Gbps)    (Megaport/Equinix)      (1-10 Gbps)
```

### Colocation Exchange Partners (documented by Microsoft for ExpressRoute)
- **Megaport**: Global reach, self-service portal
- **Equinix Fabric**: Large footprint, enterprise-focused
- **Console Connect**: Asia-Pacific strength

### Firewall Rules (Bidirectional)
| Protocol | Port | Purpose |
|----------|------|---------|
| ICMP | - | Health checks |
| TCP | 11104 | ONTAP intercluster communication |
| TCP | 11105 | ONTAP data transfer |
| HTTPS | 443 | Management API |

### Latency Expectations
- Same-continent (US-to-US, EU-to-EU): 10-40ms WAN RTT
- Intercontinental (US-to-EU): 80-120ms WAN RTT
- Write-back recommended threshold: < 100ms WAN RTT

### PoC Alternative: VPN
For development/PoC, a site-to-site VPN between AWS VPC and Azure VNet is functional but slower (~50-100ms added latency). Acceptable for proving the architecture, not for production performance testing.

---

## 11. LoRA (Low-Rank Adaptation)

### Technical Summary
LoRA freezes the pre-trained model weights and injects trainable low-rank decomposition matrices into attention layers. At inference, the effective weight is W + AB where A and B are small matrices.

### Key Parameters
| Parameter | Description | Typical Value |
|-----------|-------------|---------------|
| `r` (rank) | Rank of decomposition matrices | 8, 16, 32, 64 |
| `lora_alpha` | Scaling factor | Usually 2x rank |
| `lora_dropout` | Dropout rate | 0.05 |
| `target_modules` | Which layers to adapt | `q_proj, v_proj, k_proj, o_proj` |

### Adapter Size Calculation
For a 30B model with rank 16, targeting 4 attention projections per layer:
- Per projection: (hidden_dim x rank) + (rank x hidden_dim) = 2 x hidden_dim x rank
- For Nemotron-3-Nano-30B: hidden_dim ~= 8192
- Per projection: 2 x 8192 x 16 = 262,144 parameters
- Total (4 projections x ~60 layers): ~63M parameters
- File size in BF16: ~126MB
- File size in FP32: ~252MB

### Adapter File Structure
```
adapter_name/
├── adapter_model.safetensors    # The low-rank matrices
├── adapter_config.json          # Rank, alpha, target modules, etc.
└── README.md                    # Optional metadata
```

---

## 12. Azure Machine Learning

### ANF as Datastore
```python
from azure.ai.ml import MLClient
from azure.ai.ml.entities import NfsMount

# Mount ANF volume as datastore
nfs_datastore = NfsMount(
    source="anf-server:/model-weights",
    mount_path="/mnt/model-weights"
)
```

### Fine-Tuning Job Pattern
```python
from azure.ai.ml import command

fine_tune_job = command(
    code="./fine-tuning/azure/",
    command="python train.py --model-path /mnt/model-weights/nemotron-30b --output-path /mnt/model-weights/adapters/",
    environment="azureml:nvidia-nemo:latest",
    compute="gpu-cluster",
    resources={"instance_count": 1, "shm_size": "16g"},
)
```

### Write-Back Flow
1. Azure ML job writes adapter to ANF volume
2. If ANF volume is a cache volume with write-back enabled, writes acknowledged locally at ~3ms
3. Cache volume asynchronously replicates to FSxN origin
4. AWS NIM instance can load the new adapter from FSxN

---

## 13. Amazon SageMaker

### Nemotron-3 on SageMaker JumpStart
- Available in SageMaker JumpStart model catalog
- Supports deployment as SageMaker endpoint
- Supports fine-tuning via SageMaker training jobs

### Fine-Tuning Pattern
```python
from sagemaker.jumpstart.estimator import JumpStartEstimator

estimator = JumpStartEstimator(
    model_id="nvidia-nemotron-3-nano-30b",
    instance_type="ml.p4d.24xlarge",
    instance_count=1,
    hyperparameters={
        "epoch": "3",
        "per_device_train_batch_size": "1",
        "learning_rate": "2e-5",
        "lora_r": "16",
        "lora_alpha": "32",
    },
)
estimator.fit({"train": training_data_s3_uri})
```

### Checkpoint to FSxN Bridge
SageMaker checkpoints default to S3. To get weights onto FSxN:
1. Configure SageMaker to output to S3
2. Use AWS DataSync or a simple Lambda to copy from S3 to FSxN
3. Or: Run fine-tuning directly on EKS with NeMo (writes directly to FSxN PV)

---

## 14. Gradio (Chat UI)

### Deployment Pattern
```python
import gradio as gr
import openai

client = openai.OpenAI(
    base_url="http://nim-service:8000/v1",  # Internal K8s service
    api_key="not-needed"                      # NIM doesn't require API key locally
)

def chat(message, history):
    response = client.chat.completions.create(
        model="nemotron-3-nano-30b-a3b",
        messages=[{"role": "user", "content": message}],
        stream=True,
    )
    partial = ""
    for chunk in response:
        if chunk.choices[0].delta.content:
            partial += chunk.choices[0].delta.content
            yield partial

demo = gr.ChatInterface(chat, title="Cognitive Teleportation PoC")
demo.launch(server_name="0.0.0.0", server_port=7860)
```

### Kubernetes Deployment
- Deploy as a standard Deployment (not StatefulSet) on CPU node pool
- Expose via LoadBalancer or Ingress
- No GPU needed — it just calls the NIM API
- Connect to NIM via internal Kubernetes service DNS

---

## 15. ONTAP Snapshots and Clones (Git for Cognition)

### Snapshots
- **Point-in-time, read-only copy** of a volume
- **Zero additional storage** at creation (copy-on-write)
- **Storage grows only as data changes** from the snapshot point
- **Instant creation** regardless of volume size

### Clones
- **Writable copy** of a volume from a snapshot
- **Zero additional storage** at creation (same CoW mechanism)
- **Independent**: Changes to clone don't affect parent
- **Use case**: Create a branch of your model weights for experimentation

### Version Control Workflow (Git Analogy)
| Git Concept | ONTAP Equivalent |
|-------------|-----------------|
| `git commit` | Snapshot |
| `git branch` | Clone from snapshot |
| `git checkout` | Volume revert to snapshot |
| `git log` | Snapshot list |
| `git diff` | Compare snapshot sizes (delta = changed data) |
| `git tag` | Named snapshot with metadata |

### Snapshot Naming Convention for Models
```
{model-name}_v{version}_{fine-tune-description}_{date}
```
Example: `nemotron-30b_v2.1_legal-compliance_20260410`

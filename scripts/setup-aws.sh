#!/bin/bash
set -euo pipefail

###############################################################################
# AWS Setup Script for Cognitive Teleportation PoC
#
# This script sets up a complete Kubernetes cluster on AWS EKS with:
# - GPU operator for NVIDIA GPU support
# - Astra Trident for dynamic storage provisioning
# - FSxN storage backend for model weights and adapters
# - NGC container registry access
#
# Prerequisites:
#   - AWS account with permissions for EKS, EC2, FSx
#   - kubectl installed and configured
#   - helm installed
#   - aws cli v2 installed
#   - Existing EKS cluster (or provide --cluster-name)
#
# Usage:
#   ./setup-aws.sh --cluster-name my-cluster --region us-west-2
###############################################################################

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Logging functions
log_info() { echo -e "${GREEN}[INFO]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1" >&2; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"; }

# Parse command-line arguments
CLUSTER_NAME="${CLUSTER_NAME:-}"
AWS_REGION="${AWS_REGION:-us-west-2}"
NAMESPACE="cognitive-teleportation"

while [[ $# -gt 0 ]]; do
    case $1 in
        --cluster-name) CLUSTER_NAME="$2"; shift 2 ;;
        --region) AWS_REGION="$2"; shift 2 ;;
        --namespace) NAMESPACE="$2"; shift 2 ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

if [ -z "$CLUSTER_NAME" ]; then
    log_error "Cluster name not provided. Use: --cluster-name <name>"
    exit 1
fi

###############################################################################
# Step 1: Verify Prerequisites
###############################################################################
verify_prerequisites() {
    log_info "Verifying prerequisites..."

    local tools=("kubectl" "helm" "aws")
    for tool in "${tools[@]}"; do
        if ! command -v "$tool" &> /dev/null; then
            log_error "$tool not installed. Please install it first."
            exit 1
        fi
        log_info "✓ $tool found: $(command -v $tool)"
    done

    # Verify AWS credentials
    if ! aws sts get-caller-identity &> /dev/null; then
        log_error "AWS credentials not configured. Run: aws configure"
        exit 1
    fi
    log_info "✓ AWS credentials configured"

    # Verify kubectl can access cluster
    if ! kubectl cluster-info &> /dev/null; then
        log_error "Cannot access Kubernetes cluster. Is kubectl configured?"
        exit 1
    fi
    log_info "✓ kubectl can access cluster"
}

###############################################################################
# Step 2: Update kubeconfig for EKS
###############################################################################
update_kubeconfig() {
    log_info "Updating kubeconfig for EKS cluster: $CLUSTER_NAME"
    aws eks update-kubeconfig \
        --name "$CLUSTER_NAME" \
        --region "$AWS_REGION" \
        --verbose
    log_info "✓ kubeconfig updated"
}

###############################################################################
# Step 3: Create Namespace
###############################################################################
create_namespace() {
    log_info "Creating namespace: $NAMESPACE"

    if kubectl get namespace "$NAMESPACE" 2>/dev/null; then
        log_warn "Namespace $NAMESPACE already exists"
    else
        kubectl create namespace "$NAMESPACE"
        kubectl label namespace "$NAMESPACE" \
            app=cognitive-teleportation \
            environment=production
        log_info "✓ Namespace created"
    fi
}

###############################################################################
# Step 4: Install NVIDIA GPU Operator
###############################################################################
install_gpu_operator() {
    log_info "Installing NVIDIA GPU Operator via Helm..."

    # Add NVIDIA Helm repo
    helm repo add nvidia https://nvidia.github.io/gpu-operator
    helm repo update

    # Create namespace for GPU operator
    kubectl create namespace gpu-operator-system 2>/dev/null || true

    # Install GPU operator
    helm upgrade --install gpu-operator nvidia/gpu-operator \
        --namespace gpu-operator-system \
        --set driver.enabled=true \
        --set toolkit.enabled=true \
        --set driver.version=550.54 \
        --set nvcr.credentials.username="" \
        --set nvcr.credentials.password="" \
        --wait \
        --timeout 10m

    log_info "✓ GPU Operator installed"

    # Wait for GPU nodes to be ready
    log_info "Waiting for GPU nodes to become ready..."
    kubectl wait --for=condition=Ready node --all --timeout=10m --selector=nvidia.com/gpu || true

    # Verify GPUs
    log_info "GPU verification:"
    kubectl describe nodes | grep -A 5 "nvidia.com/gpu:" || log_warn "No GPUs detected yet"
}

###############################################################################
# Step 5: Install Astra Trident
###############################################################################
install_trident() {
    log_info "Installing Astra Trident via Helm..."

    # Add Trident Helm repo
    helm repo add netapp-trident https://netapp.github.io/trident-helm-chart
    helm repo update

    # Create namespace for Trident
    kubectl create namespace trident 2>/dev/null || true

    # Install Trident
    helm upgrade --install trident netapp-trident/trident-operator \
        --namespace trident \
        --set tridentImage=netapp/trident:24.01.0 \
        --set autosupportImage=netapp/trident-autosupport:24.01 \
        --wait \
        --timeout 10m

    log_info "✓ Astra Trident installed"

    # Wait for Trident to be ready
    log_info "Waiting for Trident to be ready..."
    kubectl wait --for=condition=deployed \
        -l app=trident \
        --namespace trident \
        deployment \
        --timeout=10m || true
}

###############################################################################
# Step 6: Configure FSxN Backend for Trident
###############################################################################
configure_fsxn_backend() {
    log_info "Configuring Trident backend for FSxN..."

    # Validate Trident backend config
    if grep -q "REPLACE_ME" kubernetes/aws/trident-backend.yaml; then
        log_error "Trident backend config contains REPLACE_ME placeholders"
        log_error "Edit kubernetes/aws/trident-backend.yaml with your FSxN details first"
        exit 1
    fi

    # Prompt for FSxN details
    read -p "Enter FSxN file system ID (e.g., fs-xxxxx): " FSXN_ID
    read -p "Enter FSxN SVM name (default: svm1): " SVM_NAME
    SVM_NAME=${SVM_NAME:-svm1}
    read -p "Enter FSxN SVM management IP: " SVM_MGMT_IP
    read -p "Enter FSxN NFS data LIFS (comma-separated): " NFS_LIFS
    read -s -p "Enter FSxN admin password: " FSXN_PASSWORD
    echo

    log_info "Creating Trident backend secret..."
    kubectl create secret generic -n trident backend-fsxn-secret \
        --from-literal=username=fsxadmin \
        --from-literal=password="$FSXN_PASSWORD" \
        --dry-run=client -o yaml | kubectl apply -f -

    # Create backend config
    cat <<EOF | kubectl apply -f -
apiVersion: trident.netapp.io/v1
kind: TridentBackendConfig
metadata:
  name: backend-fsxn
  namespace: trident
spec:
  version: 1
  backendName: fsxn-backend
  storageDriverName: ontap-nas
  managementLIF: $SVM_MGMT_IP
  dataLIF: ${NFS_LIFS%%,*}
  svm: $SVM_NAME
  username: fsxadmin
  password: \$FSXN_PASSWORD
  nfsMountOptions: "noatime,vers=4.1"
  useREST: true
  httpTimeout: 30s
EOF

    log_info "✓ FSxN backend configured"

    # Wait for backend to be available
    log_info "Waiting for Trident backend..."
    kubectl wait --for=condition=tridentBackendConfigured \
        -l app=trident-backend-config \
        --namespace trident \
        tridentbackendconfig \
        --timeout=5m || true
}

###############################################################################
# Step 7: Create StorageClass
###############################################################################
create_storage_class() {
    log_info "Creating Trident StorageClass for FSxN..."

    cat <<EOF | kubectl apply -f -
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: trident-fsxn
  namespace: $NAMESPACE
provisioner: csi.trident.netapp.io
allowVolumeExpansion: true
parameters:
  backendType: ontap-nas
  fsType: nfs
  snapshotPolicy: daily
  snapshotReserve: "5"
  exportPolicy: default
  unixPermissions: "0755"
reclaimPolicy: Delete
volumeBindingMode: Immediate
---
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: trident-fsxn-retain
  namespace: $NAMESPACE
provisioner: csi.trident.netapp.io
allowVolumeExpansion: true
parameters:
  backendType: ontap-nas
  fsType: nfs
reclaimPolicy: Retain
volumeBindingMode: Immediate
EOF

    log_info "✓ StorageClass created"
}

###############################################################################
# Step 8: Create NGC Image Pull Secret
###############################################################################
create_ngc_secret() {
    log_info "Creating NGC image pull secret..."
    log_warn "You need an NGC API key from: https://ngc.nvidia.com/setup/api-key"

    read -p "NGC email address (or skip for later): " NGC_EMAIL
    if [ -z "$NGC_EMAIL" ]; then
        log_warn "Skipping NGC secret creation. Create manually later."
        return
    fi

    read -s -p "NGC API key: " NGC_API_KEY
    echo

    kubectl create secret docker-registry ngc-secret \
        --docker-server=nvcr.io \
        --docker-username='$oauthtoken' \
        --docker-password="$NGC_API_KEY" \
        --docker-email="$NGC_EMAIL" \
        --namespace="$NAMESPACE" \
        --dry-run=client -o yaml | kubectl apply -f -

    log_info "✓ NGC secret created in namespace: $NAMESPACE"
}

###############################################################################
# Step 9: Verify GPU Nodes
###############################################################################
verify_gpu_nodes() {
    log_info "Verifying GPU node readiness..."

    # Count GPU nodes
    GPU_NODES=$(kubectl get nodes -L nvidia.com/gpu | grep -c "true" || echo 0)

    if [ "$GPU_NODES" -eq 0 ]; then
        log_warn "No GPU nodes detected. Ensure node group has GPU instances."
        log_warn "Add GPU node group: aws eks create-nodegroup --cluster-name $CLUSTER_NAME --nodegroup-name gpu-nodes --instance-types g4dn.xlarge"
        return 1
    fi

    log_info "✓ GPU nodes detected: $GPU_NODES"

    # Show GPU capacity
    kubectl describe nodes | grep -A 2 "nvidia.com/gpu:"
}

###############################################################################
# Step 10: Status Summary
###############################################################################
print_status() {
    log_info "=== Setup Summary ==="
    log_info "Cluster: $CLUSTER_NAME (Region: $AWS_REGION)"
    log_info "Namespace: $NAMESPACE"

    log_info ""
    log_info "Installed Components:"

    # Check GPU Operator
    if kubectl get deployment -n gpu-operator-system gpu-operator &>/dev/null; then
        log_info "✓ GPU Operator"
    else
        log_error "✗ GPU Operator not ready"
    fi

    # Check Trident
    if kubectl get deployment -n trident trident-operator &>/dev/null; then
        log_info "✓ Astra Trident"
    else
        log_error "✗ Astra Trident not ready"
    fi

    # Check StorageClass
    if kubectl get sc trident-fsxn &>/dev/null; then
        log_info "✓ StorageClass (trident-fsxn)"
    else
        log_error "✗ StorageClass not ready"
    fi

    # Check NGC secret
    if kubectl get secret -n "$NAMESPACE" ngc-secret &>/dev/null; then
        log_info "✓ NGC Secret"
    else
        log_warn "○ NGC Secret (not created)"
    fi

    log_info ""
    log_info "Next Steps:"
    log_info "1. Create PVCs: kubectl apply -f pvc-config.yaml"
    log_info "2. Deploy NIM: kubectl apply -f nim-deployment.yaml"
    log_info "3. Submit fine-tuning job: kubectl apply -f fine-tuning/aws/nemo-finetune-job.yaml"
    log_info "4. Monitor job: kubectl logs -f job/nemo-finetune-nexus-dynamics"
}

###############################################################################
# Main Execution
###############################################################################
main() {
    log_info "=== AWS Setup for Cognitive Teleportation PoC ==="

    verify_prerequisites
    update_kubeconfig
    create_namespace
    install_gpu_operator
    install_trident
    configure_fsxn_backend
    create_storage_class
    create_ngc_secret
    verify_gpu_nodes
    print_status

    log_info "=== Setup Complete ==="
}

main "$@"

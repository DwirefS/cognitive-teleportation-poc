#!/bin/bash
set -euo pipefail

###############################################################################
# Azure Setup Script for Cognitive Teleportation PoC
#
# This script sets up a complete Kubernetes cluster on Azure AKS with:
# - GPU operator for NVIDIA GPU support
# - Astra Trident for dynamic storage provisioning
# - ANF (Azure NetApp Files) storage backend for model weights and adapters
# - NGC container registry access
#
# Prerequisites:
#   - Azure subscription with permissions for AKS, ANF
#   - kubectl installed and configured
#   - helm installed
#   - az cli installed and authenticated (az login)
#   - Existing AKS cluster (or provide --cluster-name)
#
# Usage:
#   ./setup-azure.sh --cluster-name my-cluster --resource-group my-rg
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
RESOURCE_GROUP="${RESOURCE_GROUP:-}"
AZURE_LOCATION="${AZURE_LOCATION:-westus2}"
NAMESPACE="cognitive-teleportation"

while [[ $# -gt 0 ]]; do
    case $1 in
        --cluster-name) CLUSTER_NAME="$2"; shift 2 ;;
        --resource-group) RESOURCE_GROUP="$2"; shift 2 ;;
        --location) AZURE_LOCATION="$2"; shift 2 ;;
        --namespace) NAMESPACE="$2"; shift 2 ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

if [ -z "$CLUSTER_NAME" ] || [ -z "$RESOURCE_GROUP" ]; then
    log_error "Missing required arguments."
    log_error "Usage: ./setup-azure.sh --cluster-name <name> --resource-group <rg>"
    exit 1
fi

###############################################################################
# Step 1: Verify Prerequisites
###############################################################################
verify_prerequisites() {
    log_info "Verifying prerequisites..."

    local tools=("kubectl" "helm" "az")
    for tool in "${tools[@]}"; do
        if ! command -v "$tool" &> /dev/null; then
            log_error "$tool not installed. Please install it first."
            exit 1
        fi
        log_info "✓ $tool found: $(command -v $tool)"
    done

    # Verify Azure authentication
    if ! az account show &> /dev/null; then
        log_error "Azure credentials not configured. Run: az login"
        exit 1
    fi
    log_info "✓ Azure authentication successful"

    # Verify kubectl can access cluster
    if ! kubectl cluster-info &> /dev/null; then
        log_error "Cannot access Kubernetes cluster. Is kubectl configured?"
        exit 1
    fi
    log_info "✓ kubectl can access cluster"
}

###############################################################################
# Step 2: Get AKS Credentials
###############################################################################
get_aks_credentials() {
    log_info "Getting AKS credentials for cluster: $CLUSTER_NAME"

    az aks get-credentials \
        --resource-group "$RESOURCE_GROUP" \
        --name "$CLUSTER_NAME" \
        --overwrite-existing

    log_info "✓ AKS credentials updated"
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
            environment=production \
            cloud=azure
        log_info "✓ Namespace created"
    fi
}

###############################################################################
# Step 4: Install NVIDIA GPU Operator (AKS-specific)
###############################################################################
install_gpu_operator() {
    log_info "Installing NVIDIA GPU Operator via Helm (AKS-specific)..."

    # Add NVIDIA Helm repo
    helm repo add nvidia https://nvidia.github.io/gpu-operator
    helm repo update

    # Create namespace for GPU operator
    kubectl create namespace gpu-operator-system 2>/dev/null || true

    # Install GPU operator with AKS-specific settings
    # AKS may use different NVIDIA driver versions
    helm upgrade --install gpu-operator nvidia/gpu-operator \
        --namespace gpu-operator-system \
        --set driver.enabled=true \
        --set toolkit.enabled=true \
        --set driver.version=550.54 \
        --set nvcr.credentials.username="" \
        --set nvcr.credentials.password="" \
        --set operator.defaultRuntime=containerd \
        --wait \
        --timeout 10m

    log_info "✓ GPU Operator installed (AKS mode)"

    # Wait for GPU nodes to be ready
    log_info "Waiting for GPU nodes to become ready..."
    kubectl wait --for=condition=Ready node --all --timeout=10m --selector=accelerator=nvidia-gpu || true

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
# Step 6: Configure ANF Backend for Trident
###############################################################################
configure_anf_backend() {
    log_info "Configuring Trident backend for Azure NetApp Files (ANF)..."

    # Validate Trident backend config
    if grep -q "REPLACE_ME" kubernetes/azure/trident-backend.yaml; then
        log_error "Trident backend config contains REPLACE_ME placeholders"
        log_error "Edit kubernetes/azure/trident-backend.yaml with your ANF details first"
        exit 1
    fi

    # Prompt for ANF details
    read -p "Enter ANF subscription ID (or press Enter for current): " ANF_SUBSCRIPTION
    ANF_SUBSCRIPTION=${ANF_SUBSCRIPTION:-$(az account show --query id -o tsv)}

    read -p "Enter ANF resource group: " ANF_RESOURCE_GROUP
    read -p "Enter ANF account name: " ANF_ACCOUNT_NAME
    read -p "Enter ANF SVM (storage virtual machine) name: " ANF_SVM_NAME
    read -p "Enter ANF SVM management IP: " ANF_SVM_MGMT_IP
    read -s -p "Enter ANF admin password: " ANF_PASSWORD
    echo

    log_info "Creating Trident backend secret for ANF..."
    kubectl create secret generic -n trident backend-anf-secret \
        --from-literal=username=anfadmin \
        --from-literal=password="$ANF_PASSWORD" \
        --dry-run=client -o yaml | kubectl apply -f -

    # Create ANF backend config
    cat <<EOF | kubectl apply -f -
apiVersion: trident.netapp.io/v1
kind: TridentBackendConfig
metadata:
  name: backend-anf
  namespace: trident
spec:
  version: 1
  backendName: anf-backend
  storageDriverName: azure-netapp-files
  subscriptionID: $ANF_SUBSCRIPTION
  resourceGroups:
    - $ANF_RESOURCE_GROUP
  netappAccounts:
    - $ANF_ACCOUNT_NAME
  activeDirectoryAuth:
    username: anfadmin
    password: \$ANF_PASSWORD
    domain: "contoso.com"
  backendName: anf
  apiRoot: https://management.azure.com/
  tokenURL: https://login.microsoftonline.com/common/oauth2/token
  virtualNetwork: /subscriptions/$ANF_SUBSCRIPTION/resourceGroups/$ANF_RESOURCE_GROUP/providers/Microsoft.Network/virtualNetworks/aks-vnet
  subnet: /subscriptions/$ANF_SUBSCRIPTION/resourceGroups/$ANF_RESOURCE_GROUP/providers/Microsoft.Network/virtualNetworks/aks-vnet/subnets/aks-subnet
  location: $AZURE_LOCATION
  serviceLevel: Premium
  nfsMountOptions: "noatime,vers=4.1"
  limitVolumeSize: 1Ti
  debugTraceFlags:
    api: false
    method: false
    discovery: false
    rbac: false
    orchestrator: false
EOF

    log_info "✓ ANF backend configured"

    # Wait for backend to be available
    log_info "Waiting for Trident backend..."
    kubectl wait --for=condition=tridentBackendConfigured \
        -l app=trident-backend-config \
        --namespace trident \
        tridentbackendconfig \
        --timeout=5m || true
}

###############################################################################
# Step 7: Create StorageClass for ANF
###############################################################################
create_storage_class() {
    log_info "Creating Trident StorageClass for ANF..."

    cat <<EOF | kubectl apply -f -
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: anf-premium
  namespace: $NAMESPACE
provisioner: csi.trident.netapp.io
allowVolumeExpansion: true
parameters:
  backendType: azure-netapp-files
  serviceLevel: Premium
  fsType: nfs
  snapshotPolicy: daily
  unixPermissions: "0755"
  exportPolicy: default
  snapshotReserve: "5"
reclaimPolicy: Delete
volumeBindingMode: Immediate
---
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: anf-standard
  namespace: $NAMESPACE
provisioner: csi.trident.netapp.io
allowVolumeExpansion: true
parameters:
  backendType: azure-netapp-files
  serviceLevel: Standard
  fsType: nfs
reclaimPolicy: Delete
volumeBindingMode: Immediate
---
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: anf-premium-retain
  namespace: $NAMESPACE
provisioner: csi.trident.netapp.io
allowVolumeExpansion: true
parameters:
  backendType: azure-netapp-files
  serviceLevel: Premium
  fsType: nfs
reclaimPolicy: Retain
volumeBindingMode: Immediate
EOF

    log_info "✓ StorageClass created for ANF"
}

###############################################################################
# Step 8: Create NGC Image Pull Secret
###############################################################################
create_ngc_secret() {
    log_info "Creating NGC image pull secret for NeMo containers..."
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
# Step 9: Register ANF Cache Volume Feature Flag
###############################################################################
register_anf_cache_feature() {
    log_info "Registering ANF cache volume feature flag for Azure..."

    # Check if feature is already registered
    FEATURE_STATE=$(az feature show --name "AzureNetAppFilesShareCacheFeature" \
        --namespace "Microsoft.NetApp" \
        --query "properties.state" -o tsv 2>/dev/null || echo "NotRegistered")

    if [ "$FEATURE_STATE" == "Registered" ]; then
        log_info "✓ ANF cache volume feature already registered"
        return
    fi

    log_warn "Registering ANF cache volume feature (may take a few minutes)..."
    az feature register \
        --name "AzureNetAppFilesShareCacheFeature" \
        --namespace "Microsoft.NetApp"

    # Poll until registered
    for i in {1..60}; do
        FEATURE_STATE=$(az feature show --name "AzureNetAppFilesShareCacheFeature" \
            --namespace "Microsoft.NetApp" \
            --query "properties.state" -o tsv)

        if [ "$FEATURE_STATE" == "Registered" ]; then
            log_info "✓ ANF cache volume feature registered"
            return
        fi

        log_info "Feature registration in progress... ($i/60)"
        sleep 5
    done

    log_warn "Feature registration timeout. Feature may be registered in background."
}

###############################################################################
# Step 10: Verify GPU Nodes
###############################################################################
verify_gpu_nodes() {
    log_info "Verifying GPU node readiness..."

    # Count GPU nodes
    GPU_NODES=$(kubectl get nodes -L accelerator | grep -c "nvidia-gpu" || echo 0)

    if [ "$GPU_NODES" -eq 0 ]; then
        log_warn "No GPU nodes detected. Ensure AKS node pool has GPU nodes."
        log_warn "Add GPU node pool: az aks nodepool add --resource-group $RESOURCE_GROUP --cluster-name $CLUSTER_NAME --name gpunodes --node-vm-size Standard_ND6s --enable-cluster-autoscaling"
        return 1
    fi

    log_info "✓ GPU nodes detected: $GPU_NODES"

    # Show GPU capacity
    kubectl describe nodes | grep -A 2 "nvidia.com/gpu:" || true
}

###############################################################################
# Step 11: Status Summary
###############################################################################
print_status() {
    log_info "=== Azure AKS Setup Summary ==="
    log_info "Cluster: $CLUSTER_NAME"
    log_info "Resource Group: $RESOURCE_GROUP"
    log_info "Location: $AZURE_LOCATION"
    log_info "Namespace: $NAMESPACE"

    log_info ""
    log_info "Installed Components:"

    # Check GPU Operator
    if kubectl get deployment -n gpu-operator-system gpu-operator &>/dev/null; then
        log_info "✓ GPU Operator (AKS)"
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
    if kubectl get sc anf-premium &>/dev/null; then
        log_info "✓ StorageClass (anf-premium)"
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
    log_info "3. Submit fine-tuning job: kubectl apply -f fine-tuning/azure/nemo-finetune-job.yaml"
    log_info "4. Monitor job: kubectl logs -f job/nemo-finetune-nexus-dynamics-azure"
}

###############################################################################
# Main Execution
###############################################################################
main() {
    log_info "=== Azure AKS Setup for Cognitive Teleportation PoC ==="

    verify_prerequisites
    get_aks_credentials
    create_namespace
    install_gpu_operator
    install_trident
    configure_anf_backend
    create_storage_class
    create_ngc_secret
    register_anf_cache_feature
    verify_gpu_nodes
    print_status

    log_info "=== Azure Setup Complete ==="
}

main "$@"

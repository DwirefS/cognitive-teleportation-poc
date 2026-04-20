#!/bin/bash

# Cognitive Teleportation PoC - AWS Infrastructure Deployment Helper
# This script simplifies common Terraform operations and provides utilities
# for cluster management and troubleshooting.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_NAME="cognitive-teleportation-poc"
REGION="${AWS_REGION:-us-west-2}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Helper functions
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

check_prerequisites() {
    log_info "Checking prerequisites..."

    local required_tools=("terraform" "aws" "kubectl" "jq")
    for tool in "${required_tools[@]}"; do
        if ! command -v "$tool" &> /dev/null; then
            log_error "$tool is not installed. Please install it first."
            exit 1
        fi
    done

    # Check AWS credentials
    if ! aws sts get-caller-identity &> /dev/null; then
        log_error "AWS credentials not configured. Run 'aws configure'."
        exit 1
    fi

    log_success "All prerequisites met"
}

init_terraform() {
    log_info "Initializing Terraform..."
    cd "$SCRIPT_DIR"
    terraform init -upgrade
    log_success "Terraform initialized"
}

plan_deployment() {
    log_info "Planning deployment..."
    cd "$SCRIPT_DIR"

    if [ ! -f "terraform.tfvars" ]; then
        log_error "terraform.tfvars not found. Copy from terraform.tfvars.example and customize."
        exit 1
    fi

    terraform plan -out=tfplan
    log_success "Plan saved to tfplan"
}

apply_deployment() {
    log_info "Applying Terraform configuration..."
    cd "$SCRIPT_DIR"

    if [ ! -f "tfplan" ]; then
        log_error "No plan found. Run 'deploy.sh plan' first."
        exit 1
    fi

    read -p "Are you sure you want to deploy? (yes/no): " -r
    if [[ $REPLY != "yes" ]]; then
        log_warning "Deployment cancelled"
        return
    fi

    terraform apply tfplan
    rm -f tfplan
    log_success "Infrastructure deployed successfully"
}

configure_kubectl() {
    log_info "Configuring kubectl..."

    local cluster_name="${PROJECT_NAME}-eks"

    aws eks update-kubeconfig \
        --region "$REGION" \
        --name "$cluster_name"

    log_success "kubectl configured for $cluster_name"

    # Verify connection
    log_info "Verifying cluster connection..."
    if kubectl cluster-info &> /dev/null; then
        log_success "Successfully connected to cluster"
    else
        log_error "Failed to connect to cluster"
        exit 1
    fi
}

get_outputs() {
    log_info "Getting Terraform outputs..."
    cd "$SCRIPT_DIR"

    terraform output -json | jq '.' > outputs.json
    log_success "Outputs saved to outputs.json"

    # Print important outputs
    log_info "Key endpoints:"
    terraform output -raw eks_cluster_endpoint
    terraform output -raw fsxn_dns_name
    terraform output -raw vpn_gateway_id 2>/dev/null || echo "VPN not enabled"
}

retrieve_fsxn_password() {
    log_info "Retrieving FSxN admin password..."
    cd "$SCRIPT_DIR"

    # Get the secret name from Terraform state
    local secret_arn=$(terraform output -raw fsxn_admin_password_secret_arn 2>/dev/null)

    if [ -z "$secret_arn" ]; then
        log_error "FSxN password secret not found"
        return 1
    fi

    # Extract secret name from ARN
    local secret_name=$(echo "$secret_arn" | awk -F: '{print $(NF)}')

    log_info "Retrieving password from $secret_name..."
    aws secretsmanager get-secret-value \
        --secret-id "$secret_name" \
        --region "$REGION" | jq -r '.SecretString'

    log_warning "Store this password securely and change it immediately after first login"
}

setup_fsxn_nfs() {
    log_info "Setting up FSxN NFS storage class..."

    # Get FSxN management IP
    cd "$SCRIPT_DIR"
    local mgmt_ip=$(terraform output -raw fsxn_management_endpoint_ip_address 2>/dev/null)
    local volume_path="/cognitive-volume"

    if [ -z "$mgmt_ip" ]; then
        log_error "Unable to retrieve FSxN management IP"
        return 1
    fi

    log_info "Creating NFS StorageClass..."
    kubectl apply -f - <<EOF
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: fsxn-nfs
provisioner: nfs.csi.k8s.io
parameters:
  server: $mgmt_ip
  path: "$volume_path"
  vers: "3"
  timeo: "600"
  retrans: "3"
  hard: "true"
  intr: "true"
EOF

    log_success "StorageClass created"

    log_info "Creating PersistentVolume..."
    kubectl apply -f - <<EOF
apiVersion: v1
kind: PersistentVolume
metadata:
  name: fsxn-pv-cognitive
spec:
  capacity:
    storage: 500Gi
  accessModes:
    - ReadWriteMany
  nfs:
    server: $mgmt_ip
    path: "$volume_path"
  storageClassName: fsxn-nfs
  persistentVolumeReclaimPolicy: Retain
EOF

    log_success "PersistentVolume created"
}

test_fsxn_connectivity() {
    log_info "Testing FSxN connectivity..."

    cd "$SCRIPT_DIR"
    local mgmt_ip=$(terraform output -raw fsxn_management_endpoint_ip_address 2>/dev/null)

    if [ -z "$mgmt_ip" ]; then
        log_error "Unable to retrieve FSxN IP"
        return 1
    fi

    # Create test pod and mount FSxN
    log_info "Creating test pod..."
    kubectl run fsxn-test \
        --image=alpine:latest \
        --rm -it \
        --restart=Never \
        --overrides='{"spec":{"nodeSelector":{"NodeType":"system"}}}' \
        -- sh -c "apk add nfs-utils && mount -t nfs $mgmt_ip:/cognitive-volume /mnt/test && ls -la /mnt/test && umount /mnt/test"

    log_success "FSxN connectivity test completed"
}

get_gpu_nodes() {
    log_info "GPU Nodes:"
    kubectl get nodes -L workload/gpu 2>/dev/null | grep -E "NAME|gpu" || log_warning "No GPU nodes found"
}

scale_gpu_nodes() {
    local desired_size="$1"
    log_info "Scaling GPU nodes to $desired_size..."

    cd "$SCRIPT_DIR"
    terraform apply -auto-approve -var="gpu_node_group_desired_size=$desired_size"

    log_success "GPU node scaling initiated"
}

show_status() {
    log_info "Infrastructure Status"
    echo ""

    log_info "EKS Cluster:"
    kubectl cluster-info 2>/dev/null | head -2
    echo ""

    log_info "Nodes:"
    kubectl get nodes --no-headers | tail -n +1
    echo ""

    log_info "Namespaces:"
    kubectl get namespaces --no-headers
    echo ""

    log_info "Storage Classes:"
    kubectl get storageclass --no-headers 2>/dev/null || echo "No storage classes"
    echo ""

    cd "$SCRIPT_DIR"
    log_info "VPN Gateway Status:"
    terraform output -raw vpn_gateway_id 2>/dev/null && \
        aws ec2 describe-vpn-connections \
            --vpn-connection-ids "$(terraform output -raw vpn_connection_id 2>/dev/null)" \
            --query 'VpnConnections[0].State' \
            --region "$REGION" 2>/dev/null || log_warning "VPN not enabled"
}

destroy_infrastructure() {
    log_warning "This will destroy all infrastructure. This is irreversible!"
    read -p "Are you absolutely sure? Type 'destroy-${PROJECT_NAME}' to confirm: " -r

    if [[ $REPLY != "destroy-${PROJECT_NAME}" ]]; then
        log_info "Destruction cancelled"
        return
    fi

    log_warning "Destroying infrastructure..."
    cd "$SCRIPT_DIR"
    terraform destroy
    log_success "Infrastructure destroyed"
}

show_help() {
    cat <<EOF
Cognitive Teleportation PoC - AWS Infrastructure Deployment Helper

Usage: $0 <command> [options]

Commands:
    init                  Initialize Terraform
    plan                  Plan infrastructure deployment
    apply                 Apply Terraform configuration (requires plan)
    configure-kubectl     Configure kubectl for EKS cluster
    outputs               Display Terraform outputs
    fsxn-password         Retrieve FSxN admin password
    fsxn-setup            Set up FSxN NFS storage in Kubernetes
    fsxn-test             Test FSxN connectivity from cluster
    gpu-nodes             Show GPU node status
    scale-gpu <number>    Scale GPU nodes to specified count
    status                Show infrastructure status
    destroy               Destroy all infrastructure
    help                  Show this help message

Examples:
    # Full deployment
    $0 init
    $0 plan
    $0 apply
    $0 configure-kubectl
    $0 fsxn-setup

    # Scale GPU nodes
    $0 scale-gpu 2

    # Show status
    $0 status

    # Cleanup
    $0 destroy

Environment Variables:
    AWS_REGION            AWS region (default: us-west-2)

EOF
}

# Main script logic
main() {
    local command="${1:-help}"

    case "$command" in
        init)
            check_prerequisites
            init_terraform
            ;;
        plan)
            check_prerequisites
            plan_deployment
            ;;
        apply)
            check_prerequisites
            apply_deployment
            ;;
        configure-kubectl)
            check_prerequisites
            configure_kubectl
            ;;
        outputs)
            cd "$SCRIPT_DIR"
            get_outputs
            ;;
        fsxn-password)
            retrieve_fsxn_password
            ;;
        fsxn-setup)
            check_prerequisites
            setup_fsxn_nfs
            ;;
        fsxn-test)
            check_prerequisites
            test_fsxn_connectivity
            ;;
        gpu-nodes)
            get_gpu_nodes
            ;;
        scale-gpu)
            if [ -z "${2:-}" ]; then
                log_error "Please specify desired GPU node count"
                exit 1
            fi
            check_prerequisites
            scale_gpu_nodes "$2"
            ;;
        status)
            check_prerequisites
            show_status
            ;;
        destroy)
            destroy_infrastructure
            ;;
        help|--help|-h)
            show_help
            ;;
        *)
            log_error "Unknown command: $command"
            show_help
            exit 1
            ;;
    esac
}

main "$@"

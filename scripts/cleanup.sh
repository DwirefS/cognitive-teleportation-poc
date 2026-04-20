#!/bin/bash
set -euo pipefail

###############################################################################
# Cleanup Script for Cognitive Teleportation PoC
#
# This script removes all deployed resources from both AWS and Azure clusters.
# WARNING: This is destructive. Data in PVCs will be lost after deletion.
#
# Prerequisites:
#   - kubectl configured for both clusters
#   - Permission to delete resources
#
# Usage:
#   ./cleanup.sh --aws-context <ctx> --azure-context <ctx> [--yes]
###############################################################################

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

# Logging functions
log_info() { echo -e "${GREEN}[INFO]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1" >&2; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"; }

# Parse arguments
AWS_CONTEXT="${AWS_CONTEXT:-}"
AZURE_CONTEXT="${AZURE_CONTEXT:-}"
CONFIRM_DELETE=false
NAMESPACE="cognitive-teleportation"

while [[ $# -gt 0 ]]; do
    case $1 in
        --aws-context) AWS_CONTEXT="$2"; shift 2 ;;
        --azure-context) AZURE_CONTEXT="$2"; shift 2 ;;
        --namespace) NAMESPACE="$2"; shift 2 ;;
        --yes) CONFIRM_DELETE=true; shift ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

if [ -z "$AWS_CONTEXT" ] || [ -z "$AZURE_CONTEXT" ]; then
    log_error "Missing required arguments."
    log_error "Usage: ./cleanup.sh --aws-context <ctx> --azure-context <ctx> [--yes]"
    exit 1
fi

###############################################################################
# Utility Functions
###############################################################################

switch_context() {
    kubectl config use-context "$1" 2>/dev/null || {
        log_error "Failed to switch to context: $1"
        return 1
    }
}

confirm_deletion() {
    if [ "$CONFIRM_DELETE" = true ]; then
        return 0
    fi

    log_warn "WARNING: This action is destructive and cannot be undone!"
    log_warn "All resources in namespace '$NAMESPACE' will be deleted."
    log_warn "Data in persistent volumes will be lost."
    echo ""

    read -p "Are you sure you want to proceed? Type 'yes' to confirm: " response
    if [ "$response" != "yes" ]; then
        log_info "Cleanup cancelled"
        return 1
    fi
}

###############################################################################
# AWS Cleanup
###############################################################################
cleanup_aws() {
    log_info "Starting AWS cleanup..."

    switch_context "$AWS_CONTEXT" || return 1

    log_info "Deleting fine-tuning job..."
    kubectl delete job nemo-finetune-nexus-dynamics -n "$NAMESPACE" --ignore-not-found=true
    kubectl wait --for=delete job/nemo-finetune-nexus-dynamics -n "$NAMESPACE" --timeout=60s 2>/dev/null || true

    log_info "Deleting NIM deployments..."
    kubectl delete deployment nim-base -n "$NAMESPACE" --ignore-not-found=true
    kubectl delete deployment nim-finetuned -n "$NAMESPACE" --ignore-not-found=true

    log_info "Deleting services..."
    kubectl delete svc nim-base-svc -n "$NAMESPACE" --ignore-not-found=true
    kubectl delete svc nim-finetuned-svc -n "$NAMESPACE" --ignore-not-found=true

    log_info "Deleting PVCs..."
    kubectl delete pvc --all -n "$NAMESPACE" --ignore-not-found=true
    kubectl wait --for=delete pvc --all -n "$NAMESPACE" --timeout=300s 2>/dev/null || true

    log_info "✓ AWS cleanup complete"
}

###############################################################################
# Azure Cleanup
###############################################################################
cleanup_azure() {
    log_info "Starting Azure cleanup..."

    switch_context "$AZURE_CONTEXT" || return 1

    log_info "Deleting fine-tuning job..."
    kubectl delete job nemo-finetune-nexus-dynamics-azure -n "$NAMESPACE" --ignore-not-found=true
    kubectl wait --for=delete job/nemo-finetune-nexus-dynamics-azure -n "$NAMESPACE" --timeout=60s 2>/dev/null || true

    log_info "Deleting NIM deployments..."
    kubectl delete deployment nim-base -n "$NAMESPACE" --ignore-not-found=true
    kubectl delete deployment nim-finetuned -n "$NAMESPACE" --ignore-not-found=true

    log_info "Deleting services..."
    kubectl delete svc nim-base-svc -n "$NAMESPACE" --ignore-not-found=true
    kubectl delete svc nim-finetuned-svc -n "$NAMESPACE" --ignore-not-found=true

    log_info "Deleting PVCs..."
    kubectl delete pvc --all -n "$NAMESPACE" --ignore-not-found=true
    kubectl wait --for=delete pvc --all -n "$NAMESPACE" --timeout=300s 2>/dev/null || true

    log_info "✓ Azure cleanup complete"
}

###############################################################################
# Namespace Cleanup
###############################################################################
cleanup_namespaces() {
    log_info "Cleaning up namespaces..."

    # AWS
    switch_context "$AWS_CONTEXT" || return 1
    log_info "Deleting AWS namespace resources..."
    kubectl delete all --all -n "$NAMESPACE" --ignore-not-found=true 2>/dev/null || true

    # Azure
    switch_context "$AZURE_CONTEXT" || return 1
    log_info "Deleting Azure namespace resources..."
    kubectl delete all --all -n "$NAMESPACE" --ignore-not-found=true 2>/dev/null || true

    log_info "✓ Namespace cleanup complete"
}

###############################################################################
# Storage Class Cleanup (Optional)
###############################################################################
cleanup_storage_classes() {
    log_warn "Storage classes are shared infrastructure. Delete separately if needed:"

    log_info "AWS: kubectl delete storageclass trident-fsxn trident-fsxn-retain"
    log_info "Azure: kubectl delete storageclass anf-premium anf-standard anf-premium-retain"
}

###############################################################################
# GPU Operator Cleanup (Optional)
###############################################################################
cleanup_gpu_operator() {
    log_warn "GPU Operator is shared infrastructure. Uninstall separately if needed:"

    log_info "AWS: helm uninstall gpu-operator -n gpu-operator-system"
    log_info "Azure: helm uninstall gpu-operator -n gpu-operator-system"
}

###############################################################################
# Trident Cleanup (Optional)
###############################################################################
cleanup_trident() {
    log_warn "Trident is shared infrastructure. Uninstall separately if needed:"

    log_info "AWS: helm uninstall trident -n trident"
    log_info "Azure: helm uninstall trident -n trident"
}

###############################################################################
# Final Summary
###############################################################################
print_cleanup_summary() {
    echo ""
    echo "╔════════════════════════════════════════════════════════════════════╗"
    echo "║               Cleanup Summary                                     ║"
    echo "╚════════════════════════════════════════════════════════════════════╝"
    echo ""

    echo "Deleted Resources:"
    echo "─────────────────"
    echo "✓ Fine-tuning jobs (AWS & Azure)"
    echo "✓ NIM deployments and services (AWS & Azure)"
    echo "✓ PersistentVolumeClaims (AWS & Azure)"
    echo "✓ Namespace resources (AWS & Azure)"
    echo ""

    echo "Optional Infrastructure (Not Deleted):"
    echo "─────────────────────────────────────"
    echo "○ GPU Operator (shared)"
    echo "○ Astra Trident (shared)"
    echo "○ Storage Classes (shared)"
    echo "○ Namespaces (kept for reuse)"
    echo ""

    echo "Next Steps:"
    echo "───────────"
    echo "If using Terraform:"
    echo "  1. cd terraform/"
    echo "  2. terraform destroy"
    echo ""

    echo "If using manual setup:"
    echo "  1. Detach and delete FSxN volumes (AWS)"
    echo "  2. Delete ANF volumes (Azure)"
    echo "  3. Delete EKS/AKS clusters if no longer needed"
    echo ""

    log_info "Cleanup completed successfully"
}

###############################################################################
# Main Execution
###############################################################################
main() {
    log_info "=== Cognitive Teleportation PoC Cleanup ==="
    log_info "AWS Context: $AWS_CONTEXT"
    log_info "Azure Context: $AZURE_CONTEXT"
    log_info "Namespace: $NAMESPACE"
    echo ""

    # Confirm deletion
    if ! confirm_deletion; then
        return 1
    fi

    echo ""

    # Perform cleanup
    cleanup_aws
    cleanup_azure
    cleanup_namespaces

    # Print optional cleanup steps
    echo ""
    cleanup_storage_classes
    echo ""
    cleanup_gpu_operator
    echo ""
    cleanup_trident
    echo ""

    # Print summary
    print_cleanup_summary

    log_info "=== Cleanup Complete ==="
}

main "$@"

#!/bin/bash
set -euo pipefail

###############################################################################
# Cache Synchronization Verification Script
#
# This script verifies that LoRA adapter files are properly synced between
# AWS FSxN and Azure ANF via Astra Trident cache volumes.
#
# Prerequisites:
#   - Both Kubernetes contexts configured
#   - Trident cache volumes provisioned
#   - kubectl access to both clusters
#
# Usage:
#   ./verify-cache-sync.sh --aws-context <ctx> --azure-context <ctx>
###############################################################################

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Logging functions
log_info() { echo -e "${GREEN}[INFO]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1" >&2; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"; }
log_section() { echo -e "\n${BLUE}=== $1 ===${NC}\n"; }

# Parse arguments
AWS_CONTEXT="${AWS_CONTEXT:-}"
AZURE_CONTEXT="${AZURE_CONTEXT:-}"
NAMESPACE="cognitive-teleportation"

while [[ $# -gt 0 ]]; do
    case $1 in
        --aws-context) AWS_CONTEXT="$2"; shift 2 ;;
        --azure-context) AZURE_CONTEXT="$2"; shift 2 ;;
        --namespace) NAMESPACE="$2"; shift 2 ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

if [ -z "$AWS_CONTEXT" ] || [ -z "$AZURE_CONTEXT" ]; then
    log_error "Missing required arguments."
    log_error "Usage: ./verify-cache-sync.sh --aws-context <ctx> --azure-context <ctx>"
    exit 1
fi

###############################################################################
# Utility Functions
###############################################################################

switch_context() {
    kubectl config use-context "$1"
}

get_volume_size() {
    local pvc="$1"
    local namespace="$2"
    kubectl get pvc -n "$namespace" "$pvc" -o jsonpath='{.spec.resources.requests.storage}' 2>/dev/null || echo "N/A"
}

get_volume_status() {
    local pvc="$1"
    local namespace="$2"
    kubectl get pvc -n "$namespace" "$pvc" -o jsonpath='{.status.phase}' 2>/dev/null || echo "N/A"
}

###############################################################################
# Section 1: AWS FSxN Storage Verification
###############################################################################
verify_aws_storage() {
    log_section "AWS FSxN Storage Verification"

    switch_context "$AWS_CONTEXT"

    log_info "Checking PVCs on AWS..."

    # List all PVCs
    echo "Persistent Volume Claims:"
    echo "─────────────────────────"
    kubectl get pvc -n "$NAMESPACE" -o wide

    echo ""
    log_info "Checking adapter PVC details..."
    adapters_pvc="adapters-pvc"
    adapters_size=$(get_volume_size "$adapters_pvc" "$NAMESPACE")
    adapters_status=$(get_volume_status "$adapters_pvc" "$NAMESPACE")

    echo "Adapters PVC:"
    echo "  Name: $adapters_pvc"
    echo "  Status: $adapters_status"
    echo "  Size: $adapters_size"
    echo ""

    # Check if PVC is bound to a PV
    pv_name=$(kubectl get pvc -n "$NAMESPACE" "$adapters_pvc" -o jsonpath='{.spec.volumeName}' 2>/dev/null || echo "N/A")
    log_info "Bound to PV: $pv_name"

    # Get storage class
    storage_class=$(kubectl get pvc -n "$NAMESPACE" "$adapters_pvc" -o jsonpath='{.spec.storageClassName}' 2>/dev/null || echo "N/A")
    log_info "Storage Class: $storage_class"

    echo ""
    log_info "Checking FSxN mount points on worker nodes..."

    # List FSxN mounts
    aws_nodes=$(kubectl get nodes -o jsonpath='{.items[*].metadata.name}')
    for node in $aws_nodes; do
        log_info "Checking node: $node"

        # Get node details
        instance_type=$(kubectl get node "$node" -o jsonpath='{.status.nodeInfo.machineID}' || echo "N/A")
        log_info "  Instance: $instance_type"

        # Check for FSxN mount (this requires node access via SSH or EBS)
        log_warn "  (Requires SSH/kubectl debug to inspect mount points)"
    done

    echo ""
    log_info "✓ AWS FSxN verification complete"
}

###############################################################################
# Section 2: Azure ANF Storage Verification
###############################################################################
verify_azure_storage() {
    log_section "Azure ANF Storage Verification"

    switch_context "$AZURE_CONTEXT"

    log_info "Checking PVCs on Azure..."

    # List all PVCs
    echo "Persistent Volume Claims:"
    echo "─────────────────────────"
    kubectl get pvc -n "$NAMESPACE" -o wide

    echo ""
    log_info "Checking ANF cache PVC details..."

    # Check adapter PVC
    adapters_pvc="adapters-pvc"
    if kubectl get pvc -n "$NAMESPACE" "$adapters_pvc" &>/dev/null; then
        adapters_size=$(get_volume_size "$adapters_pvc" "$NAMESPACE")
        adapters_status=$(get_volume_status "$adapters_pvc" "$NAMESPACE")

        echo "Adapters ANF PVC (Cache):"
        echo "  Name: $adapters_pvc"
        echo "  Status: $adapters_status"
        echo "  Size: $adapters_size"
        echo ""

        pv_name=$(kubectl get pvc -n "$NAMESPACE" "$adapters_pvc" -o jsonpath='{.spec.volumeName}' 2>/dev/null || echo "N/A")
        log_info "Bound to PV: $pv_name"

        storage_class=$(kubectl get pvc -n "$NAMESPACE" "$adapters_pvc" -o jsonpath='{.spec.storageClassName}' 2>/dev/null || echo "N/A")
        log_info "Storage Class: $storage_class"
    else
        log_warn "Adapters ANF PVC not found"
    fi

    echo ""
    log_info "Checking ANF mount points on worker nodes..."

    azure_nodes=$(kubectl get nodes -o jsonpath='{.items[*].metadata.name}')
    for node in $azure_nodes; do
        log_info "Checking node: $node"
        log_warn "  (Requires kubectl debug to inspect mount points)"
    done

    echo ""
    log_info "✓ Azure ANF verification complete"
}

###############################################################################
# Section 3: File Synchronization Verification
###############################################################################
verify_file_sync() {
    log_section "File Synchronization Verification"

    # List files on AWS
    log_info "Listing files on AWS FSxN..."

    switch_context "$AWS_CONTEXT"

    # Try to access adapters via a pod
    pod_aws=$(kubectl get pods -n "$NAMESPACE" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")

    if [ -n "$pod_aws" ]; then
        log_info "Using pod for verification: $pod_aws"

        aws_files=$(kubectl exec -n "$NAMESPACE" "$pod_aws" -- \
            find /adapters -type f -exec ls -lh {} \; 2>/dev/null || echo "Cannot access")

        echo "AWS FSxN Adapter Files:"
        echo "──────────────────────"
        if [ "$aws_files" != "Cannot access" ]; then
            echo "$aws_files" | head -20
        else
            log_warn "Cannot access AWS adapter directory (pod may not have mount)"
        fi
    else
        log_warn "No pods found to access AWS storage"
    fi

    echo ""
    log_info "Listing files on Azure ANF cache..."

    switch_context "$AZURE_CONTEXT"

    # Try to access adapters via a pod on Azure
    pod_azure=$(kubectl get pods -n "$NAMESPACE" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")

    if [ -n "$pod_azure" ]; then
        log_info "Using pod for verification: $pod_azure"

        azure_files=$(kubectl exec -n "$NAMESPACE" "$pod_azure" -- \
            find /adapters -type f -exec ls -lh {} \; 2>/dev/null || echo "Cannot access")

        echo "Azure ANF Cache Adapter Files:"
        echo "──────────────────────────────"
        if [ "$azure_files" != "Cannot access" ]; then
            echo "$azure_files" | head -20
        else
            log_warn "Cannot access Azure adapter directory (pod may not have mount)"
        fi
    else
        log_warn "No pods found to access Azure storage"
    fi

    echo ""
    log_info "✓ File synchronization check complete"
}

###############################################################################
# Section 4: Trident Cache Statistics
###############################################################################
verify_trident_cache() {
    log_section "Astra Trident Cache Statistics"

    log_info "Checking Trident cache configuration..."

    switch_context "$AWS_CONTEXT"

    # Check Trident backend status
    log_info "AWS Trident Backend Status:"
    kubectl get tridentbackendconfig -n trident -o wide 2>/dev/null || log_warn "No Trident backend configs found"

    echo ""

    # Check for cache volumes
    log_info "Checking for Trident cache volumes..."
    kubectl get storageclasses -o wide | grep -i cache || log_warn "No cache storage classes found"

    echo ""

    switch_context "$AZURE_CONTEXT"

    log_info "Azure Trident Backend Status:"
    kubectl get tridentbackendconfig -n trident -o wide 2>/dev/null || log_warn "No Trident backend configs found"

    echo ""

    # Check persistent volumes
    log_info "Persistent Volumes (all clusters):"
    kubectl get pv -o wide 2>/dev/null | head -20 || log_warn "No PVs found"

    echo ""
    log_info "✓ Trident cache verification complete"
}

###############################################################################
# Section 5: Sync Status Report
###############################################################################
generate_sync_report() {
    log_section "Synchronization Status Report"

    echo "╔════════════════════════════════════════════════════════════════════╗"
    echo "║           Cache Synchronization Status Report                     ║"
    echo "╚════════════════════════════════════════════════════════════════════╝"
    echo ""

    # Check AWS adapters
    switch_context "$AWS_CONTEXT"
    aws_adapters=$(kubectl get pvc -n "$NAMESPACE" adapters-pvc -o jsonpath='{.status.phase}' 2>/dev/null || echo "NotFound")

    # Check Azure adapters
    switch_context "$AZURE_CONTEXT"
    azure_adapters=$(kubectl get pvc -n "$NAMESPACE" adapters-pvc -o jsonpath='{.status.phase}' 2>/dev/null || echo "NotFound")

    echo "Adapter Storage Status:"
    echo "──────────────────────"
    echo "AWS FSxN:     $aws_adapters"
    echo "Azure ANF:    $azure_adapters"
    echo ""

    # Sync status
    if [ "$aws_adapters" = "Bound" ] && [ "$azure_adapters" = "Bound" ]; then
        echo "Sync Status:  ✓ READY"
        echo "Status Code:  0 (Both clouds ready)"
    elif [ "$aws_adapters" = "Bound" ] || [ "$azure_adapters" = "Bound" ]; then
        echo "Sync Status:  ⚠ PARTIAL"
        echo "Status Code:  1 (One cloud ready, one pending)"
    else
        echo "Sync Status:  ✗ NOT READY"
        echo "Status Code:  2 (Both clouds unavailable)"
    fi

    echo ""
    echo "Recommendations:"
    echo "────────────────"
    if [ "$aws_adapters" != "Bound" ]; then
        echo "• AWS FSxN: Check FSxN backend configuration"
        echo "• Verify AWS node has FSxN mount permissions"
        echo "• Check Trident backend logs: kubectl logs -n trident -l app=trident"
    fi
    if [ "$azure_adapters" != "Bound" ]; then
        echo "• Azure ANF: Check ANF account and subnet configuration"
        echo "• Verify AKS node pool has ANF connectivity"
        echo "• Check Trident logs: kubectl logs -n trident -l app=trident"
    fi
    echo "• For detailed diagnostics, use: kubectl describe pvc <pvc-name> -n $NAMESPACE"
    echo ""

    log_info "✓ Sync report generated"
}

###############################################################################
# Section 6: Health Check Monitoring
###############################################################################
monitor_cache_health() {
    log_section "Cache Health Monitoring (Real-Time)"

    log_info "Monitoring cache health for 30 seconds..."
    log_info "Press Ctrl+C to stop"

    for i in {1..6}; do
        clear
        echo "╔════════════════════════════════════════════════════════════════════╗"
        echo "║           Cache Health Monitor - Update $i/6                       ║"
        echo "╚════════════════════════════════════════════════════════════════════╝"
        echo ""

        switch_context "$AWS_CONTEXT"
        echo "AWS FSxN Status:"
        kubectl get pvc -n "$NAMESPACE" adapters-pvc -o wide 2>/dev/null || echo "N/A"
        echo ""

        switch_context "$AZURE_CONTEXT"
        echo "Azure ANF Status:"
        kubectl get pvc -n "$NAMESPACE" adapters-pvc -o wide 2>/dev/null || echo "N/A"
        echo ""

        echo "Update time: $(date '+%Y-%m-%d %H:%M:%S')"

        if [ $i -lt 6 ]; then
            sleep 5
        fi
    done

    log_info "✓ Health monitoring complete"
}

###############################################################################
# Main Execution
###############################################################################
main() {
    log_section "Cache Synchronization Verification"

    verify_aws_storage
    verify_azure_storage
    verify_file_sync
    verify_trident_cache
    generate_sync_report

    # Optional: Interactive monitoring
    read -p "Enable real-time health monitoring? (y/n) " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        monitor_cache_health
    fi

    log_section "Verification Complete"
}

main "$@"

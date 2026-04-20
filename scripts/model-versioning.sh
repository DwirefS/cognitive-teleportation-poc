#!/bin/bash
set -euo pipefail

###############################################################################
# Git for Cognition: Model Versioning Script
#
# Provides ONTAP snapshot and clone operations for model weight version control.
# Supports two backends: AWS FSxN and Azure ANF.
#
# Usage:
#   ./model-versioning.sh snapshot create --name "v1.0-legal-finetune" --cloud aws
#   ./model-versioning.sh snapshot list --cloud aws
#   ./model-versioning.sh snapshot rollback --name "v1.0-legal-finetune" --cloud aws
#   ./model-versioning.sh clone create --name "experiment-branch" --from-snapshot "v1.0" --cloud aws
#   ./model-versioning.sh clone list --cloud aws
#   ./model-versioning.sh clone delete --name "experiment-branch" --cloud aws
#   ./model-versioning.sh history --cloud aws
#   ./model-versioning.sh diff --snap1 "v1.0" --snap2 "v2.0" --cloud aws
#
# Environment variables:
#   FSXN_MGMT_LIF         - FSxN management LIF IP
#   FSXN_SVM_NAME         - SVM name (default: svm0)
#   FSXN_USERNAME         - ONTAP admin username
#   FSXN_PASSWORD         - ONTAP admin password
#   FSXN_VOLUME_NAME      - Volume name (default: model_weights)
#   ANF_RESOURCE_GROUP    - Azure resource group
#   ANF_ACCOUNT_NAME      - Azure NetApp account name
#   ANF_POOL_NAME         - Capacity pool name
#   ANF_VOLUME_NAME       - Volume name (default: model-weights)
#   DRY_RUN               - Set to "true" for dry-run mode
###############################################################################

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Configuration defaults
FSXN_SVM_NAME="${FSXN_SVM_NAME:-svm0}"
FSXN_VOLUME_NAME="${FSXN_VOLUME_NAME:-model_weights}"
ANF_VOLUME_NAME="${ANF_VOLUME_NAME:-model-weights}"
DRY_RUN="${DRY_RUN:-false}"
OUTPUT_FORMAT="text"  # text or json

###############################################################################
# Logging Functions
###############################################################################

log_info() {
    echo -e "${BLUE}[INFO]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1" >&2
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"
}

###############################################################################
# Utility Functions
###############################################################################

show_help() {
    cat << 'EOF'
Usage: ./model-versioning.sh <command> [options]

SNAPSHOT OPERATIONS:
  snapshot create --name <name> --cloud <aws|azure> [--description <desc>] [--dry-run]
      Create a named snapshot of the model weights volume

  snapshot list --cloud <aws|azure> [--json]
      List all snapshots with timestamps and sizes

  snapshot rollback --name <name> --cloud <aws|azure> [--dry-run]
      Rollback volume to a previous snapshot

  snapshot delete --name <name> --cloud <aws|azure> [--dry-run]
      Delete a snapshot

CLONE OPERATIONS (FSxN/AWS only):
  clone create --name <name> --from-snapshot <snap-name> --cloud aws [--dry-run]
      Create a FlexClone from a snapshot

  clone list --cloud aws [--json]
      List all clones

  clone delete --name <name> --cloud aws [--dry-run]
      Delete a FlexClone

HISTORY & DIFF:
  history --cloud <aws|azure> [--json]
      Show all snapshots with timestamps and sizes

  diff --snap1 <name1> --snap2 <name2> --cloud aws [--json]
      Show changed files between two snapshots (AWS FSxN only)

GENERAL OPTIONS:
  --json               Output in JSON format
  --dry-run            Show what would be done without executing
  --help               Show this help message

EXAMPLES:
  ./model-versioning.sh snapshot create --name "v1.0-legal" --cloud aws
  ./model-versioning.sh snapshot list --cloud aws
  ./model-versioning.sh snapshot rollback --name "v1.0-legal" --cloud aws
  ./model-versioning.sh clone create --name "exp-branch" --from-snapshot "v1.0-legal" --cloud aws
  ./model-versioning.sh history --cloud aws --json

EOF
}

validate_cloud_config() {
    local cloud=$1

    if [ "$cloud" = "aws" ]; then
        if [ -z "${FSXN_MGMT_LIF:-}" ] || [ -z "${FSXN_USERNAME:-}" ] || [ -z "${FSXN_PASSWORD:-}" ]; then
            log_error "Missing AWS FSxN configuration. Set: FSXN_MGMT_LIF, FSXN_USERNAME, FSXN_PASSWORD"
            return 1
        fi
    elif [ "$cloud" = "azure" ]; then
        if [ -z "${ANF_RESOURCE_GROUP:-}" ] || [ -z "${ANF_ACCOUNT_NAME:-}" ] || [ -z "${ANF_POOL_NAME:-}" ]; then
            log_error "Missing Azure ANF configuration. Set: ANF_RESOURCE_GROUP, ANF_ACCOUNT_NAME, ANF_POOL_NAME"
            return 1
        fi
        # Check Azure CLI is available
        if ! command -v az &> /dev/null; then
            log_error "Azure CLI (az) not found. Install it to use Azure ANF operations."
            return 1
        fi
    else
        log_error "Invalid cloud: $cloud. Use 'aws' or 'azure'."
        return 1
    fi

    return 0
}

check_connectivity() {
    local cloud=$1

    if [ "$cloud" = "aws" ]; then
        log_info "Checking FSxN connectivity to $FSXN_MGMT_LIF..."
        if ! curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
            "https://${FSXN_MGMT_LIF}/api/cluster" > /dev/null 2>&1; then
            log_error "Failed to connect to FSxN management LIF: $FSXN_MGMT_LIF"
            return 1
        fi
        log_success "FSxN connectivity verified"
    elif [ "$cloud" = "azure" ]; then
        log_info "Checking Azure credentials..."
        if ! az account show > /dev/null 2>&1; then
            log_error "Azure CLI authentication failed. Run 'az login' first."
            return 1
        fi
        log_success "Azure authentication verified"
    fi

    return 0
}

get_fsxn_volume_uuid() {
    local volume_name=$1

    log_info "Looking up volume UUID for: $volume_name"

    local response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes?name=${volume_name}&svm.name=${FSXN_SVM_NAME}")

    local uuid=$(echo "$response" | jq -r '.records[0].uuid // empty' 2>/dev/null)

    if [ -z "$uuid" ]; then
        log_error "Volume not found: $volume_name"
        return 1
    fi

    echo "$uuid"
}

###############################################################################
# FSxN (AWS) Snapshot Operations
###############################################################################

fsxn_snapshot_create() {
    local snap_name=$1
    local description=${2:-}

    log_info "Creating FSxN snapshot: $snap_name"

    local volume_uuid
    volume_uuid=$(get_fsxn_volume_uuid "$FSXN_VOLUME_NAME") || return 1

    # Generate timestamp-based name if not provided
    local full_snap_name="${FSXN_VOLUME_NAME}_${snap_name}_$(date +%Y%m%d-%H%M%S)"

    local payload=$(cat << JSON
{
  "name": "$full_snap_name",
  "comment": "${description:-Model weights snapshot}"
}
JSON
)

    if [ "$DRY_RUN" = "true" ]; then
        log_warn "[DRY RUN] Would create snapshot: $full_snap_name"
        echo "$payload" | jq '.' 2>/dev/null || echo "$payload"
        return 0
    fi

    local response=$(curl -s -k -X POST \
        -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        -H "Content-Type: application/json" \
        -d "$payload" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots")

    local snap_uuid=$(echo "$response" | jq -r '.uuid // empty' 2>/dev/null)

    if [ -z "$snap_uuid" ]; then
        log_error "Failed to create snapshot. Response: $response"
        return 1
    fi

    log_success "Snapshot created: $full_snap_name (UUID: $snap_uuid)"
    echo "$full_snap_name"
}

fsxn_snapshot_list() {
    log_info "Listing FSxN snapshots"

    local volume_uuid
    volume_uuid=$(get_fsxn_volume_uuid "$FSXN_VOLUME_NAME") || return 1

    local response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots")

    if [ "$OUTPUT_FORMAT" = "json" ]; then
        echo "$response" | jq '.'
    else
        echo "$response" | jq -r '.records[] | "\(.name) - Created: \(.create_time) - Size: \(.size / 1073741824 | round)GB"'
    fi
}

fsxn_snapshot_rollback() {
    local snap_name=$1

    log_info "Rolling back FSxN volume to snapshot: $snap_name"

    local volume_uuid
    volume_uuid=$(get_fsxn_volume_uuid "$FSXN_VOLUME_NAME") || return 1

    # Find snapshot UUID by name
    local snap_response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots")

    local snap_uuid=$(echo "$snap_response" | jq -r ".records[] | select(.name == \"$snap_name\") | .uuid" 2>/dev/null | head -1)

    if [ -z "$snap_uuid" ]; then
        log_error "Snapshot not found: $snap_name"
        return 1
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_warn "[DRY RUN] Would rollback to snapshot: $snap_name (UUID: $snap_uuid)"
        return 0
    fi

    log_warn "WARNING: Rolling back will discard all changes since snapshot creation!"
    read -p "Type 'yes' to confirm rollback: " confirm
    if [ "$confirm" != "yes" ]; then
        log_info "Rollback cancelled"
        return 0
    fi

    local payload=$(cat << JSON
{
  "restore_to": {
    "uuid": "$snap_uuid"
  }
}
JSON
)

    local response=$(curl -s -k -X PATCH \
        -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        -H "Content-Type: application/json" \
        -d "$payload" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}")

    if echo "$response" | jq -e '.uuid' > /dev/null 2>&1; then
        log_success "Volume rolled back to snapshot: $snap_name"
    else
        log_error "Failed to rollback. Response: $response"
        return 1
    fi
}

fsxn_snapshot_delete() {
    local snap_name=$1

    log_info "Deleting FSxN snapshot: $snap_name"

    local volume_uuid
    volume_uuid=$(get_fsxn_volume_uuid "$FSXN_VOLUME_NAME") || return 1

    # Find snapshot UUID by name
    local snap_response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots")

    local snap_uuid=$(echo "$snap_response" | jq -r ".records[] | select(.name == \"$snap_name\") | .uuid" 2>/dev/null | head -1)

    if [ -z "$snap_uuid" ]; then
        log_error "Snapshot not found: $snap_name"
        return 1
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_warn "[DRY RUN] Would delete snapshot: $snap_name (UUID: $snap_uuid)"
        return 0
    fi

    local response=$(curl -s -k -X DELETE \
        -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots/${snap_uuid}")

    if [ -z "$response" ] || echo "$response" | jq -e '.error' > /dev/null 2>&1; then
        if [ -z "$response" ]; then
            log_success "Snapshot deleted: $snap_name"
        else
            log_error "Failed to delete snapshot. Response: $response"
            return 1
        fi
    fi
}

###############################################################################
# FSxN (AWS) Clone Operations
###############################################################################

fsxn_clone_create() {
    local clone_name=$1
    local from_snapshot=$2

    log_info "Creating FSxN FlexClone: $clone_name from snapshot: $from_snapshot"

    local volume_uuid
    volume_uuid=$(get_fsxn_volume_uuid "$FSXN_VOLUME_NAME") || return 1

    # Find snapshot UUID
    local snap_response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots")

    local snap_uuid=$(echo "$snap_response" | jq -r ".records[] | select(.name == \"$from_snapshot\") | .uuid" 2>/dev/null | head -1)

    if [ -z "$snap_uuid" ]; then
        log_error "Snapshot not found: $from_snapshot"
        return 1
    fi

    local payload=$(cat << JSON
{
  "name": "$clone_name",
  "svm": { "name": "$FSXN_SVM_NAME" },
  "clone": {
    "is_flexclone": true,
    "parent_snapshot": {
      "uuid": "$snap_uuid"
    }
  }
}
JSON
)

    if [ "$DRY_RUN" = "true" ]; then
        log_warn "[DRY RUN] Would create FlexClone: $clone_name"
        echo "$payload" | jq '.'
        return 0
    fi

    local response=$(curl -s -k -X POST \
        -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        -H "Content-Type: application/json" \
        -d "$payload" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes")

    local clone_uuid=$(echo "$response" | jq -r '.uuid // empty' 2>/dev/null)

    if [ -z "$clone_uuid" ]; then
        log_error "Failed to create FlexClone. Response: $response"
        return 1
    fi

    log_success "FlexClone created: $clone_name (UUID: $clone_uuid)"
    echo "$clone_name"
}

fsxn_clone_list() {
    log_info "Listing FSxN FlexClones"

    local response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes?clone.is_flexclone=true&svm.name=${FSXN_SVM_NAME}")

    if [ "$OUTPUT_FORMAT" = "json" ]; then
        echo "$response" | jq '.'
    else
        echo "$response" | jq -r '.records[] | "\(.name) - Size: \(.space.used / 1073741824 | round)GB - Created: \(.create_time)"'
    fi
}

fsxn_clone_delete() {
    local clone_name=$1

    log_info "Deleting FSxN FlexClone: $clone_name"

    # Find clone UUID by name
    local list_response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes?clone.is_flexclone=true&name=${clone_name}&svm.name=${FSXN_SVM_NAME}")

    local clone_uuid=$(echo "$list_response" | jq -r '.records[0].uuid // empty' 2>/dev/null)

    if [ -z "$clone_uuid" ]; then
        log_error "FlexClone not found: $clone_name"
        return 1
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_warn "[DRY RUN] Would delete FlexClone: $clone_name (UUID: $clone_uuid)"
        return 0
    fi

    local response=$(curl -s -k -X DELETE \
        -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${clone_uuid}")

    if [ -z "$response" ] || echo "$response" | jq -e '.error' > /dev/null 2>&1; then
        if [ -z "$response" ]; then
            log_success "FlexClone deleted: $clone_name"
        else
            log_error "Failed to delete FlexClone. Response: $response"
            return 1
        fi
    fi
}

###############################################################################
# Azure ANF Snapshot Operations
###############################################################################

anf_snapshot_create() {
    local snap_name=$1
    local description=${2:-}

    log_info "Creating ANF snapshot: $snap_name"

    local full_snap_name="${ANF_VOLUME_NAME}_${snap_name}_$(date +%Y%m%d-%H%M%S)"

    if [ "$DRY_RUN" = "true" ]; then
        log_warn "[DRY RUN] Would create ANF snapshot: $full_snap_name"
        log_warn "[DRY RUN] Command: az netappfiles snapshot create --resource-group $ANF_RESOURCE_GROUP --account-name $ANF_ACCOUNT_NAME --pool-name $ANF_POOL_NAME --volume-name $ANF_VOLUME_NAME --name $full_snap_name"
        return 0
    fi

    if az netappfiles snapshot create \
        --resource-group "$ANF_RESOURCE_GROUP" \
        --account-name "$ANF_ACCOUNT_NAME" \
        --pool-name "$ANF_POOL_NAME" \
        --volume-name "$ANF_VOLUME_NAME" \
        --name "$full_snap_name" > /dev/null 2>&1; then
        log_success "Snapshot created: $full_snap_name"
        echo "$full_snap_name"
    else
        log_error "Failed to create ANF snapshot: $full_snap_name"
        return 1
    fi
}

anf_snapshot_list() {
    log_info "Listing ANF snapshots"

    local response=$(az netappfiles snapshot list \
        --resource-group "$ANF_RESOURCE_GROUP" \
        --account-name "$ANF_ACCOUNT_NAME" \
        --pool-name "$ANF_POOL_NAME" \
        --volume-name "$ANF_VOLUME_NAME" 2>/dev/null)

    if [ "$OUTPUT_FORMAT" = "json" ]; then
        echo "$response" | jq '.'
    else
        echo "$response" | jq -r '.[] | "\(.name) - Created: \(.created) - Size: \(.size / 1073741824 | round)GB"'
    fi
}

anf_snapshot_rollback() {
    local snap_name=$1

    log_info "Rolling back ANF volume to snapshot: $snap_name"

    # Find snapshot ID
    local snap_info=$(az netappfiles snapshot list \
        --resource-group "$ANF_RESOURCE_GROUP" \
        --account-name "$ANF_ACCOUNT_NAME" \
        --pool-name "$ANF_POOL_NAME" \
        --volume-name "$ANF_VOLUME_NAME" \
        --query "[?name=='$snap_name']" 2>/dev/null)

    local snap_id=$(echo "$snap_info" | jq -r '.[0].id // empty' 2>/dev/null)

    if [ -z "$snap_id" ]; then
        log_error "Snapshot not found: $snap_name"
        return 1
    fi

    if [ "$DRY_RUN" = "true" ]; then
        log_warn "[DRY RUN] Would rollback to snapshot: $snap_name (ID: $snap_id)"
        return 0
    fi

    log_warn "WARNING: Rolling back will discard all changes since snapshot creation!"
    read -p "Type 'yes' to confirm rollback: " confirm
    if [ "$confirm" != "yes" ]; then
        log_info "Rollback cancelled"
        return 0
    fi

    if az netappfiles volume revert \
        --resource-group "$ANF_RESOURCE_GROUP" \
        --account-name "$ANF_ACCOUNT_NAME" \
        --pool-name "$ANF_POOL_NAME" \
        --volume-name "$ANF_VOLUME_NAME" \
        --snapshot-id "$snap_id" > /dev/null 2>&1; then
        log_success "Volume rolled back to snapshot: $snap_name"
    else
        log_error "Failed to rollback ANF volume"
        return 1
    fi
}

anf_snapshot_delete() {
    local snap_name=$1

    log_info "Deleting ANF snapshot: $snap_name"

    if [ "$DRY_RUN" = "true" ]; then
        log_warn "[DRY RUN] Would delete ANF snapshot: $snap_name"
        return 0
    fi

    if az netappfiles snapshot delete \
        --resource-group "$ANF_RESOURCE_GROUP" \
        --account-name "$ANF_ACCOUNT_NAME" \
        --pool-name "$ANF_POOL_NAME" \
        --volume-name "$ANF_VOLUME_NAME" \
        --name "$snap_name" \
        --yes > /dev/null 2>&1; then
        log_success "Snapshot deleted: $snap_name"
    else
        log_error "Failed to delete ANF snapshot: $snap_name"
        return 1
    fi
}

###############################################################################
# History and Diff Operations
###############################################################################

fsxn_history() {
    log_info "Retrieving FSxN snapshot history"

    local volume_uuid
    volume_uuid=$(get_fsxn_volume_uuid "$FSXN_VOLUME_NAME") || return 1

    local response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots?order_by=create_time&sort=desc")

    if [ "$OUTPUT_FORMAT" = "json" ]; then
        echo "$response" | jq '.'
    else
        echo -e "\n${BLUE}Snapshot History (most recent first):${NC}\n"
        echo "$response" | jq -r '.records[] | "Name: \(.name)\nCreated: \(.create_time)\nSize: \(.size / 1073741824 | round)GB\nComment: \(.comment // "N/A")\n"'
    fi
}

anf_history() {
    log_info "Retrieving ANF snapshot history"

    local response=$(az netappfiles snapshot list \
        --resource-group "$ANF_RESOURCE_GROUP" \
        --account-name "$ANF_ACCOUNT_NAME" \
        --pool-name "$ANF_POOL_NAME" \
        --volume-name "$ANF_VOLUME_NAME" 2>/dev/null)

    if [ "$OUTPUT_FORMAT" = "json" ]; then
        echo "$response" | jq '.'
    else
        echo -e "\n${BLUE}Snapshot History:${NC}\n"
        echo "$response" | jq -r '.[] | "Name: \(.name)\nCreated: \(.created)\nSize: \(.size / 1073741824 | round)GB\n"'
    fi
}

fsxn_diff() {
    local snap1=$1
    local snap2=$2

    log_info "Computing diff between snapshots: $snap1 -> $snap2"

    local volume_uuid
    volume_uuid=$(get_fsxn_volume_uuid "$FSXN_VOLUME_NAME") || return 1

    # Find both snapshots
    local snap_response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots")

    local snap1_uuid=$(echo "$snap_response" | jq -r ".records[] | select(.name == \"$snap1\") | .uuid" 2>/dev/null | head -1)
    local snap2_uuid=$(echo "$snap_response" | jq -r ".records[] | select(.name == \"$snap2\") | .uuid" 2>/dev/null | head -1)

    if [ -z "$snap1_uuid" ] || [ -z "$snap2_uuid" ]; then
        log_error "One or both snapshots not found"
        return 1
    fi

    log_warn "Note: File-level diff requires ONTAP 9.10+. Using snapshot metadata comparison."

    local snap1_data=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots/${snap1_uuid}")

    local snap2_data=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots/${snap2_uuid}")

    if [ "$OUTPUT_FORMAT" = "json" ]; then
        echo "{\"snapshot1\": $(echo "$snap1_data" | jq '.'), \"snapshot2\": $(echo "$snap2_data" | jq '.')}"
    else
        echo -e "\n${BLUE}Snapshot Comparison:${NC}\n"
        echo "Snapshot 1: $snap1"
        echo "$snap1_data" | jq '{name, create_time, size}'
        echo ""
        echo "Snapshot 2: $snap2"
        echo "$snap2_data" | jq '{name, create_time, size}'
        echo ""
        echo "Size difference: $(($(echo "$snap2_data" | jq '.size // 0') - $(echo "$snap1_data" | jq '.size // 0'))) bytes"
    fi
}

###############################################################################
# Main Command Handler
###############################################################################

main() {
    if [ $# -eq 0 ]; then
        show_help
        exit 0
    fi

    local command=$1
    shift || true

    case "$command" in
        snapshot)
            local subcommand=$1
            shift || true

            case "$subcommand" in
                create)
                    local snap_name=""
                    local description=""
                    local cloud=""

                    while [ $# -gt 0 ]; do
                        case $1 in
                            --name) snap_name="$2"; shift 2 ;;
                            --description) description="$2"; shift 2 ;;
                            --cloud) cloud="$2"; shift 2 ;;
                            --dry-run) DRY_RUN=true; shift ;;
                            --json) OUTPUT_FORMAT=json; shift ;;
                            *) log_error "Unknown option: $1"; exit 1 ;;
                        esac
                    done

                    if [ -z "$snap_name" ] || [ -z "$cloud" ]; then
                        log_error "Missing required options: --name and --cloud"
                        exit 1
                    fi

                    validate_cloud_config "$cloud" || exit 2
                    check_connectivity "$cloud" || exit 2

                    if [ "$cloud" = "aws" ]; then
                        fsxn_snapshot_create "$snap_name" "$description"
                    else
                        anf_snapshot_create "$snap_name" "$description"
                    fi
                    ;;

                list)
                    local cloud=""

                    while [ $# -gt 0 ]; do
                        case $1 in
                            --cloud) cloud="$2"; shift 2 ;;
                            --json) OUTPUT_FORMAT=json; shift ;;
                            *) log_error "Unknown option: $1"; exit 1 ;;
                        esac
                    done

                    if [ -z "$cloud" ]; then
                        log_error "Missing required option: --cloud"
                        exit 1
                    fi

                    validate_cloud_config "$cloud" || exit 2
                    check_connectivity "$cloud" || exit 2

                    if [ "$cloud" = "aws" ]; then
                        fsxn_snapshot_list
                    else
                        anf_snapshot_list
                    fi
                    ;;

                rollback)
                    local snap_name=""
                    local cloud=""

                    while [ $# -gt 0 ]; do
                        case $1 in
                            --name) snap_name="$2"; shift 2 ;;
                            --cloud) cloud="$2"; shift 2 ;;
                            --dry-run) DRY_RUN=true; shift ;;
                            *) log_error "Unknown option: $1"; exit 1 ;;
                        esac
                    done

                    if [ -z "$snap_name" ] || [ -z "$cloud" ]; then
                        log_error "Missing required options: --name and --cloud"
                        exit 1
                    fi

                    validate_cloud_config "$cloud" || exit 2
                    check_connectivity "$cloud" || exit 2

                    if [ "$cloud" = "aws" ]; then
                        fsxn_snapshot_rollback "$snap_name"
                    else
                        anf_snapshot_rollback "$snap_name"
                    fi
                    ;;

                delete)
                    local snap_name=""
                    local cloud=""

                    while [ $# -gt 0 ]; do
                        case $1 in
                            --name) snap_name="$2"; shift 2 ;;
                            --cloud) cloud="$2"; shift 2 ;;
                            --dry-run) DRY_RUN=true; shift ;;
                            *) log_error "Unknown option: $1"; exit 1 ;;
                        esac
                    done

                    if [ -z "$snap_name" ] || [ -z "$cloud" ]; then
                        log_error "Missing required options: --name and --cloud"
                        exit 1
                    fi

                    validate_cloud_config "$cloud" || exit 2
                    check_connectivity "$cloud" || exit 2

                    if [ "$cloud" = "aws" ]; then
                        fsxn_snapshot_delete "$snap_name"
                    else
                        anf_snapshot_delete "$snap_name"
                    fi
                    ;;

                *)
                    log_error "Unknown subcommand: $subcommand"
                    show_help
                    exit 1
                    ;;
            esac
            ;;

        clone)
            local subcommand=$1
            shift || true

            case "$subcommand" in
                create)
                    local clone_name=""
                    local from_snapshot=""
                    local cloud=""

                    while [ $# -gt 0 ]; do
                        case $1 in
                            --name) clone_name="$2"; shift 2 ;;
                            --from-snapshot) from_snapshot="$2"; shift 2 ;;
                            --cloud) cloud="$2"; shift 2 ;;
                            --dry-run) DRY_RUN=true; shift ;;
                            *) log_error "Unknown option: $1"; exit 1 ;;
                        esac
                    done

                    if [ -z "$clone_name" ] || [ -z "$from_snapshot" ] || [ -z "$cloud" ]; then
                        log_error "Missing required options: --name, --from-snapshot, and --cloud"
                        exit 1
                    fi

                    if [ "$cloud" != "aws" ]; then
                        log_error "FlexClone is only supported on AWS. ANF doesn't support cloning via Azure CLI."
                        exit 1
                    fi

                    validate_cloud_config "$cloud" || exit 2
                    check_connectivity "$cloud" || exit 2
                    fsxn_clone_create "$clone_name" "$from_snapshot"
                    ;;

                list)
                    local cloud=""

                    while [ $# -gt 0 ]; do
                        case $1 in
                            --cloud) cloud="$2"; shift 2 ;;
                            --json) OUTPUT_FORMAT=json; shift ;;
                            *) log_error "Unknown option: $1"; exit 1 ;;
                        esac
                    done

                    if [ -z "$cloud" ]; then
                        log_error "Missing required option: --cloud"
                        exit 1
                    fi

                    if [ "$cloud" != "aws" ]; then
                        log_error "FlexClone listing is only supported on AWS"
                        exit 1
                    fi

                    validate_cloud_config "$cloud" || exit 2
                    check_connectivity "$cloud" || exit 2
                    fsxn_clone_list
                    ;;

                delete)
                    local clone_name=""
                    local cloud=""

                    while [ $# -gt 0 ]; do
                        case $1 in
                            --name) clone_name="$2"; shift 2 ;;
                            --cloud) cloud="$2"; shift 2 ;;
                            --dry-run) DRY_RUN=true; shift ;;
                            *) log_error "Unknown option: $1"; exit 1 ;;
                        esac
                    done

                    if [ -z "$clone_name" ] || [ -z "$cloud" ]; then
                        log_error "Missing required options: --name and --cloud"
                        exit 1
                    fi

                    if [ "$cloud" != "aws" ]; then
                        log_error "FlexClone deletion is only supported on AWS"
                        exit 1
                    fi

                    validate_cloud_config "$cloud" || exit 2
                    check_connectivity "$cloud" || exit 2
                    fsxn_clone_delete "$clone_name"
                    ;;

                *)
                    log_error "Unknown subcommand: $subcommand"
                    show_help
                    exit 1
                    ;;
            esac
            ;;

        history)
            local cloud=""

            while [ $# -gt 0 ]; do
                case $1 in
                    --cloud) cloud="$2"; shift 2 ;;
                    --json) OUTPUT_FORMAT=json; shift ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            if [ -z "$cloud" ]; then
                log_error "Missing required option: --cloud"
                exit 1
            fi

            validate_cloud_config "$cloud" || exit 2
            check_connectivity "$cloud" || exit 2

            if [ "$cloud" = "aws" ]; then
                fsxn_history
            else
                anf_history
            fi
            ;;

        diff)
            local snap1=""
            local snap2=""
            local cloud=""

            while [ $# -gt 0 ]; do
                case $1 in
                    --snap1) snap1="$2"; shift 2 ;;
                    --snap2) snap2="$2"; shift 2 ;;
                    --cloud) cloud="$2"; shift 2 ;;
                    --json) OUTPUT_FORMAT=json; shift ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            if [ -z "$snap1" ] || [ -z "$snap2" ] || [ -z "$cloud" ]; then
                log_error "Missing required options: --snap1, --snap2, and --cloud"
                exit 1
            fi

            if [ "$cloud" != "aws" ]; then
                log_error "Diff operation is only supported on AWS FSxN"
                exit 1
            fi

            validate_cloud_config "$cloud" || exit 2
            check_connectivity "$cloud" || exit 2
            fsxn_diff "$snap1" "$snap2"
            ;;

        --help|-h)
            show_help
            ;;

        *)
            log_error "Unknown command: $command"
            show_help
            exit 1
            ;;
    esac
}

# Run main function
main "$@"

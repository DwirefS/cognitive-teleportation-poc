#!/bin/bash
set -euo pipefail

###############################################################################
# Post Fine-Tune Snapshot Hook
#
# This hook script runs AFTER a fine-tuning job completes. It creates a named
# snapshot on the appropriate volume, logs the snapshot details, and optionally
# triggers cache refresh on the other cloud.
#
# Usage:
#   ./post-finetune-snapshot.sh --adapter "nexus-dynamics" --version "v1.0" \
#       --cloud aws --description "Initial legal domain fine-tune"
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
#   ADAPTER_MOUNT_PATH    - Path to adapter on shared volume (optional)
#   CACHE_REFRESH_ENABLED - Set to "true" to trigger cache refresh (default: false)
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
ADAPTER_MOUNT_PATH="${ADAPTER_MOUNT_PATH:-/mnt/model_weights/adapters}"
CACHE_REFRESH_ENABLED="${CACHE_REFRESH_ENABLED:-false}"
VERSION_LOG_FILE="${ADAPTER_MOUNT_PATH}/../MODEL_VERSIONS.log"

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
# Helper Functions
###############################################################################

show_help() {
    cat << 'EOF'
Usage: ./post-finetune-snapshot.sh --adapter <name> --version <version> \
       --cloud <aws|azure> [--description <desc>]

REQUIRED OPTIONS:
  --adapter <name>      Name of the adapter (e.g., "nexus-dynamics")
  --version <version>   Semantic version (e.g., "v1.0", "v2.1-rc1")
  --cloud <aws|azure>   Which cloud's storage to snapshot

OPTIONAL OPTIONS:
  --description <text>  Snapshot description (default: auto-generated)
  --adapter-path <path> Path to adapter on volume (default: /mnt/model_weights/adapters)
  --no-cache-refresh    Don't trigger cache refresh on other cloud
  --help               Show this help message

EXAMPLES:
  ./post-finetune-snapshot.sh --adapter "nexus-dynamics" --version "v1.0" \
      --cloud aws --description "Initial legal domain fine-tune"

  ./post-finetune-snapshot.sh --adapter "nexus-dynamics-azure" --version "v1.2" \
      --cloud azure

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

    local response=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes?name=${volume_name}&svm.name=${FSXN_SVM_NAME}")

    local uuid=$(echo "$response" | jq -r '.records[0].uuid // empty' 2>/dev/null)

    if [ -z "$uuid" ]; then
        log_error "Volume not found: $volume_name"
        return 1
    fi

    echo "$uuid"
}

get_adapter_size() {
    if [ -d "$ADAPTER_MOUNT_PATH" ]; then
        du -sh "$ADAPTER_MOUNT_PATH" 2>/dev/null | awk '{print $1}' || echo "unknown"
    else
        echo "unknown"
    fi
}

get_adapter_file_count() {
    if [ -d "$ADAPTER_MOUNT_PATH" ]; then
        find "$ADAPTER_MOUNT_PATH" -type f 2>/dev/null | wc -l || echo "unknown"
    else
        echo "unknown"
    fi
}

###############################################################################
# AWS FSxN Snapshot Creation
###############################################################################

create_fsxn_snapshot() {
    local adapter=$1
    local version=$2
    local description=$3

    log_info "Creating FSxN snapshot for adapter: $adapter (version: $version)"

    local volume_uuid
    volume_uuid=$(get_fsxn_volume_uuid "$FSXN_VOLUME_NAME") || return 1

    # Generate snapshot name: {adapter}_{version}_{timestamp}
    local snap_name="${adapter}_${version}_$(date +%Y%m%d-%H%M%S)"

    local payload=$(cat << JSON
{
  "name": "$snap_name",
  "comment": "${description:-Fine-tune snapshot for ${adapter} ${version}}"
}
JSON
)

    log_info "Creating snapshot: $snap_name"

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

    log_success "FSxN snapshot created: $snap_name (UUID: $snap_uuid)"

    # Get snapshot details for logging
    local snap_details=$(curl -s -k -u "${FSXN_USERNAME}:${FSXN_PASSWORD}" \
        "https://${FSXN_MGMT_LIF}/api/storage/volumes/${volume_uuid}/snapshots/${snap_uuid}")

    local snap_size=$(echo "$snap_details" | jq -r '.size // 0' 2>/dev/null)
    local snap_created=$(echo "$snap_details" | jq -r '.create_time // ""' 2>/dev/null)

    # Log to version file
    log_version_entry "$adapter" "$version" "aws" "$snap_name" "$snap_size" "$snap_created"

    echo "$snap_name"
}

###############################################################################
# Azure ANF Snapshot Creation
###############################################################################

create_anf_snapshot() {
    local adapter=$1
    local version=$2
    local description=$3

    log_info "Creating ANF snapshot for adapter: $adapter (version: $version)"

    # Generate snapshot name: {adapter}_{version}_{timestamp}
    local snap_name="${adapter}_${version}_$(date +%Y%m%d-%H%M%S)"

    log_info "Creating snapshot: $snap_name"

    if ! az netappfiles snapshot create \
        --resource-group "$ANF_RESOURCE_GROUP" \
        --account-name "$ANF_ACCOUNT_NAME" \
        --pool-name "$ANF_POOL_NAME" \
        --volume-name "$ANF_VOLUME_NAME" \
        --name "$snap_name" > /dev/null 2>&1; then
        log_error "Failed to create ANF snapshot: $snap_name"
        return 1
    fi

    log_success "ANF snapshot created: $snap_name"

    # Get snapshot details
    local snap_details=$(az netappfiles snapshot show \
        --resource-group "$ANF_RESOURCE_GROUP" \
        --account-name "$ANF_ACCOUNT_NAME" \
        --pool-name "$ANF_POOL_NAME" \
        --volume-name "$ANF_VOLUME_NAME" \
        --name "$snap_name" 2>/dev/null)

    local snap_size=$(echo "$snap_details" | jq -r '.properties.size // 0' 2>/dev/null)
    local snap_created=$(echo "$snap_details" | jq -r '.properties.created // ""' 2>/dev/null)

    # Log to version file
    log_version_entry "$adapter" "$version" "azure" "$snap_name" "$snap_size" "$snap_created"

    echo "$snap_name"
}

###############################################################################
# Version Logging
###############################################################################

log_version_entry() {
    local adapter=$1
    local version=$2
    local cloud=$3
    local snap_name=$4
    local snap_size=$5
    local snap_created=$6

    # Ensure log file directory exists
    local log_dir=$(dirname "$VERSION_LOG_FILE")
    if [ ! -d "$log_dir" ]; then
        log_warn "Log directory does not exist: $log_dir. Skipping log entry."
        return 0
    fi

    # Create header if file doesn't exist
    if [ ! -f "$VERSION_LOG_FILE" ]; then
        {
            echo "# Model Versions Log"
            echo "# Generated: $(date '+%Y-%m-%d %H:%M:%S')"
            echo "# Format: timestamp|adapter|version|cloud|snapshot_name|snapshot_size|snapshot_created|adapter_size|adapter_files"
            echo ""
        } > "$VERSION_LOG_FILE"
    fi

    local adapter_size=$(get_adapter_size)
    local adapter_files=$(get_adapter_file_count)

    {
        echo "$(date '+%Y-%m-%d %H:%M:%S')|${adapter}|${version}|${cloud}|${snap_name}|${snap_size}|${snap_created}|${adapter_size}|${adapter_files}"
    } >> "$VERSION_LOG_FILE"

    log_success "Version entry logged to: $VERSION_LOG_FILE"
}

###############################################################################
# Cache Refresh (triggers refresh on opposite cloud if enabled)
###############################################################################

trigger_cache_refresh() {
    local current_cloud=$1
    local opposite_cloud="azure"

    if [ "$current_cloud" = "azure" ]; then
        opposite_cloud="aws"
    fi

    if [ "$CACHE_REFRESH_ENABLED" != "true" ]; then
        log_info "Cache refresh disabled. Skipping."
        return 0
    fi

    log_info "Triggering cache refresh on $opposite_cloud..."

    # For ANF cache volumes, trigger a refresh by touching a refresh marker file
    # This is a signaling mechanism for the cache volume to invalidate and refresh
    local refresh_marker="/mnt/model_weights/.cache-refresh-$(date +%s)"

    if [ -w "/mnt/model_weights" ]; then
        touch "$refresh_marker" 2>/dev/null || true
        log_info "Cache refresh marker created: $refresh_marker"
    else
        log_warn "Cannot write cache refresh marker (permission denied)"
    fi

    log_success "Cache refresh triggered for $opposite_cloud"
}

###############################################################################
# Main Function
###############################################################################

main() {
    if [ $# -eq 0 ]; then
        show_help
        exit 0
    fi

    local adapter=""
    local version=""
    local cloud=""
    local description=""

    while [ $# -gt 0 ]; do
        case $1 in
            --adapter) adapter="$2"; shift 2 ;;
            --version) version="$2"; shift 2 ;;
            --cloud) cloud="$2"; shift 2 ;;
            --description) description="$2"; shift 2 ;;
            --adapter-path) ADAPTER_MOUNT_PATH="$2"; shift 2 ;;
            --no-cache-refresh) CACHE_REFRESH_ENABLED=false; shift ;;
            --help|-h) show_help; exit 0 ;;
            *) log_error "Unknown option: $1"; exit 1 ;;
        esac
    done

    # Validate required arguments
    if [ -z "$adapter" ] || [ -z "$version" ] || [ -z "$cloud" ]; then
        log_error "Missing required arguments"
        show_help
        exit 1
    fi

    # Set default description if not provided
    if [ -z "$description" ]; then
        description="Fine-tune snapshot: ${adapter} ${version}"
    fi

    log_info "========================================"
    log_info "Post Fine-Tune Snapshot Hook"
    log_info "========================================"
    log_info "Adapter: $adapter"
    log_info "Version: $version"
    log_info "Cloud: $cloud"
    log_info "Description: $description"
    log_info "========================================"

    # Validate configuration and connectivity
    validate_cloud_config "$cloud" || exit 2
    check_connectivity "$cloud" || exit 2

    local snapshot_name=""

    # Create snapshot on appropriate cloud
    if [ "$cloud" = "aws" ]; then
        snapshot_name=$(create_fsxn_snapshot "$adapter" "$version" "$description") || exit 1
    elif [ "$cloud" = "azure" ]; then
        snapshot_name=$(create_anf_snapshot "$adapter" "$version" "$description") || exit 1
    else
        log_error "Invalid cloud: $cloud"
        exit 1
    fi

    # Trigger cache refresh if enabled
    trigger_cache_refresh "$cloud" || true

    log_success "========================================"
    log_success "Snapshot process completed successfully"
    log_success "Snapshot: $snapshot_name"
    log_success "========================================"

    exit 0
}

# Run main function
main "$@"

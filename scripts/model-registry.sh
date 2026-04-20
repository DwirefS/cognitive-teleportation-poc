#!/bin/bash
set -euo pipefail

###############################################################################
# Model Registry
#
# A simple model registry that tracks which adapters exist, which snapshots
# they're associated with, and their status. Stores metadata in a JSON file
# on the shared volume.
#
# Usage:
#   ./model-registry.sh register --adapter "nexus-dynamics-v1" \
#       --snapshot "nemotron-30b_v1.0_legal_20260411" --cloud aws --status active
#   ./model-registry.sh list
#   ./model-registry.sh promote --adapter "nexus-dynamics-v1"
#   ./model-registry.sh rollback --to "nexus-dynamics-v0.9"
#   ./model-registry.sh history --adapter "nexus-dynamics"
#   ./model-registry.sh status --adapter "nexus-dynamics-v1"
#
# Environment variables:
#   REGISTRY_PATH - Path to store registry JSON (default: /mnt/model_weights/.model-registry.json)
###############################################################################

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Configuration defaults
REGISTRY_PATH="${REGISTRY_PATH:-.model-registry.json}"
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
# Helper Functions
###############################################################################

show_help() {
    cat << 'EOF'
Usage: ./model-registry.sh <command> [options]

ADAPTER REGISTRATION:
  register --adapter <name> --snapshot <snap> --cloud <aws|azure> \
           --status <active|staging|deprecated> [--description <desc>]
      Register a new adapter version in the registry

LIST & STATUS:
  list [--json]
      Show all registered adapters with their status

  status --adapter <name> [--json]
      Show detailed status of a specific adapter

  history --adapter <name> [--json]
      Show version history for an adapter

LIFECYCLE MANAGEMENT:
  promote --adapter <name> [--dry-run]
      Mark adapter as production (requires currently in staging)

  deprecate --adapter <name> [--dry-run]
      Mark adapter as deprecated

  rollback --to <adapter-name> [--dry-run]
      Promote a previous version and demote current production

  delete --adapter <name> [--dry-run]
      Remove adapter from registry (careful!)

GENERAL OPTIONS:
  --json              Output in JSON format
  --dry-run           Show what would be done without executing
  --help              Show this help message

EXAMPLES:
  ./model-registry.sh register --adapter "nexus-dynamics-v1" \
      --snapshot "nemotron-30b_v1.0_legal_20260411" --cloud aws --status active

  ./model-registry.sh list --json

  ./model-registry.sh promote --adapter "nexus-dynamics-v1"

  ./model-registry.sh history --adapter "nexus-dynamics"

  ./model-registry.sh rollback --to "nexus-dynamics-v0.9"

EOF
}

###############################################################################
# Registry File Management
###############################################################################

ensure_registry_file() {
    if [ ! -f "$REGISTRY_PATH" ]; then
        log_info "Initializing new registry file: $REGISTRY_PATH"

        local initial_registry=$(cat << 'JSON'
{
  "version": "1.0",
  "created": "TIMESTAMP",
  "last_updated": "TIMESTAMP",
  "adapters": {}
}
JSON
)

        initial_registry="${initial_registry//TIMESTAMP/$(date -u +'%Y-%m-%dT%H:%M:%SZ')}"

        echo "$initial_registry" > "$REGISTRY_PATH"
        log_success "Registry file created"
    fi
}

read_registry() {
    ensure_registry_file

    if [ ! -r "$REGISTRY_PATH" ]; then
        log_error "Cannot read registry file: $REGISTRY_PATH"
        return 1
    fi

    cat "$REGISTRY_PATH"
}

write_registry() {
    local registry_data=$1

    if [ ! -w "$(dirname "$REGISTRY_PATH")" ]; then
        log_error "Cannot write to registry directory: $(dirname "$REGISTRY_PATH")"
        return 1
    fi

    echo "$registry_data" | jq '.' > "$REGISTRY_PATH" || {
        log_error "Failed to write registry file"
        return 1
    }

    log_success "Registry updated"
}

update_registry_timestamp() {
    local registry=$1
    local now=$(date -u +'%Y-%m-%dT%H:%M:%SZ')

    echo "$registry" | jq ".last_updated = \"$now\""
}

###############################################################################
# Adapter Registration and Management
###############################################################################

register_adapter() {
    local adapter=$1
    local snapshot=$2
    local cloud=$3
    local status=$4
    local description=${5:-}

    log_info "Registering adapter: $adapter"

    if [ "$status" != "active" ] && [ "$status" != "staging" ] && [ "$status" != "deprecated" ]; then
        log_error "Invalid status. Must be: active, staging, or deprecated"
        return 1
    fi

    local registry
    registry=$(read_registry) || return 1

    # Check if adapter already exists
    local existing=$(echo "$registry" | jq ".adapters[\"$adapter\"] // empty")

    if [ -n "$existing" ]; then
        log_warn "Adapter already registered: $adapter. Will update."
    fi

    local now=$(date -u +'%Y-%m-%dT%H:%M:%SZ')

    local adapter_entry=$(cat << JSON
{
  "name": "$adapter",
  "snapshot": "$snapshot",
  "cloud": "$cloud",
  "status": "$status",
  "description": "${description:-}",
  "created": "$now",
  "updated": "$now"
}
JSON
)

    # Add or update adapter in registry
    registry=$(echo "$registry" | jq ".adapters[\"$adapter\"] = $adapter_entry")
    registry=$(update_registry_timestamp "$registry")

    write_registry "$registry" || return 1

    log_success "Adapter registered: $adapter (status: $status, cloud: $cloud)"
}

list_adapters() {
    local registry
    registry=$(read_registry) || return 1

    if [ "$OUTPUT_FORMAT" = "json" ]; then
        echo "$registry" | jq '.adapters'
    else
        echo ""
        echo -e "${BLUE}Registered Adapters:${NC}"
        echo ""

        echo "$registry" | jq -r '.adapters | to_entries[] |
            "Name:        \(.key)\n" +
            "Status:      \(.value.status)\n" +
            "Cloud:       \(.value.cloud)\n" +
            "Snapshot:    \(.value.snapshot)\n" +
            "Created:     \(.value.created)\n" +
            "Updated:     \(.value.updated)\n"'

        echo ""
        local count=$(echo "$registry" | jq '.adapters | length')
        log_info "Total adapters: $count"
    fi
}

get_adapter_status() {
    local adapter=$1

    local registry
    registry=$(read_registry) || return 1

    local adapter_info=$(echo "$registry" | jq ".adapters[\"$adapter\"] // empty")

    if [ -z "$adapter_info" ]; then
        log_error "Adapter not found: $adapter"
        return 1
    fi

    if [ "$OUTPUT_FORMAT" = "json" ]; then
        echo "$adapter_info" | jq '.'
    else
        echo ""
        echo -e "${BLUE}Adapter Status: $adapter${NC}"
        echo ""
        echo "$adapter_info" | jq -r '
            "Name:        \(.name)\n" +
            "Status:      \(.status)\n" +
            "Cloud:       \(.cloud)\n" +
            "Snapshot:    \(.snapshot)\n" +
            "Description: \(.description)\n" +
            "Created:     \(.created)\n" +
            "Updated:     \(.updated)"'
        echo ""
    fi
}

get_adapter_history() {
    local adapter_base=$1

    local registry
    registry=$(read_registry) || return 1

    if [ "$OUTPUT_FORMAT" = "json" ]; then
        echo "$registry" | jq ".adapters | with_entries(select(.key | startswith(\"$adapter_base\")))"
    else
        echo ""
        echo -e "${BLUE}Version History: $adapter_base${NC}"
        echo ""

        echo "$registry" | jq -r ".adapters | to_entries[] | select(.key | startswith(\"$adapter_base\")) |
            \"Version:    \(.key)\n\" +
            \"Status:     \(.value.status)\n\" +
            \"Cloud:      \(.value.cloud)\n\" +
            \"Snapshot:   \(.value.snapshot)\n\" +
            \"Created:    \(.value.created)\n\""

        local count=$(echo "$registry" | jq "[.adapters | to_entries[] | select(.key | startswith(\"$adapter_base\"))] | length")
        echo ""
        log_info "Found $count versions"
    fi
}

###############################################################################
# Lifecycle Operations
###############################################################################

promote_adapter() {
    local adapter=$1
    local dry_run=${2:-false}

    log_info "Promoting adapter to production: $adapter"

    local registry
    registry=$(read_registry) || return 1

    local adapter_info=$(echo "$registry" | jq ".adapters[\"$adapter\"] // empty")

    if [ -z "$adapter_info" ]; then
        log_error "Adapter not found: $adapter"
        return 1
    fi

    local current_status=$(echo "$adapter_info" | jq -r '.status')

    if [ "$current_status" = "active" ]; then
        log_warn "Adapter is already active (production)"
        return 0
    fi

    if [ "$dry_run" = "true" ]; then
        log_warn "[DRY RUN] Would promote adapter: $adapter from $current_status to active"
        return 0
    fi

    local now=$(date -u +'%Y-%m-%dT%H:%M:%SZ')

    # Update status to active
    registry=$(echo "$registry" | jq ".adapters[\"$adapter\"].status = \"active\" | .adapters[\"$adapter\"].updated = \"$now\"")
    registry=$(update_registry_timestamp "$registry")

    write_registry "$registry" || return 1

    log_success "Adapter promoted to production: $adapter"
}

deprecate_adapter() {
    local adapter=$1
    local dry_run=${2:-false}

    log_info "Deprecating adapter: $adapter"

    local registry
    registry=$(read_registry) || return 1

    local adapter_info=$(echo "$registry" | jq ".adapters[\"$adapter\"] // empty")

    if [ -z "$adapter_info" ]; then
        log_error "Adapter not found: $adapter"
        return 1
    fi

    if [ "$dry_run" = "true" ]; then
        log_warn "[DRY RUN] Would deprecate adapter: $adapter"
        return 0
    fi

    local now=$(date -u +'%Y-%m-%dT%H:%M:%SZ')

    # Update status to deprecated
    registry=$(echo "$registry" | jq ".adapters[\"$adapter\"].status = \"deprecated\" | .adapters[\"$adapter\"].updated = \"$now\"")
    registry=$(update_registry_timestamp "$registry")

    write_registry "$registry" || return 1

    log_success "Adapter deprecated: $adapter"
}

rollback_adapter() {
    local target_adapter=$1
    local dry_run=${2:-false}

    log_info "Rolling back to adapter: $target_adapter"

    local registry
    registry=$(read_registry) || return 1

    local target_info=$(echo "$registry" | jq ".adapters[\"$target_adapter\"] // empty")

    if [ -z "$target_info" ]; then
        log_error "Target adapter not found: $target_adapter"
        return 1
    fi

    # Find currently active adapter
    local current_active=$(echo "$registry" | jq -r '.adapters | to_entries[] | select(.value.status == "active") | .key' | head -1)

    if [ -z "$current_active" ]; then
        log_warn "No currently active adapter found"
    fi

    if [ "$dry_run" = "true" ]; then
        log_warn "[DRY RUN] Would rollback:"
        log_warn "[DRY RUN]   Demote: $current_active (active -> staging)"
        log_warn "[DRY RUN]   Promote: $target_adapter (staging -> active)"
        return 0
    fi

    local now=$(date -u +'%Y-%m-%dT%H:%M:%SZ')

    # Demote current active to staging
    if [ -n "$current_active" ]; then
        registry=$(echo "$registry" | jq ".adapters[\"$current_active\"].status = \"staging\" | .adapters[\"$current_active\"].updated = \"$now\"")
    fi

    # Promote target to active
    registry=$(echo "$registry" | jq ".adapters[\"$target_adapter\"].status = \"active\" | .adapters[\"$target_adapter\"].updated = \"$now\"")
    registry=$(update_registry_timestamp "$registry")

    write_registry "$registry" || return 1

    log_success "Rollback completed:"
    if [ -n "$current_active" ]; then
        log_success "  Demoted: $current_active (now staging)"
    fi
    log_success "  Promoted: $target_adapter (now active)"
}

delete_adapter() {
    local adapter=$1
    local dry_run=${2:-false}

    log_warn "Deleting adapter: $adapter"

    local registry
    registry=$(read_registry) || return 1

    local adapter_info=$(echo "$registry" | jq ".adapters[\"$adapter\"] // empty")

    if [ -z "$adapter_info" ]; then
        log_error "Adapter not found: $adapter"
        return 1
    fi

    if [ "$dry_run" = "true" ]; then
        log_warn "[DRY RUN] Would delete adapter: $adapter"
        return 0
    fi

    log_warn "WARNING: This action cannot be undone!"
    read -p "Type adapter name to confirm deletion: " confirm
    if [ "$confirm" != "$adapter" ]; then
        log_info "Deletion cancelled"
        return 0
    fi

    registry=$(echo "$registry" | jq "del(.adapters[\"$adapter\"])")
    registry=$(update_registry_timestamp "$registry")

    write_registry "$registry" || return 1

    log_success "Adapter deleted: $adapter"
}

###############################################################################
# Main Function
###############################################################################

main() {
    if [ $# -eq 0 ]; then
        show_help
        exit 0
    fi

    local command=$1
    shift || true

    case "$command" in
        register)
            local adapter=""
            local snapshot=""
            local cloud=""
            local status=""
            local description=""

            while [ $# -gt 0 ]; do
                case $1 in
                    --adapter) adapter="$2"; shift 2 ;;
                    --snapshot) snapshot="$2"; shift 2 ;;
                    --cloud) cloud="$2"; shift 2 ;;
                    --status) status="$2"; shift 2 ;;
                    --description) description="$2"; shift 2 ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            if [ -z "$adapter" ] || [ -z "$snapshot" ] || [ -z "$cloud" ] || [ -z "$status" ]; then
                log_error "Missing required options: --adapter, --snapshot, --cloud, --status"
                exit 1
            fi

            register_adapter "$adapter" "$snapshot" "$cloud" "$status" "$description"
            ;;

        list)
            while [ $# -gt 0 ]; do
                case $1 in
                    --json) OUTPUT_FORMAT=json; shift ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            list_adapters
            ;;

        status)
            local adapter=""

            while [ $# -gt 0 ]; do
                case $1 in
                    --adapter) adapter="$2"; shift 2 ;;
                    --json) OUTPUT_FORMAT=json; shift ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            if [ -z "$adapter" ]; then
                log_error "Missing required option: --adapter"
                exit 1
            fi

            get_adapter_status "$adapter"
            ;;

        history)
            local adapter=""

            while [ $# -gt 0 ]; do
                case $1 in
                    --adapter) adapter="$2"; shift 2 ;;
                    --json) OUTPUT_FORMAT=json; shift ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            if [ -z "$adapter" ]; then
                log_error "Missing required option: --adapter"
                exit 1
            fi

            get_adapter_history "$adapter"
            ;;

        promote)
            local adapter=""
            local dry_run=false

            while [ $# -gt 0 ]; do
                case $1 in
                    --adapter) adapter="$2"; shift 2 ;;
                    --dry-run) dry_run=true; shift ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            if [ -z "$adapter" ]; then
                log_error "Missing required option: --adapter"
                exit 1
            fi

            promote_adapter "$adapter" "$dry_run"
            ;;

        deprecate)
            local adapter=""
            local dry_run=false

            while [ $# -gt 0 ]; do
                case $1 in
                    --adapter) adapter="$2"; shift 2 ;;
                    --dry-run) dry_run=true; shift ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            if [ -z "$adapter" ]; then
                log_error "Missing required option: --adapter"
                exit 1
            fi

            deprecate_adapter "$adapter" "$dry_run"
            ;;

        rollback)
            local to_adapter=""
            local dry_run=false

            while [ $# -gt 0 ]; do
                case $1 in
                    --to) to_adapter="$2"; shift 2 ;;
                    --dry-run) dry_run=true; shift ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            if [ -z "$to_adapter" ]; then
                log_error "Missing required option: --to"
                exit 1
            fi

            rollback_adapter "$to_adapter" "$dry_run"
            ;;

        delete)
            local adapter=""
            local dry_run=false

            while [ $# -gt 0 ]; do
                case $1 in
                    --adapter) adapter="$2"; shift 2 ;;
                    --dry-run) dry_run=true; shift ;;
                    *) log_error "Unknown option: $1"; exit 1 ;;
                esac
            done

            if [ -z "$adapter" ]; then
                log_error "Missing required option: --adapter"
                exit 1
            fi

            delete_adapter "$adapter" "$dry_run"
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

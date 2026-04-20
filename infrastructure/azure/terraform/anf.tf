# Azure NetApp Files (ANF) Configuration
# Provides high-performance NFS storage for shared model weights and datasets
# Implements a multi-tier storage architecture with regular volumes and cache volumes (preview)

# Azure NetApp Account - root container for all ANF resources
resource "azurerm_netapp_account" "main" {
  name                = "${var.project_name}anfacct${var.environment}"  # ANF account names must be 3-64 alphanumeric chars
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.common_tags

  depends_on = [azurerm_resource_group.main]
}

# Capacity Pool - container for volumes with dedicated throughput
# Ultra tier provides highest performance for latency-sensitive model serving
resource "azurerm_netapp_pool" "capacity_pool" {
  name                = "${var.project_name}-cp-${var.environment}"
  account_name        = azurerm_netapp_account.main.name
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  service_level       = "Ultra"                              # Options: Standard, Premium, Ultra
  size_in_tb          = var.anf_capacity_pool_size_tb       # Size in TiB - required in capacity pool

  tags = local.common_tags

  depends_on = [azurerm_netapp_account.main]
}

# Standard Volume for Model Weights
# Primary NFS storage for large model files and datasets
resource "azurerm_netapp_volume" "model_weights" {
  name                       = "${var.project_name}-mw-vol-${var.environment}"
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  account_name               = azurerm_netapp_account.main.name
  pool_name                  = azurerm_netapp_pool.capacity_pool.name
  volume_path                = var.anf_volume_path
  service_level              = "Ultra"
  subnet_id                  = azurerm_subnet.anf.id
  storage_quota_in_gb        = var.anf_volume_size_gb
  protocols                  = ["NFSv4.1"]
  security_style             = "unix"                        # POSIX permissions model
  export_policy_rule {
    rule_index          = 1
    allowed_clients     = "${var.aks_subnet_cidr},${var.aws_cidr}"  # Allow both AKS and AWS
    cifs_enabled        = false
    nfsv3_enabled       = false
    nfsv41_enabled      = true
    unix_read_only      = false
    unix_read_write     = true
  }

  # Associate snapshot policy for Git for Cognition model versioning
  data_protection_snapshot_policy {
    snapshot_policy_id = azurerm_netapp_snapshot_policy.model_versioning.id
  }

  tags = local.common_tags

  depends_on = [
    azurerm_netapp_pool.capacity_pool,
    azurerm_subnet.anf,
    azurerm_netapp_snapshot_policy.model_versioning
  ]
}

# Null resource for ANF Cache Volume Setup
# IMPORTANT: ANF Cache Volumes are a preview feature not fully supported in Terraform yet
# This null_resource executes Azure CLI commands to create and manage cache volumes
# Cache volumes provide high-speed local caching of cloud data for improved performance
#
# Prerequisites before running:
# 1. Azure CLI must be installed (az command available)
# 2. Authenticated to Azure subscription (az login)
# 3. Required permissions: Network Contributor, NetApp Contributor roles
#
# The cache volume setup should be customized based on:
# - External origin URL (source of data to be cached)
# - Cache size in GiB (typically 1-10% of origin size for model weights)
# - Update frequency (how often origin data is refreshed)
#
# This can be uncommented and configured once ANF cache volume Terraform support is available
# For now, execute cache volume creation manually:
# az netappfiles volume-groups create \
#   --resource-group <rg-name> \
#   --account-name <account-name> \
#   --pool-name <pool-name> \
#   --volume-list @volume-config.json

resource "null_resource" "anf_cache_volume_setup" {
  # This resource is intentionally empty and serves as a placeholder for cache volume configuration
  # Cache volumes in ANF provide transparent caching of data from external sources (e.g., S3, on-prem NAS)
  # They're useful for scenarios where model weights are stored in AWS S3 but need low-latency access in Azure
  #
  # Uncomment the following section when ready to deploy cache volumes:

  # provisioner "local-exec" {
  #   command = <<-EOT
  #     # Create ANF cache volume configuration
  #     # This assumes:
  #     # - Regular model_weights volume created above
  #     # - External origin configured (e.g., AWS S3, Azure Blob Storage)
  #     # - Sufficient capacity pool space for both volumes
  #
  #     # Example: Create cache volume with 100 GiB size
  #     # External origin protocol: "s3" (for AWS S3), "https" (for HTTP/HTTPS sources)
  #     #
  #     # az netappfiles volume-groups create \
  #     #   --resource-group ${azurerm_resource_group.main.name} \
  #     #   --account-name ${azurerm_netapp_account.main.name} \
  #     #   --pool-name ${azurerm_netapp_pool.capacity_pool.name} \
  #     #   --group-name "${var.project_name}-cache-group" \
  #     #   --volumes @- <<EOF
  #     # [
  #     #   {
  #     #     "name": "${var.project_name}-cache-vol",
  #     #     "volumePath": "/model-weights-cache",
  #     #     "size": 100,
  #     #     "subnetId": "${azurerm_subnet.anf.id}",
  #     #     "cacheSize": 100,
  #     #     "externalOrigin": {
  #     #       "origin": "s3://my-bucket/model-weights",
  #     #       "changeDetectionTimer": 300,
  #     #       "protocol": "s3"
  #     #     }
  #     #   }
  #     # ]
  #     # EOF
  #   EOT
  #   interpreter = ["bash", "-c"]
  # }

  triggers = {
    # Trigger recreation if key parameters change
    anf_account  = azurerm_netapp_account.main.id
    volume_path  = var.anf_volume_path
    capacity_tb  = var.anf_capacity_pool_size_tb
  }

  depends_on = [azurerm_netapp_volume.model_weights]
}

# Azure NetApp Files Snapshot Policy - Git for Cognition
# Automated snapshot scheduling for model weight version control
resource "azurerm_netapp_snapshot_policy" "model_versioning" {
  name                = "${var.project_name}-model-versioning-${var.environment}"
  resource_group_name = azurerm_resource_group.main.name
  account_name        = azurerm_netapp_account.main.name
  location            = azurerm_resource_group.main.location
  enabled             = true

  # Hourly snapshots - keep 6 (last 6 hours of data)
  hourly_schedule {
    snapshots_to_keep = 6
    minute            = 0
  }

  # Daily snapshots - keep 7 (last 7 days of data)
  daily_schedule {
    snapshots_to_keep = 7
    hour              = 0
    minute            = 0
  }

  # Weekly snapshots - keep 4 (last 4 weeks of data)
  weekly_schedule {
    snapshots_to_keep = 4
    days_of_week      = ["Sunday"]
    hour              = 0
    minute            = 0
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${var.project_name}-snapshot-policy"
    }
  )

  depends_on = [azurerm_netapp_account.main]
}

# Output file with ANF deployment details and cache volume setup instructions
resource "local_file" "anf_cache_setup_guide" {
  filename = "${path.module}/anf_cache_setup.sh"
  content  = <<-EOT
#!/bin/bash
# Azure NetApp Files Cache Volume Setup Guide
# This script provides commands to manually configure ANF cache volumes
# Cache volumes are in preview and require manual Azure CLI commands

set -e

# Configuration variables - customize as needed
RESOURCE_GROUP="${azurerm_resource_group.main.name}"
ACCOUNT_NAME="${azurerm_netapp_account.main.name}"
POOL_NAME="${azurerm_netapp_pool.capacity_pool.name}"
CACHE_VOLUME_NAME="${var.project_name}-cache-vol-${var.environment}"
CACHE_VOLUME_PATH="/model-weights-cache"
CACHE_SIZE_GB=100  # Adjust based on performance requirements
SUBNET_ID="${azurerm_subnet.anf.id}"

# External origin configuration - update with your data source
# For AWS S3: s3://bucket-name/prefix
# For HTTP/HTTPS: https://example.com/path
# For Azure Blob: https://account.blob.core.windows.net/container
EXTERNAL_ORIGIN="s3://my-model-weights-bucket/models"
ORIGIN_PROTOCOL="s3"  # Options: s3, https
CHANGE_DETECTION_TIMER=300  # Seconds between checking for changes at origin

echo "=== ANF Cache Volume Setup ==="
echo "This script creates an ANF cache volume for improved model weights access"
echo ""
echo "Prerequisites:"
echo "  - Azure CLI installed and configured"
echo "  - Authenticated to Azure subscription (az login)"
echo "  - Sufficient permissions (Network Contributor, NetApp Contributor)"
echo "  - Regular volume already created: ${var.project_name}-mw-vol-${var.environment}"
echo ""

# Verify prerequisites
echo "Checking prerequisites..."
if ! command -v az &> /dev/null; then
  echo "ERROR: Azure CLI not found. Please install: https://learn.microsoft.com/en-us/cli/azure/install-azure-cli"
  exit 1
fi

echo "Verifying Azure subscription access..."
if ! az account show &> /dev/null; then
  echo "ERROR: Not authenticated to Azure. Run: az login"
  exit 1
fi

echo "Verifying NetApp account exists..."
if ! az netappfiles account show --resource-group "$RESOURCE_GROUP" --account-name "$ACCOUNT_NAME" &> /dev/null; then
  echo "ERROR: NetApp account not found: $ACCOUNT_NAME"
  exit 1
fi

echo ""
echo "=== Creating Cache Volume ==="
echo "Parameters:"
echo "  Resource Group: $RESOURCE_GROUP"
echo "  Account Name: $ACCOUNT_NAME"
echo "  Pool Name: $POOL_NAME"
echo "  Cache Volume Name: $CACHE_VOLUME_NAME"
echo "  Volume Path: $CACHE_VOLUME_PATH"
echo "  Cache Size: $CACHE_SIZE_GB GB"
echo "  External Origin: $EXTERNAL_ORIGIN"
echo "  Origin Protocol: $ORIGIN_PROTOCOL"
echo ""

# Create volume group configuration file
CONFIG_FILE="/tmp/cache-volume-config.json"
cat > "$CONFIG_FILE" <<EOF
[
  {
    "name": "$CACHE_VOLUME_NAME",
    "volumePath": "$CACHE_VOLUME_PATH",
    "size": $CACHE_SIZE_GB,
    "subnetId": "$SUBNET_ID",
    "cacheSize": $CACHE_SIZE_GB,
    "externalOrigin": {
      "origin": "$EXTERNAL_ORIGIN",
      "changeDetectionTimer": $CHANGE_DETECTION_TIMER,
      "protocol": "$ORIGIN_PROTOCOL"
    }
  }
]
EOF

echo "Configuration file created: $CONFIG_FILE"
echo ""
echo "Creating ANF cache volume..."
az netappfiles volume-groups create \
  --resource-group "$RESOURCE_GROUP" \
  --account-name "$ACCOUNT_NAME" \
  --pool-name "$POOL_NAME" \
  --group-name "${var.project_name}-cache-group-${var.environment}" \
  --volumes @"$CONFIG_FILE"

echo ""
echo "=== Cache Volume Creation Complete ==="
echo "Next steps:"
echo "  1. Verify cache volume creation:"
echo "     az netappfiles volume list --resource-group $RESOURCE_GROUP --account-name $ACCOUNT_NAME"
echo "  2. Mount cache volume in Kubernetes:"
echo "     kubectl apply -f anf-cache-pvc.yaml"
echo "  3. Monitor cache performance:"
echo "     az netappfiles volume show --resource-group $RESOURCE_GROUP --account-name $ACCOUNT_NAME --pool-name $POOL_NAME --volume-name $CACHE_VOLUME_NAME"
echo ""

# Cleanup
rm -f "$CONFIG_FILE"
  EOT

  depends_on = [null_resource.anf_cache_volume_setup]
}

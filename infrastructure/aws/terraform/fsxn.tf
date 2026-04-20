# FSx for NetApp ONTAP - Multi-AZ deployment
# Features:
# - 1TB SSD storage, 512 MB/s throughput
# - Storage VM with NFS enabled
# - Multi-AZ for high availability
# - Network security group allowing NFS, ONTAP intercluster, HTTPS, and ICMP

# Security group for FSx for NetApp ONTAP
resource "aws_security_group" "fsxn" {
  name        = "${local.project_name}-fsxn-sg"
  description = "Security group for FSx for NetApp ONTAP"
  vpc_id      = aws_vpc.main.id

  # NFS protocol (TCP and UDP)
  ingress {
    from_port   = 2049
    to_port     = 2049
    protocol    = "tcp"
    cidr_blocks = local.private_subnet_cidrs
    description = "Allow NFS TCP from EKS private subnets"
  }

  ingress {
    from_port   = 2049
    to_port     = 2049
    protocol    = "udp"
    cidr_blocks = local.private_subnet_cidrs
    description = "Allow NFS UDP from EKS private subnets"
  }

  # Allow traffic from EKS node security group
  ingress {
    from_port       = 2049
    to_port         = 2049
    protocol        = "tcp"
    security_groups = [aws_security_group.eks_nodes.id]
    description     = "Allow NFS from EKS nodes (TCP)"
  }

  ingress {
    from_port       = 2049
    to_port         = 2049
    protocol        = "udp"
    security_groups = [aws_security_group.eks_nodes.id]
    description     = "Allow NFS from EKS nodes (UDP)"
  }

  # ONTAP intercluster communication (for HA and replication)
  ingress {
    from_port   = 11104
    to_port     = 11104
    protocol    = "tcp"
    cidr_blocks = local.private_subnet_cidrs
    description = "Allow ONTAP intercluster TCP"
  }

  ingress {
    from_port   = 11105
    to_port     = 11105
    protocol    = "tcp"
    cidr_blocks = local.private_subnet_cidrs
    description = "Allow ONTAP intercluster TCP (alternate)"
  }

  # HTTPS for management interface
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = local.private_subnet_cidrs
    description = "Allow HTTPS for ONTAP management"
  }

  ingress {
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.eks_nodes.id]
    description     = "Allow HTTPS from EKS nodes for ONTAP management"
  }

  # ICMP for diagnostics
  ingress {
    from_port   = -1
    to_port     = -1
    protocol    = "icmp"
    cidr_blocks = local.private_subnet_cidrs
    description = "Allow ICMP for ping/diagnostics"
  }

  ingress {
    from_port       = -1
    to_port         = -1
    protocol        = "icmp"
    security_groups = [aws_security_group.eks_nodes.id]
    description     = "Allow ICMP from EKS nodes"
  }

  # Cross-cloud connectivity to Azure (PoC use case)
  ingress {
    from_port   = 2049
    to_port     = 2049
    protocol    = "tcp"
    cidr_blocks = [var.azure_cidr]
    description = "Allow NFS from Azure (cross-cloud)"
  }

  ingress {
    from_port   = 2049
    to_port     = 2049
    protocol    = "udp"
    cidr_blocks = [var.azure_cidr]
    description = "Allow NFS UDP from Azure (cross-cloud)"
  }

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.azure_cidr]
    description = "Allow HTTPS from Azure"
  }

  # Allow FSxN to communicate with management endpoints
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound traffic"
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-fsxn-sg"
    }
  )
}

# FSx for NetApp ONTAP Filesystem
# Multi-AZ deployment with automatic failover
resource "aws_fsx_ontap_file_system" "main" {
  deployment_type       = "MULTI_AZ_1"
  preferred_subnet_id   = aws_subnet.private[0].id
  secondary_subnet_ids  = [aws_subnet.private[1].id]
  security_group_ids    = [aws_security_group.fsxn.id]

  # Storage configuration
  storage_capacity = var.fsxn_storage_capacity_gb
  throughput_capacity = var.fsxn_throughput_capacity_mbps

  # ONTAP configuration
  fsx_admin_password = random_password.fsxn_admin.result

  # Enable automatic backups (daily, kept for 30 days)
  automatic_backup_retention_days = 30

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-fsxn"
    }
  )
}

# Generate random password for FSxN admin user
# In production, use AWS Secrets Manager
resource "random_password" "fsxn_admin" {
  length  = 32
  special = true
  override_special = "!@#$%^&*"

  lifecycle {
    ignore_changes = all
  }
}

# Store FSxN admin password in Secrets Manager for secure access
resource "aws_secretsmanager_secret" "fsxn_admin_password" {
  name_prefix             = "${local.project_name}-fsxn-admin-"
  description             = "FSx for NetApp ONTAP admin password"
  recovery_window_in_days = 7

  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "fsxn_admin_password" {
  secret_id     = aws_secretsmanager_secret.fsxn_admin_password.id
  secret_string = random_password.fsxn_admin.result
}

# Storage Virtual Machine (SVM) for NFS export
resource "aws_fsx_ontap_storage_virtual_machine" "main" {
  name                          = var.fsxn_svm_name
  file_system_id                = aws_fsx_ontap_file_system.main.id

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-fsxn-svm"
    }
  )
}

# NFS configuration for the SVM
resource "aws_fsx_ontap_svm_configuration" "nfs" {
  svm_id = aws_fsx_ontap_storage_virtual_machine.main.id

  # Enable NFS for the SVM
  nfs_enabled = true

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-fsxn-nfs"
    }
  )
}

# Volume in the SVM for Kubernetes persistent volumes
resource "aws_fsx_ontap_volume" "cognitive_data" {
  name               = var.fsxn_volume_name
  storage_virtual_machine_id = aws_fsx_ontap_storage_virtual_machine.main.id

  # Volume size in MiB (1GB = ~1024 MiB)
  size_in_mebibytes = 100 * 1024  # 100 GB initial size

  # Set volume type for performance
  storage_efficiency_enabled = true

  tiering_policy {
    name = "AUTO"  # Auto tiering for cost optimization
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-fsxn-volume"
    }
  )
}

# Export policy for NFS access to the volume
resource "aws_fsx_ontap_export_policy" "kubernetes" {
  svm_id = aws_fsx_ontap_storage_virtual_machine.main.id

  # NFS rules for Kubernetes access
  rules = [
    {
      clients = local.private_subnet_cidrs
      permissions = ["rw"]
      rule_index = 1
      unix_read_only = false
      unix_read_write = true
      cifs_read_only = false
      cifs_read_write = false
    },
    {
      clients = [var.azure_cidr]
      permissions = ["ro"]  # Read-only for cross-cloud access
      rule_index = 2
      unix_read_only = true
      unix_read_write = false
      cifs_read_only = false
      cifs_read_write = false
    }
  ]

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-fsxn-export-policy"
    }
  )
}

# CloudWatch metrics for FSxN monitoring
resource "aws_cloudwatch_metric_alarm" "fsxn_throughput_exceeded" {
  alarm_name          = "${local.project_name}-fsxn-throughput-exceeded"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = "2"
  metric_name         = "DataWriteBytes"
  namespace           = "AWS/FSx"
  period              = "300"
  statistic           = "Average"
  threshold           = var.fsxn_throughput_capacity_mbps * 1024 * 1024 * 0.8  # Alert at 80% capacity
  alarm_description   = "Alert when FSxN throughput exceeds 80% of capacity"
  treat_missing_data  = "notBreaching"

  dimensions = {
    FileSystemId = aws_fsx_ontap_file_system.main.id
  }

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "fsxn_storage_capacity_exceeded" {
  alarm_name          = "${local.project_name}-fsxn-storage-exceeded"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = "2"
  metric_name         = "UsedStorageCapacity"
  namespace           = "AWS/FSx"
  period              = "3600"
  statistic           = "Average"
  threshold           = var.fsxn_storage_capacity_gb * 1024 * 1024 * 1024 * 0.85  # Alert at 85% capacity
  alarm_description   = "Alert when FSxN storage exceeds 85% of capacity"
  treat_missing_data  = "notBreaching"

  dimensions = {
    FileSystemId = aws_fsx_ontap_file_system.main.id
  }

  tags = local.common_tags
}

# ONTAP Snapshot Policy - Git for Cognition (Model Weight Version Control)
# Creates hourly, daily, and weekly snapshots for version control
# Since AWS provider doesn't have native FSxN ONTAP snapshot policy resource,
# use ONTAP REST API via curl to create the policy
resource "null_resource" "ontap_snapshot_policy" {
  depends_on = [
    aws_fsx_ontap_file_system.main,
    aws_fsx_ontap_storage_virtual_machine.main
  ]

  provisioner "local-exec" {
    command = <<-EOT
      #!/bin/bash
      set -e

      MGMT_IP="${aws_fsx_ontap_file_system.main.management_ip_address}"
      SVM_ID="${aws_fsx_ontap_storage_virtual_machine.main.id}"

      # Wait for ONTAP to be ready
      for i in {1..30}; do
        if curl -s --insecure -u admin:${random_password.fsxn_admin.result} \
          https://$MGMT_IP/api/cluster/jobs > /dev/null 2>&1; then
          echo "ONTAP management interface is ready"
          break
        fi
        echo "Waiting for ONTAP management interface... ($i/30)"
        sleep 10
      done

      # Create snapshot policy via ONTAP REST API
      curl --insecure -X POST https://$MGMT_IP/api/storage/snapshot-policies \
        -H "Content-Type: application/json" \
        -u admin:${random_password.fsxn_admin.result} \
        -d '{
          "name": "model-versioning",
          "comment": "Git for Cognition - Model weight version control policy",
          "schedules": [
            {
              "name": "hourly",
              "count": 6
            },
            {
              "name": "daily",
              "count": 7
            },
            {
              "name": "weekly",
              "count": 4
            }
          ]
        }' \
        --fail -s || echo "Warning: Snapshot policy may already exist or failed to create"
    EOT
  }

  triggers = {
    policy_name = "model-versioning"
    fsxn_id = aws_fsx_ontap_file_system.main.id
  }
}

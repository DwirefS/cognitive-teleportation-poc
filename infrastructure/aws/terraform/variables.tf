variable "aws_region" {
  description = "AWS region for infrastructure deployment"
  type        = string
  default     = "us-west-2"
}

variable "vpc_cidr" {
  description = "CIDR block for VPC (10.0.0.0/16 for cognitive-teleportation-poc)"
  type        = string
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "VPC CIDR must be a valid IPv4 CIDR block."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes version for EKS cluster"
  type        = string
  default     = "1.29"

  validation {
    condition     = can(regex("^1\\.(2[7-9]|[3-9][0-9])$", var.kubernetes_version))
    error_message = "Kubernetes version must be 1.27 or later."
  }
}

variable "system_node_group_instance_type" {
  description = "EC2 instance type for EKS system node group"
  type        = string
  default     = "m5.xlarge"
}

variable "system_node_group_desired_size" {
  description = "Desired number of nodes in system node group"
  type        = number
  default     = 2

  validation {
    condition     = var.system_node_group_desired_size >= 2
    error_message = "System node group must have at least 2 nodes for high availability."
  }
}

variable "gpu_node_group_instance_type" {
  description = "EC2 instance type for GPU node group (p4d.24xlarge for NVIDIA GPUs)"
  type        = string
  default     = "p4d.24xlarge"
}

variable "gpu_node_group_min_size" {
  description = "Minimum number of nodes in GPU node group"
  type        = number
  default     = 0

  validation {
    condition     = var.gpu_node_group_min_size >= 0
    error_message = "GPU node group minimum size must be 0 or greater."
  }
}

variable "gpu_node_group_max_size" {
  description = "Maximum number of nodes in GPU node group"
  type        = number
  default     = 2

  validation {
    condition     = var.gpu_node_group_max_size > var.gpu_node_group_min_size
    error_message = "GPU node group maximum size must be greater than minimum size."
  }
}

variable "gpu_node_group_desired_size" {
  description = "Desired number of nodes in GPU node group (default 1)"
  type        = number
  default     = 1

  validation {
    condition     = var.gpu_node_group_desired_size >= 0
    error_message = "GPU node group desired size must be 0 or greater."
  }
}

variable "fsxn_storage_capacity_gb" {
  description = "FSx for NetApp ONTAP storage capacity in GB (default 1000 = 1TB)"
  type        = number
  default     = 1000

  validation {
    condition     = var.fsxn_storage_capacity_gb >= 1024 && var.fsxn_storage_capacity_gb <= 196608
    error_message = "FSxN storage capacity must be between 1024 GB (1TB) and 196608 GB (192TB)."
  }
}

variable "fsxn_throughput_capacity_mbps" {
  description = "FSx for NetApp ONTAP throughput capacity in MB/s (default 512)"
  type        = number
  default     = 512

  validation {
    condition     = contains([128, 256, 512, 1024, 2048, 4096], var.fsxn_throughput_capacity_mbps)
    error_message = "FSxN throughput capacity must be one of: 128, 256, 512, 1024, 2048, or 4096 MB/s."
  }
}

variable "fsxn_svm_name" {
  description = "Storage VM (SVM) name for FSx for NetApp ONTAP"
  type        = string
  default     = "cognitive-svm"

  validation {
    condition     = length(var.fsxn_svm_name) >= 1 && length(var.fsxn_svm_name) <= 47
    error_message = "SVM name must be between 1 and 47 characters."
  }
}

variable "fsxn_volume_name" {
  description = "Volume name for FSx for NetApp ONTAP SVM"
  type        = string
  default     = "cognitive-volume"

  validation {
    condition     = length(var.fsxn_volume_name) >= 1 && length(var.fsxn_volume_name) <= 64
    error_message = "Volume name must be between 1 and 64 characters."
  }
}

variable "azure_cidr" {
  description = "Azure CIDR block for cross-cloud VPN connectivity (default 10.1.0.0/16)"
  type        = string
  default     = "10.1.0.0/16"

  validation {
    condition     = can(cidrhost(var.azure_cidr, 0))
    error_message = "Azure CIDR must be a valid IPv4 CIDR block."
  }
}

variable "vpn_bgp_asn" {
  description = "BGP ASN for VPN gateway (custom gateway ASN, AWS uses 64512-65535 for custom)"
  type        = number
  default     = 65000

  validation {
    condition     = var.vpn_bgp_asn >= 64512 && var.vpn_bgp_asn <= 65535
    error_message = "BGP ASN must be in the range 64512-65535 for private use."
  }
}

variable "enable_nat_gateway_multi_az" {
  description = "Enable NAT Gateway in each AZ for high availability (default true)"
  type        = bool
  default     = true
}

variable "enable_vpn_gateway" {
  description = "Enable VPN Gateway for cross-cloud connectivity (default true)"
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "Enable VPC Flow Logs for network monitoring (default true)"
  type        = bool
  default     = true
}

variable "flow_logs_retention_days" {
  description = "CloudWatch Logs retention period for VPC Flow Logs in days"
  type        = number
  default     = 30

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1827, 3653], var.flow_logs_retention_days)
    error_message = "Flow logs retention must be a valid CloudWatch Logs retention period."
  }
}

variable "environment_tags" {
  description = "Additional tags to apply to all resources"
  type        = map(string)
  default = {
    team        = "infrastructure"
    cost_center = "research-and-development"
  }
}

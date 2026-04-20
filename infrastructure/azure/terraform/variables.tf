variable "project_name" {
  type        = string
  description = "The name of the project"
  default     = "cognitive-teleportation-poc"
}

variable "environment" {
  type        = string
  description = "Environment name (e.g., dev, staging, prod)"
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be dev, staging, or prod."
  }
}

variable "azure_region" {
  type        = string
  description = "Azure region for resource deployment"
  default     = "eastus2"
}

# Virtual Network Configuration
variable "vnet_cidr" {
  type        = string
  description = "CIDR block for the Virtual Network"
  default     = "10.1.0.0/16"
}

variable "aks_subnet_cidr" {
  type        = string
  description = "CIDR block for the AKS subnet"
  default     = "10.1.1.0/24"
}

variable "anf_subnet_cidr" {
  type        = string
  description = "CIDR block for the Azure NetApp Files delegated subnet"
  default     = "10.1.2.0/26"
}

variable "gateway_subnet_cidr" {
  type        = string
  description = "CIDR block for the VPN/ExpressRoute gateway subnet"
  default     = "10.1.255.0/27"
}

# AWS Cross-cloud Connectivity
variable "aws_cidr" {
  type        = string
  description = "CIDR block for AWS VPC (for NSG rules and cross-cloud connectivity)"
  default     = "10.0.0.0/16"
}

# AKS Configuration
variable "kubernetes_version" {
  type        = string
  description = "Kubernetes version for AKS cluster"
  default     = "1.29"
}

variable "aks_system_pool_vm_size" {
  type        = string
  description = "VM size for AKS system node pool"
  default     = "Standard_D4s_v5"
}

variable "aks_system_pool_node_count" {
  type        = number
  description = "Number of nodes in the system node pool"
  default     = 2

  validation {
    condition     = var.aks_system_pool_node_count >= 2
    error_message = "System node pool must have at least 2 nodes for high availability."
  }
}

variable "aks_gpu_pool_vm_size" {
  type        = string
  description = "VM size for AKS GPU node pool"
  default     = "Standard_ND96asr_v4"
}

variable "aks_gpu_pool_min_count" {
  type        = number
  description = "Minimum number of nodes in the GPU node pool"
  default     = 0

  validation {
    condition     = var.aks_gpu_pool_min_count >= 0 && var.aks_gpu_pool_min_count <= 10
    error_message = "GPU node pool min count must be between 0 and 10."
  }
}

variable "aks_gpu_pool_max_count" {
  type        = number
  description = "Maximum number of nodes in the GPU node pool"
  default     = 2

  validation {
    condition     = var.aks_gpu_pool_max_count >= 1 && var.aks_gpu_pool_max_count <= 10
    error_message = "GPU node pool max count must be between 1 and 10."
  }
}

variable "aks_gpu_pool_desired_count" {
  type        = number
  description = "Desired number of nodes in the GPU node pool (when autoscaling disabled)"
  default     = 1

  validation {
    condition     = var.aks_gpu_pool_desired_count >= 0 && var.aks_gpu_pool_desired_count <= 10
    error_message = "GPU node pool desired count must be between 0 and 10."
  }
}

# Azure NetApp Files Configuration
variable "anf_capacity_pool_size_tb" {
  type        = number
  description = "Size of the ANF capacity pool in TiB"
  default     = 4

  validation {
    condition     = var.anf_capacity_pool_size_tb >= 4 && var.anf_capacity_pool_size_tb <= 500
    error_message = "ANF capacity pool size must be between 4 and 500 TiB."
  }
}

variable "anf_volume_size_gb" {
  type        = number
  description = "Size of the ANF volume for model weights in GiB"
  default     = 500

  validation {
    condition     = var.anf_volume_size_gb >= 100 && var.anf_volume_size_gb <= 102400
    error_message = "ANF volume size must be between 100 and 102400 GiB."
  }
}

variable "anf_volume_path" {
  type        = string
  description = "Export path for the ANF volume"
  default     = "/model-weights"
}

# VPN Gateway Configuration
variable "vpn_gateway_sku" {
  type        = string
  description = "SKU for the VPN Gateway"
  default     = "VpnGw2"

  validation {
    condition     = contains(["VpnGw1", "VpnGw2", "VpnGw3", "VpnGw4", "VpnGw5", "VpnGw1AZ", "VpnGw2AZ", "VpnGw3AZ", "VpnGw4AZ", "VpnGw5AZ"], var.vpn_gateway_sku)
    error_message = "VPN Gateway SKU must be a valid Azure VPN Gateway SKU."
  }
}

variable "enable_vpn_gateway" {
  type        = bool
  description = "Whether to deploy VPN Gateway for cross-cloud connectivity"
  default     = true
}

# Tagging
variable "additional_tags" {
  type        = map(string)
  description = "Additional tags to apply to all resources"
  default     = {}
}

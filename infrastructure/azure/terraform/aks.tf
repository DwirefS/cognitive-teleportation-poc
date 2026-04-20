# Azure Kubernetes Service (AKS) Configuration
# Implements a production-grade Kubernetes cluster with GPU support and workload identity

# User-Assigned Managed Identity for AKS workload identity
# This enables secure pod authentication to Azure services without managing secrets
resource "azurerm_user_assigned_identity" "aks" {
  name                = "${var.project_name}-aks-identity-${var.environment}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  tags                = local.common_tags

  depends_on = [azurerm_resource_group.main]
}

# Azure Kubernetes Service (AKS) Cluster
# Production-ready configuration with Azure CNI networking
resource "azurerm_kubernetes_cluster" "main" {
  name                = "${var.project_name}-aks-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  dns_prefix          = "${var.project_name}-${var.environment}"
  kubernetes_version  = var.kubernetes_version

  # Enable workload identity and OIDC for secure pod authentication
  workload_identity_enabled = true
  oidc_issuer_enabled       = true

  # Network configuration using Azure CNI for optimal performance and compatibility
  network_profile {
    network_plugin    = "azure"
    network_policy    = "azure"
    service_cidr      = "172.16.0.0/16"     # Internal service IP range
    dns_service_ip    = "172.16.0.10"       # DNS service IP
    docker_bridge_cidr = "172.17.0.1/16"    # Docker bridge network
    outbound_type     = "loadBalancer"      # Use load balancer for outbound traffic

    # Azure Container Networking Interface (CNI) configuration
    # Uses Azure VNet directly for pod networking
  }

  # Default system node pool - runs critical cluster components
  default_node_pool {
    name            = "system"
    vm_size         = var.aks_system_pool_vm_size
    node_count      = var.aks_system_pool_node_count
    os_disk_size_gb = 128
    os_disk_type    = "Managed"
    vnet_subnet_id  = azurerm_subnet.aks.id

    # Enable auto-scaling for system pool (conservative limits for stability)
    enable_auto_scaling = true
    min_count           = var.aks_system_pool_node_count
    max_count           = var.aks_system_pool_node_count + 1

    # Taint system pool to ensure critical workloads run on stable infrastructure
    node_taints = ["CriticalAddonsOnly=true:NoSchedule"]

    # Node labels for workload scheduling
    node_labels = {
      workload = "system"
      tier     = "system"
    }

    tags = local.common_tags
  }

  # Identity configuration for workload identity
  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.aks.id]
  }

  # Workload identity configuration - enables OIDC-based pod authentication
  workload_identity_enabled = true

  # API server access configuration
  api_server_access_profile {
    # Authorized IP ranges for API server access (empty = all IPs allowed for dev environment)
    # In production, restrict this to specific IP ranges
    authorized_ip_ranges = []
  }

  # Enable Azure monitoring for cluster insights
  oms_agent {
    log_analytics_workspace_id = null # Can be configured later with Log Analytics workspace
  }

  # Addon configuration
  addon_profile {
    # HTTP application routing can be enabled for demo purposes
    # Not recommended for production - use Nginx Ingress Controller instead
    http_application_routing {
      enabled = false
    }
  }

  tags       = local.common_tags
  depends_on = [azurerm_subnet.aks, azurerm_user_assigned_identity.aks]
}

# Additional node pool for GPU workloads
# Uses Azure spot instances for cost optimization (optional)
resource "azurerm_kubernetes_cluster_node_pool" "gpu" {
  name                  = "gpu"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.main.id
  vm_size               = var.aks_gpu_pool_vm_size
  vnet_subnet_id        = azurerm_subnet.aks.id

  # Enable auto-scaling for efficient resource utilization
  enable_auto_scaling = true
  min_count           = var.aks_gpu_pool_min_count
  max_count           = var.aks_gpu_pool_max_count

  # OS disk configuration optimized for GPU workloads
  os_disk_size_gb = 200
  os_disk_type    = "Managed"

  # Priority configuration - use spot instances for cost savings (set to "Regular" for dedicated nodes)
  priority        = "Regular"
  eviction_policy = "Delete"

  # Taint to ensure GPU workloads are scheduled only on GPU nodes
  # This prevents non-GPU workloads from consuming expensive GPU resources
  node_taints = ["nvidia.com/gpu=present:NoSchedule"]

  # Node labels for GPU workload selection and monitoring
  node_labels = {
    workload = "gpu"
    gpu      = "true"
    tier     = "gpu"
  }

  # Zone configuration for high availability (comment out for non-HA deployment)
  # availability_zones = ["1", "2"]

  tags = local.common_tags

  depends_on = [azurerm_kubernetes_cluster.main]
}

# Kubernetes Provider for post-deployment configuration
# Note: Requires kubeconfig access and kubectl authentication
terraform {
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.25"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.12"
    }
  }
}

# Configure Kubernetes provider to use AKS cluster
provider "kubernetes" {
  host                   = azurerm_kubernetes_cluster.main.kube_config[0].host
  client_certificate     = base64decode(azurerm_kubernetes_cluster.main.kube_config[0].client_certificate)
  client_key             = base64decode(azurerm_kubernetes_cluster.main.kube_config[0].client_key)
  cluster_ca_certificate = base64decode(azurerm_kubernetes_cluster.main.kube_config[0].cluster_ca_certificate)
}

# Configure Helm provider for Kubernetes package management
provider "helm" {
  kubernetes {
    host                   = azurerm_kubernetes_cluster.main.kube_config[0].host
    client_certificate     = base64decode(azurerm_kubernetes_cluster.main.kube_config[0].client_certificate)
    client_key             = base64decode(azurerm_kubernetes_cluster.main.kube_config[0].client_key)
    cluster_ca_certificate = base64decode(azurerm_kubernetes_cluster.main.kube_config[0].cluster_ca_certificate)
  }
}

# NVIDIA GPU Operator Helm Chart
# Installs GPU device drivers and runtime without requiring custom OS images
# Note: AKS GPU node pools come pre-configured with necessary drivers, but GPU Operator
# provides additional CUDA toolkit, DCGM monitoring, and container runtime integration
resource "helm_release" "nvidia_gpu_operator" {
  name             = "nvidia-gpu-operator"
  repository       = "https://nvidia.github.io/gpu-operator"
  chart            = "gpu-operator"
  namespace        = "gpu-operator-system"
  create_namespace = true
  version          = "v23.9.2"

  # GPU Operator values configuration
  set {
    name  = "driver.enabled"
    value = "false"  # Disable driver installation - AKS provides pre-configured drivers
  }

  set {
    name  = "toolkit.enabled"
    value = "true"  # Enable NVIDIA container toolkit
  }

  set {
    name  = "devicePlugin.enabled"
    value = "true"  # Enable NVIDIA GPU device plugin
  }

  set {
    name  = "dcgm.enabled"
    value = "true"  # Enable DCGM for GPU monitoring
  }

  # Node selector to run GPU Operator only on GPU nodes
  set {
    name  = "nodeSelector.nvidia\\.com/gpu"
    value = "true"
  }

  # Toleration for GPU node taints
  set {
    name  = "tolerations[0].key"
    value = "nvidia.com/gpu"
  }
  set {
    name  = "tolerations[0].operator"
    value = "Equal"
  }
  set {
    name  = "tolerations[0].value"
    value = "present"
  }
  set {
    name  = "tolerations[0].effect"
    value = "NoSchedule"
  }

  depends_on = [azurerm_kubernetes_cluster_node_pool.gpu]
}

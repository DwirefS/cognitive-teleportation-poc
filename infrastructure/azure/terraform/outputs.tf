# Output Values for Cognitive Teleportation PoC Infrastructure
# These outputs provide critical information for connecting applications and monitoring

# Resource Group Outputs
output "resource_group_name" {
  description = "Name of the Azure Resource Group"
  value       = azurerm_resource_group.main.name
}

output "resource_group_id" {
  description = "ID of the Azure Resource Group"
  value       = azurerm_resource_group.main.id
}

output "resource_group_location" {
  description = "Location of the Azure Resource Group"
  value       = azurerm_resource_group.main.location
}

# Virtual Network Outputs
output "vnet_id" {
  description = "ID of the Virtual Network"
  value       = azurerm_virtual_network.main.id
}

output "vnet_name" {
  description = "Name of the Virtual Network"
  value       = azurerm_virtual_network.main.name
}

output "vnet_address_space" {
  description = "Address space of the Virtual Network"
  value       = azurerm_virtual_network.main.address_space
}

# Subnet Outputs
output "aks_subnet_id" {
  description = "ID of the AKS subnet"
  value       = azurerm_subnet.aks.id
}

output "aks_subnet_name" {
  description = "Name of the AKS subnet"
  value       = azurerm_subnet.aks.name
}

output "aks_subnet_cidr" {
  description = "CIDR block of the AKS subnet"
  value       = azurerm_subnet.aks.address_prefixes[0]
}

output "anf_subnet_id" {
  description = "ID of the Azure NetApp Files delegated subnet"
  value       = azurerm_subnet.anf.id
}

output "anf_subnet_name" {
  description = "Name of the Azure NetApp Files subnet"
  value       = azurerm_subnet.anf.name
}

output "anf_subnet_cidr" {
  description = "CIDR block of the ANF subnet"
  value       = azurerm_subnet.anf.address_prefixes[0]
}

output "gateway_subnet_id" {
  description = "ID of the Gateway subnet for VPN/ExpressRoute"
  value       = azurerm_subnet.gateway.id
}

output "gateway_subnet_name" {
  description = "Name of the Gateway subnet"
  value       = azurerm_subnet.gateway.name
}

output "gateway_subnet_cidr" {
  description = "CIDR block of the Gateway subnet"
  value       = azurerm_subnet.gateway.address_prefixes[0]
}

# AKS Cluster Outputs
output "aks_cluster_id" {
  description = "ID of the AKS cluster"
  value       = azurerm_kubernetes_cluster.main.id
}

output "aks_cluster_name" {
  description = "Name of the AKS cluster"
  value       = azurerm_kubernetes_cluster.main.name
}

output "aks_cluster_kubernetes_version" {
  description = "Kubernetes version of the AKS cluster"
  value       = azurerm_kubernetes_cluster.main.kubernetes_version
}

output "aks_cluster_fqdn" {
  description = "Fully qualified domain name of the AKS cluster"
  value       = azurerm_kubernetes_cluster.main.fqdn
}

output "aks_cluster_private_fqdn" {
  description = "Private fully qualified domain name of the AKS cluster"
  value       = azurerm_kubernetes_cluster.main.private_fqdn
}

output "aks_oidc_issuer_url" {
  description = "OIDC issuer URL for AKS workload identity"
  value       = azurerm_kubernetes_cluster.main.oidc_issuer_enabled ? azurerm_kubernetes_cluster.main.oidc_issuer_url[0] : null
}

output "aks_kubeconfig" {
  description = "Kubeconfig for AKS cluster access (sensitive - use with care)"
  value       = azurerm_kubernetes_cluster.main.kube_config_raw
  sensitive   = true
}

output "aks_kube_admin_config" {
  description = "Kube admin config for AKS cluster"
  value       = azurerm_kubernetes_cluster.main.kube_admin_config_raw
  sensitive   = true
}

output "aks_managed_identity_id" {
  description = "Client ID of the AKS managed identity"
  value       = azurerm_kubernetes_cluster.main.identity[0].principal_id
}

output "aks_managed_identity_principal_id" {
  description = "Principal ID (object ID) of the AKS managed identity"
  value       = azurerm_kubernetes_cluster.main.identity[0].principal_id
}

# AKS Node Pool Outputs
output "aks_system_node_pool_name" {
  description = "Name of the AKS system node pool"
  value       = azurerm_kubernetes_cluster.main.default_node_pool[0].name
}

output "aks_gpu_node_pool_id" {
  description = "ID of the AKS GPU node pool"
  value       = azurerm_kubernetes_cluster_node_pool.gpu.id
}

output "aks_gpu_node_pool_name" {
  description = "Name of the AKS GPU node pool"
  value       = azurerm_kubernetes_cluster_node_pool.gpu.name
}

# Azure NetApp Files Outputs
output "anf_account_id" {
  description = "ID of the Azure NetApp Files account"
  value       = azurerm_netapp_account.main.id
}

output "anf_account_name" {
  description = "Name of the Azure NetApp Files account"
  value       = azurerm_netapp_account.main.name
}

output "anf_capacity_pool_id" {
  description = "ID of the ANF capacity pool"
  value       = azurerm_netapp_pool.capacity_pool.id
}

output "anf_capacity_pool_name" {
  description = "Name of the ANF capacity pool"
  value       = azurerm_netapp_pool.capacity_pool.name
}

output "anf_capacity_pool_service_level" {
  description = "Service level of the ANF capacity pool"
  value       = azurerm_netapp_pool.capacity_pool.service_level
}

output "anf_capacity_pool_size_tb" {
  description = "Size of the ANF capacity pool in TiB"
  value       = azurerm_netapp_pool.capacity_pool.size_in_tb
}

output "anf_model_weights_volume_id" {
  description = "ID of the model weights volume"
  value       = azurerm_netapp_volume.model_weights.id
}

output "anf_model_weights_volume_name" {
  description = "Name of the model weights volume"
  value       = azurerm_netapp_volume.model_weights.name
}

output "anf_model_weights_mount_ip_addresses" {
  description = "Mount target IP addresses for the model weights volume"
  value       = azurerm_netapp_volume.model_weights.mount_ip_addresses
}

output "anf_model_weights_volume_path" {
  description = "Export path for the model weights volume"
  value       = azurerm_netapp_volume.model_weights.volume_path
}

output "anf_model_weights_nfs_mount_path" {
  description = "NFS mount path for the model weights volume (format: <ip>:<export-path>)"
  value       = "${azurerm_netapp_volume.model_weights.mount_ip_addresses[0]}:${azurerm_netapp_volume.model_weights.volume_path}"
}

output "anf_model_weights_storage_quota_gb" {
  description = "Storage quota of the model weights volume in GiB"
  value       = azurerm_netapp_volume.model_weights.storage_quota_in_gb
}

# VPN Gateway Outputs
output "vpn_gateway_id" {
  description = "ID of the VPN Gateway"
  value       = var.enable_vpn_gateway ? azurerm_vpn_gateway.main[0].id : null
}

output "vpn_gateway_name" {
  description = "Name of the VPN Gateway"
  value       = var.enable_vpn_gateway ? azurerm_vpn_gateway.main[0].name : null
}

output "vpn_gateway_public_ip" {
  description = "Public IP address of the VPN Gateway"
  value       = var.enable_vpn_gateway ? azurerm_public_ip.vpn[0].ip_address : null
}

output "vpn_gateway_bgp_asn" {
  description = "BGP ASN of the VPN Gateway"
  value       = var.enable_vpn_gateway ? azurerm_vpn_gateway.main[0].bgp_settings[0].asn : null
}

output "vpn_gateway_bgp_peering_address" {
  description = "BGP peering address of the VPN Gateway"
  value       = var.enable_vpn_gateway ? azurerm_vpn_gateway.main[0].bgp_settings[0].peering_address : null
}

output "vpn_aws_connection_id" {
  description = "ID of the AWS site-to-site VPN connection"
  value       = var.enable_vpn_gateway ? azurerm_vpn_gateway_connection.aws_s2s[0].id : null
}

output "vpn_aws_connection_name" {
  description = "Name of the AWS site-to-site VPN connection"
  value       = var.enable_vpn_gateway ? azurerm_vpn_gateway_connection.aws_s2s[0].name : null
}

# Summary Output for Quick Reference
output "deployment_summary" {
  description = "Summary of deployed infrastructure"
  value = {
    project              = var.project_name
    environment          = var.environment
    region               = var.azure_region
    aks_cluster          = azurerm_kubernetes_cluster.main.name
    aks_version          = azurerm_kubernetes_cluster.main.kubernetes_version
    anf_account          = azurerm_netapp_account.main.name
    model_weights_nfs    = "${azurerm_netapp_volume.model_weights.mount_ip_addresses[0]}:${azurerm_netapp_volume.model_weights.volume_path}"
    vpn_enabled          = var.enable_vpn_gateway
    vnet_cidr            = var.vnet_cidr
    tags                 = local.common_tags
  }
}

# Kubeconfig Export Command
output "kubeconfig_command" {
  description = "Command to configure kubectl for AKS cluster access"
  value       = "az aks get-credentials --resource-group ${azurerm_resource_group.main.name} --name ${azurerm_kubernetes_cluster.main.name}"
}

# ANF Cache Volume Setup Guide
output "anf_cache_setup_script" {
  description = "Path to ANF cache volume setup script"
  value       = local_file.anf_cache_setup_guide.filename
}

# Outputs for cognitive-teleportation-poc infrastructure
# Provides essential endpoints and identifiers for cluster integration and management

output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC"
  value       = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  description = "IDs of public subnets"
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "IDs of private subnets"
  value       = aws_subnet.private[*].id
}

output "nat_gateway_ips" {
  description = "Elastic IPs of NAT gateways"
  value       = aws_eip.nat[*].public_ip
}

# EKS Cluster Outputs
output "eks_cluster_id" {
  description = "EKS cluster name"
  value       = aws_eks_cluster.main.id
}

output "eks_cluster_endpoint" {
  description = "EKS cluster API endpoint"
  value       = aws_eks_cluster.main.endpoint
  sensitive   = false
}

output "eks_cluster_version" {
  description = "Kubernetes version running on EKS cluster"
  value       = aws_eks_cluster.main.version
}

output "eks_cluster_arn" {
  description = "ARN of the EKS cluster"
  value       = aws_eks_cluster.main.arn
}

output "eks_cluster_certificate_authority" {
  description = "Base64-encoded certificate authority data for EKS cluster"
  value       = aws_eks_cluster.main.certificate_authority[0].data
  sensitive   = true
}

output "eks_cluster_security_group_id" {
  description = "Security group ID of EKS cluster control plane"
  value       = aws_security_group.eks_cluster.id
}

output "eks_cluster_iam_role_arn" {
  description = "IAM role ARN for EKS cluster"
  value       = aws_iam_role.eks_cluster_role.arn
}

output "eks_oidc_provider_arn" {
  description = "ARN of the OIDC provider for IRSA (IAM Roles for Service Accounts)"
  value       = aws_iam_openid_connect_provider.eks_oidc.arn
}

output "eks_oidc_issuer_url" {
  description = "URL of the OIDC provider for service account authentication"
  value       = aws_eks_cluster.main.identity[0].oidc[0].issuer
}

# Node Group Outputs
output "system_node_group_id" {
  description = "System node group ID"
  value       = aws_eks_node_group.system.id
}

output "system_node_group_name" {
  description = "System node group name"
  value       = aws_eks_node_group.system.node_group_name
}

output "system_node_group_arn" {
  description = "ARN of system node group"
  value       = aws_eks_node_group.system.arn
}

output "gpu_node_group_id" {
  description = "GPU node group ID"
  value       = aws_eks_node_group.gpu.id
}

output "gpu_node_group_name" {
  description = "GPU node group name"
  value       = aws_eks_node_group.gpu.node_group_name
}

output "gpu_node_group_arn" {
  description = "ARN of GPU node group"
  value       = aws_eks_node_group.gpu.arn
}

output "eks_node_security_group_id" {
  description = "Security group ID for EKS worker nodes"
  value       = aws_security_group.eks_nodes.id
}

output "eks_node_iam_role_arn" {
  description = "IAM role ARN for EKS worker nodes"
  value       = aws_iam_role.eks_node_role.arn
}

# FSx for NetApp ONTAP Outputs
output "fsxn_filesystem_id" {
  description = "ID of the FSx for NetApp ONTAP filesystem"
  value       = aws_fsx_ontap_file_system.main.id
}

output "fsxn_filesystem_arn" {
  description = "ARN of the FSx for NetApp ONTAP filesystem"
  value       = aws_fsx_ontap_file_system.main.arn
}

output "fsxn_dns_name" {
  description = "DNS name of the FSx for NetApp ONTAP filesystem"
  value       = aws_fsx_ontap_file_system.main.dns_name
}

output "fsxn_management_endpoint_ip_address" {
  description = "IP address of FSxN management endpoint"
  value       = aws_fsx_ontap_file_system.main.management_endpoint_ip_address
}

output "fsxn_preferred_file_server_ip_address" {
  description = "Primary IP address for FSxN file server (NFS access)"
  value       = aws_fsx_ontap_file_system.main.endpoint_ip_address_range[0]
}

output "fsxn_secondary_file_server_ip_address" {
  description = "Secondary IP address for FSxN file server (NFS access) - HA pair"
  value       = length(aws_fsx_ontap_file_system.main.endpoint_ip_address_range) > 1 ? aws_fsx_ontap_file_system.main.endpoint_ip_address_range[1] : null
}

output "fsxn_storage_virtual_machine_id" {
  description = "ID of the FSx storage virtual machine (SVM)"
  value       = aws_fsx_ontap_storage_virtual_machine.main.id
}

output "fsxn_storage_virtual_machine_arn" {
  description = "ARN of the FSx storage virtual machine (SVM)"
  value       = aws_fsx_ontap_storage_virtual_machine.main.arn
}

output "fsxn_svm_name" {
  description = "Name of the storage virtual machine"
  value       = aws_fsx_ontap_storage_virtual_machine.main.name
}

output "fsxn_volume_id" {
  description = "ID of the Kubernetes data volume in FSxN"
  value       = aws_fsx_ontap_volume.cognitive_data.id
}

output "fsxn_volume_arn" {
  description = "ARN of the Kubernetes data volume in FSxN"
  value       = aws_fsx_ontap_volume.cognitive_data.arn
}

output "fsxn_volume_name" {
  description = "Name of the Kubernetes data volume"
  value       = aws_fsx_ontap_volume.cognitive_data.name
}

output "fsxn_storage_capacity_gb" {
  description = "Storage capacity of FSxN filesystem in GB"
  value       = var.fsxn_storage_capacity_gb
}

output "fsxn_throughput_capacity_mbps" {
  description = "Throughput capacity of FSxN filesystem in MB/s"
  value       = var.fsxn_throughput_capacity_mbps
}

output "fsxn_security_group_id" {
  description = "Security group ID for FSxN filesystem"
  value       = aws_security_group.fsxn.id
}

output "fsxn_admin_password_secret_arn" {
  description = "ARN of AWS Secrets Manager secret containing FSxN admin password"
  value       = aws_secretsmanager_secret.fsxn_admin_password.arn
}

# VPN Gateway Outputs
output "vpn_gateway_id" {
  description = "ID of the VPN gateway"
  value       = var.enable_vpn_gateway ? aws_vpn_gateway.main[0].id : null
}

output "vpn_gateway_arn" {
  description = "ARN of the VPN gateway"
  value       = var.enable_vpn_gateway ? aws_vpn_gateway.main[0].arn : null
}

output "vpn_connection_id" {
  description = "ID of the VPN connection to Azure"
  value       = var.enable_vpn_gateway ? aws_vpn_connection.azure[0].id : null
}

output "vpn_connection_customer_gateway_id" {
  description = "ID of the customer gateway (Azure VPN endpoint)"
  value       = var.enable_vpn_gateway ? aws_customer_gateway.azure[0].id : null
}

output "vpn_tunnel1_address" {
  description = "Tunnel 1 address for VPN connection"
  value       = var.enable_vpn_gateway ? aws_vpn_connection.azure[0].tunnel1_address : null
}

output "vpn_tunnel2_address" {
  description = "Tunnel 2 address for VPN connection"
  value       = var.enable_vpn_gateway ? aws_vpn_connection.azure[0].tunnel2_address : null
}

# Kubernetes Integration Commands
output "configure_kubectl_command" {
  description = "Command to configure kubectl for EKS cluster"
  value       = "aws eks update-kubeconfig --region ${data.aws_region.current.name} --name ${aws_eks_cluster.main.id}"
}

# Network Integration Summary
output "network_summary" {
  description = "Summary of network configuration"
  value = {
    vpc_cidr              = local.vpc_cidr
    public_subnet_cidrs   = local.public_subnet_cidrs
    private_subnet_cidrs  = local.private_subnet_cidrs
    availability_zones    = data.aws_availability_zones.available.names[0:2]
    eks_cluster_name      = aws_eks_cluster.main.id
    fsxn_filesystem_name  = aws_fsx_ontap_file_system.main.id
    vpn_enabled           = var.enable_vpn_gateway
    azure_cidr            = var.azure_cidr
  }
}

# FSxN Kubernetes Configuration Example
output "fsxn_nfs_export_example" {
  description = "Example NFS export path for Kubernetes PVC (requires SMO CLI or ONTAP interface)"
  value       = "/${aws_fsx_ontap_volume.cognitive_data.name}"
}

output "fsxn_pvc_example" {
  description = "Example Kubernetes PersistentVolume YAML configuration"
  value = <<-EOT
apiVersion: v1
kind: PersistentVolume
metadata:
  name: fsxn-pv
spec:
  capacity:
    storage: 100Gi
  accessModes:
    - ReadWriteMany
  nfs:
    server: ${aws_fsx_ontap_file_system.main.management_endpoint_ip_address}
    path: "/${aws_fsx_ontap_volume.cognitive_data.name}"
  storageClassName: fsxn-storage
EOT
}

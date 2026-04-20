# VPN Gateway Configuration
# Enables secure cross-cloud connectivity between Azure and AWS infrastructure
# Supports both Site-to-Site (S2S) and Point-to-Site (P2S) VPN connections

# Public IP for VPN Gateway
# Required for establishing VPN connections from on-premises and AWS
resource "azurerm_public_ip" "vpn" {
  count               = var.enable_vpn_gateway ? 1 : 0
  name                = "${var.project_name}-vpn-pip-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.common_tags

  depends_on = [azurerm_resource_group.main]
}

# VPN Gateway for cross-cloud connectivity
# Provides encrypted tunnels for secure communication between Azure and AWS
# Supports both IKEv2 and OpenVPN protocols
resource "azurerm_vpn_gateway" "main" {
  count               = var.enable_vpn_gateway ? 1 : 0
  name                = "${var.project_name}-vpn-gw-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  type                = "Vpn"
  vpn_type            = "RouteBased"  # Preferred over PolicyBased for flexibility
  sku                 = var.vpn_gateway_sku

  ip_configuration {
    name                          = "vnet-gateway-config"
    public_ip_address_id          = azurerm_public_ip.vpn[0].id
    private_ip_address_allocation = "Dynamic"
    subnet_id                     = azurerm_subnet.gateway.id
  }

  # Enable active-active mode for high availability (available with specific SKUs)
  # This requires second public IP and second ip_configuration
  enable_bgp = true

  # BGP Settings - enables dynamic routing protocol for automatic route propagation
  # BGP helps manage routes to AWS peering when they change
  bgp_settings {
    asn = 65000  # Azure default ASN - change if it conflicts with AWS ASN
  }

  tags = local.common_tags

  depends_on = [
    azurerm_public_ip.vpn,
    azurerm_subnet.gateway
  ]
}

# Local Network Gateway template for AWS connectivity
# This represents the AWS VPC and its VPN gateway on the Azure side
# IMPORTANT: This is a template - configure with actual AWS VPN details
#
# To connect to AWS:
# 1. Set up Virtual Private Gateway in AWS (VPC > Virtual Private Gateways)
# 2. Create a Customer Gateway pointing to Azure VPN Gateway public IP
# 3. Create a VPN Connection (Site-to-Site) between them
# 4. Download VPN connection configuration
# 5. Create corresponding azurerm_local_network_gateway resource below

resource "azurerm_local_network_gateway" "aws" {
  count               = var.enable_vpn_gateway ? 1 : 0
  name                = "${var.project_name}-aws-local-gw-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  gateway_address     = "1.2.3.4"  # CHANGE: Replace with AWS Virtual Private Gateway public IP
  address_space       = [var.aws_cidr]  # AWS VPC CIDR block

  # BGP Settings - must match AWS side configuration
  bgp_settings {
    asn                = 65001  # CHANGE: AWS side ASN (default is 65000, use different value)
    bgp_peering_address = "169.254.10.1"  # CHANGE: Use IP from AWS VPN connection configuration
  }

  tags = local.common_tags

  depends_on = [azurerm_resource_group.main]
}

# VPN Connection between Azure VPN Gateway and AWS
# This establishes the encrypted tunnel for site-to-site connectivity
resource "azurerm_vpn_gateway_connection" "aws_s2s" {
  count                      = var.enable_vpn_gateway ? 1 : 0
  name                       = "${var.project_name}-aws-s2s-${var.environment}"
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  vpn_gateway_id             = azurerm_vpn_gateway.main[0].id
  local_network_gateway_id   = azurerm_local_network_gateway.aws[0].id
  type                       = "IPsec"
  connection_protocol        = "IKEv2"  # Supports both IKEv2 and IKEv1
  shared_key                 = "changeme123!@#"  # CHANGE: Use secure pre-shared key (PSK)
  enable_bgp                 = true     # Enable BGP for dynamic routing

  # IPSec and IKE policy - customize for specific security requirements
  ipsec_policy {
    sa_datasize   = 102400000  # 100MB
    sa_lifetime   = 27000      # 7.5 hours
    encryption    = "AES256"
    integrity     = "SHA256"
    ike_encryption = "AES256"
    ike_integrity  = "SHA256"
    dh_group       = "DHGroup14"
    pfs_group      = "PFS2048"
  }

  depends_on = [
    azurerm_vpn_gateway.main,
    azurerm_local_network_gateway.aws
  ]
}

# Additional Local Network Gateway for on-premises connectivity
# Use this for Site-to-Site VPN connections with on-premises infrastructure
# Uncomment and configure as needed

# resource "azurerm_local_network_gateway" "on_premises" {
#   count               = var.enable_vpn_gateway ? 1 : 0
#   name                = "${var.project_name}-onprem-local-gw-${var.environment}"
#   location            = azurerm_resource_group.main.location
#   resource_group_name = azurerm_resource_group.main.name
#   gateway_address     = "203.0.113.1"  # CHANGE: Your on-premises VPN gateway public IP
#   address_space       = ["192.168.0.0/16"]  # CHANGE: Your on-premises network CIDR
#
#   bgp_settings {
#     asn                = 65002
#     bgp_peering_address = "169.254.21.1"
#   }
#
#   tags = local.common_tags
# }
#
# resource "azurerm_vpn_gateway_connection" "on_premises_s2s" {
#   count                      = var.enable_vpn_gateway ? 1 : 0
#   name                       = "${var.project_name}-onprem-s2s-${var.environment}"
#   location                   = azurerm_resource_group.main.location
#   resource_group_name        = azurerm_resource_group.main.name
#   vpn_gateway_id             = azurerm_vpn_gateway.main[0].id
#   local_network_gateway_id   = azurerm_local_network_gateway.on_premises[0].id
#   type                       = "IPsec"
#   connection_protocol        = "IKEv2"
#   shared_key                 = "change-this-psk"
#   enable_bgp                 = true
#
#   depends_on = [
#     azurerm_vpn_gateway.main,
#     azurerm_local_network_gateway.on_premises
#   ]
# }

# VPN Client Configuration for Point-to-Site (P2S) connections
# Enables remote users to connect to Azure resources via VPN
# Supports both SSTP and OpenVPN protocols

# Root certificate for P2S authentication
# Generate with: New-SelfSignedCertificate -Type Custom -KeySpec Signature -Subject "CN=P2SRootCert"
# Configure in terraform.tfvars when needed

# resource "azurerm_vpn_server_configuration" "p2s" {
#   count                       = var.enable_vpn_gateway ? 1 : 0
#   name                        = "${var.project_name}-p2s-config-${var.environment}"
#   location                    = azurerm_resource_group.main.location
#   resource_group_name         = azurerm_resource_group.main.name
#   protocol                    = ["OpenVPN"]
#   vpn_authentication_types    = ["Certificate"]
#   vpn_protocols               = ["OpenVPN"]
#
#   client_root_certificate {
#     name             = "p2s-root-cert"
#     public_cert_data = file("${path.module}/certificates/p2s-root-cert.pem")
#   }
#
#   tags = local.common_tags
# }
#
# resource "azurerm_vpn_server_configuration_policy_group" "p2s_policy" {
#   count                      = var.enable_vpn_gateway ? 1 : 0
#   name                       = "${var.project_name}-p2s-policy-${var.environment}"
#   server_configuration_id    = azurerm_vpn_server_configuration.p2s[0].id
#   priority                   = 0
#   is_default_policy_group    = true
#
#   policy {
#     name  = "RouteTable"
#     type  = "RouteTablePolicy"
#     value = azurerm_route_table.p2s[0].id
#   }
# }

# Virtual Network and Subnet Configuration
# Implements a multi-subnet architecture supporting AKS, Azure NetApp Files, and VPN Gateway

# Primary Virtual Network
resource "azurerm_virtual_network" "main" {
  name                = "${var.project_name}-vnet-${var.environment}"
  address_space       = [var.vnet_cidr]
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.common_tags

  depends_on = [azurerm_resource_group.main]
}

# Subnet for AKS cluster (General purpose subnet for node pools)
resource "azurerm_subnet" "aks" {
  name                 = "${var.project_name}-aks-subnet-${var.environment}"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = [var.aks_subnet_cidr]

  depends_on = [azurerm_virtual_network.main]
}

# Delegated Subnet for Azure NetApp Files
# ANF requires delegation to Microsoft.NetApp/volumes service
resource "azurerm_subnet" "anf" {
  name                 = "${var.project_name}-anf-subnet-${var.environment}"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = [var.anf_subnet_cidr]

  delegation {
    name = "anf-delegation"
    service_delegation {
      name    = "Microsoft.NetApp/volumes"
      actions = ["Microsoft.Network/networkinterfaces/*", "Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }

  depends_on = [azurerm_virtual_network.main]
}

# Gateway Subnet for VPN/ExpressRoute
# Azure requires this specific name and is used for gateway deployments
resource "azurerm_subnet" "gateway" {
  name                 = "GatewaySubnet"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = [var.gateway_subnet_cidr]

  depends_on = [azurerm_virtual_network.main]
}

# Network Security Group for Azure NetApp Files
# Controls traffic to/from ANF volumes (NFS 2049, management ports)
resource "azurerm_network_security_group" "anf" {
  name                = "${var.project_name}-anf-nsg-${var.environment}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.common_tags

  depends_on = [azurerm_resource_group.main]
}

# NSG Rule: Allow NFS traffic (port 2049) from AKS subnet
resource "azurerm_network_security_rule" "anf_nfs_from_aks" {
  name                        = "allow-nfs-from-aks"
  priority                    = 100
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "2049"
  source_address_prefix       = var.aks_subnet_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow NFS traffic (port 2049) from AWS cross-cloud CIDR
resource "azurerm_network_security_rule" "anf_nfs_from_aws" {
  name                        = "allow-nfs-from-aws"
  priority                    = 101
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "2049"
  source_address_prefix       = var.aws_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow ANF management traffic (port 11104) from AKS subnet
# Required for ANF callback operations and monitoring
resource "azurerm_network_security_rule" "anf_mgmt_11104_from_aks" {
  name                        = "allow-anf-mgmt-11104-from-aks"
  priority                    = 102
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "11104"
  source_address_prefix       = var.aks_subnet_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow ANF management traffic (port 11104) from AWS
resource "azurerm_network_security_rule" "anf_mgmt_11104_from_aws" {
  name                        = "allow-anf-mgmt-11104-from-aws"
  priority                    = 103
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "11104"
  source_address_prefix       = var.aws_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow ANF management traffic (port 11105) from AKS subnet
# Required for ANF dynamic export policy updates and security context
resource "azurerm_network_security_rule" "anf_mgmt_11105_from_aks" {
  name                        = "allow-anf-mgmt-11105-from-aks"
  priority                    = 104
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "11105"
  source_address_prefix       = var.aks_subnet_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow ANF management traffic (port 11105) from AWS
resource "azurerm_network_security_rule" "anf_mgmt_11105_from_aws" {
  name                        = "allow-anf-mgmt-11105-from-aws"
  priority                    = 105
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "11105"
  source_address_prefix       = var.aws_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow HTTPS traffic (port 443) from AKS subnet
# Required for ANF API calls and secure management
resource "azurerm_network_security_rule" "anf_https_from_aks" {
  name                        = "allow-https-from-aks"
  priority                    = 106
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "443"
  source_address_prefix       = var.aks_subnet_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow HTTPS traffic (port 443) from AWS
resource "azurerm_network_security_rule" "anf_https_from_aws" {
  name                        = "allow-https-from-aws"
  priority                    = 107
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "443"
  source_address_prefix       = var.aws_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow ICMP from AKS subnet (for diagnostics and ping)
resource "azurerm_network_security_rule" "anf_icmp_from_aks" {
  name                        = "allow-icmp-from-aks"
  priority                    = 108
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Icmp"
  source_port_range           = "*"
  destination_port_range      = "*"
  source_address_prefix       = var.aks_subnet_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow ICMP from AWS
resource "azurerm_network_security_rule" "anf_icmp_from_aws" {
  name                        = "allow-icmp-from-aws"
  priority                    = 109
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Icmp"
  source_port_range           = "*"
  destination_port_range      = "*"
  source_address_prefix       = var.aws_cidr
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# NSG Rule: Allow outbound traffic to anywhere (default allow all outbound)
resource "azurerm_network_security_rule" "anf_allow_outbound" {
  name                        = "allow-all-outbound"
  priority                    = 200
  direction                   = "Outbound"
  access                      = "Allow"
  protocol                    = "*"
  source_port_range           = "*"
  destination_port_range      = "*"
  source_address_prefix       = "*"
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.main.name
  network_security_group_name = azurerm_network_security_group.anf.name
}

# Associate NSG with ANF subnet
resource "azurerm_subnet_network_security_group_association" "anf" {
  subnet_id                 = azurerm_subnet.anf.id
  network_security_group_id = azurerm_network_security_group.anf.id
}

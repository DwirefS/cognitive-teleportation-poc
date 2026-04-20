terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.100"
    }
  }

  # Uncomment and configure for remote state management
  # backend "azurerm" {
  #   resource_group_name  = "cognitive-teleportation-terraform"
  #   storage_account_name = "cognitivetelestfstate"
  #   container_name       = "tfstate"
  #   key                  = "prod.terraform.tfstate"
  # }
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy = false
    }
    virtual_machine {
      graceful_shutdown = true
    }
  }
  skip_provider_registration = false
}

# Local values for common tags and configuration
locals {
  environment = var.environment
  project     = var.project_name
  region      = var.azure_region

  common_tags = {
    project     = local.project
    environment = local.environment
    managed_by  = "terraform"
    created_at  = timestamp()
  }
}

# Azure Resource Group - foundational resource for all Azure infrastructure
resource "azurerm_resource_group" "main" {
  name       = "${var.project_name}-rg-${var.environment}"
  location   = var.azure_region
  tags       = local.common_tags
}

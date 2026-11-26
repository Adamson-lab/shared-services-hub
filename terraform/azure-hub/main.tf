# Azure hub: vWAN, Private DNS Resolver, Firewall (DNS proxy + threat intel), Key Vault HSM key for CA,
# Log Analytics + immutable archive, Entra groups + MFA Conditional Access.
# NOTE: Azure has no first-party private CA PaaS. The CA software (Vault / EJBCA / ADCS) runs on hardened VMs
# and signs with the HSM-protected key below. This is a real platform gap, not an omission.
terraform {
  required_version = ">= 1.6"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

variable "subscription_id" { type = string }

variable "location" {
  type    = string
  default = "eastus2"
}

variable "onprem_dns_ips" {
  type    = list(string)
  default = ["10.250.0.10", "10.250.0.11"]
}

variable "retention_days" {
  type    = number
  default = 2555
}

data "azurerm_client_config" "me" {}

resource "azurerm_resource_group" "hub" {
  name     = "rg-shared-services-hub"
  location = var.location
}

# ---- Connectivity ----
resource "azurerm_virtual_wan" "wan" {
  name                = "vwan-hub"
  resource_group_name = azurerm_resource_group.hub.name
  location            = var.location
}

resource "azurerm_virtual_hub" "vhub" {
  name                = "vhub-${var.location}"
  resource_group_name = azurerm_resource_group.hub.name
  location            = var.location
  virtual_wan_id      = azurerm_virtual_wan.wan.id
  address_prefix      = "10.20.0.0/23"
}

resource "azurerm_virtual_network" "svc" {
  name                = "vnet-hub-services"
  resource_group_name = azurerm_resource_group.hub.name
  location            = var.location
  address_space       = ["10.21.0.0/22"]
}

resource "azurerm_subnet" "dns_in" {
  name                 = "snet-dns-inbound"
  resource_group_name  = azurerm_resource_group.hub.name
  virtual_network_name = azurerm_virtual_network.svc.name
  address_prefixes     = ["10.21.0.0/28"]
  delegation {
    name = "dnsresolver"
    service_delegation {
      name    = "Microsoft.Network/dnsResolvers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "dns_out" {
  name                 = "snet-dns-outbound"
  resource_group_name  = azurerm_resource_group.hub.name
  virtual_network_name = azurerm_virtual_network.svc.name
  address_prefixes     = ["10.21.0.16/28"]
  delegation {
    name = "dnsresolver"
    service_delegation {
      name    = "Microsoft.Network/dnsResolvers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

# ---- DNS ----
resource "azurerm_private_dns_resolver" "r" {
  name                = "dnspr-hub"
  resource_group_name = azurerm_resource_group.hub.name
  location            = var.location
  virtual_network_id  = azurerm_virtual_network.svc.id
}

resource "azurerm_private_dns_resolver_inbound_endpoint" "in" {
  name                    = "inbound"
  private_dns_resolver_id = azurerm_private_dns_resolver.r.id
  location                = var.location
  ip_configurations {
    private_ip_allocation_method = "Dynamic"
    subnet_id                    = azurerm_subnet.dns_in.id
  }
}

resource "azurerm_private_dns_resolver_outbound_endpoint" "out" {
  name                    = "outbound"
  private_dns_resolver_id = azurerm_private_dns_resolver.r.id
  location                = var.location
  subnet_id               = azurerm_subnet.dns_out.id
}

resource "azurerm_private_dns_resolver_dns_forwarding_ruleset" "rules" {
  name                                       = "ruleset-hub"
  resource_group_name                        = azurerm_resource_group.hub.name
  location                                   = var.location
  private_dns_resolver_outbound_endpoint_ids = [azurerm_private_dns_resolver_outbound_endpoint.out.id]
}

resource "azurerm_private_dns_resolver_forwarding_rule" "onprem" {
  name                      = "corp-example-com"
  dns_forwarding_ruleset_id = azurerm_private_dns_resolver_dns_forwarding_ruleset.rules.id
  domain_name               = "corp.example.com."
  enabled                   = true
  dynamic "target_dns_servers" {
    for_each = var.onprem_dns_ips
    content {
      ip_address = target_dns_servers.value
      port       = 53
    }
  }
}

resource "azurerm_private_dns_zone" "corp" {
  name                = "corp.internal"
  resource_group_name = azurerm_resource_group.hub.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "hub" {
  name                  = "link-hub"
  resource_group_name   = azurerm_resource_group.hub.name
  private_dns_zone_name = azurerm_private_dns_zone.corp.name
  virtual_network_id    = azurerm_virtual_network.svc.id
}

# DNS firewall equivalent: Azure Firewall DNS proxy + threat-intel deny.
resource "azurerm_firewall_policy" "dns" {
  name                     = "fwp-hub-dns"
  resource_group_name      = azurerm_resource_group.hub.name
  location                 = var.location
  sku                      = "Premium"
  threat_intelligence_mode = "Deny"
  dns {
    proxy_enabled = true
  }
}

# ---- PKI: HSM-protected CA signing key ----
resource "azurerm_key_vault" "pki" {
  name                       = "kv-hub-pki-${substr(data.azurerm_client_config.me.subscription_id, 0, 6)}"
  resource_group_name        = azurerm_resource_group.hub.name
  location                   = var.location
  tenant_id                  = data.azurerm_client_config.me.tenant_id
  sku_name                   = "premium"
  purge_protection_enabled   = true
  soft_delete_retention_days = 90
  enable_rbac_authorization  = true
}

resource "azurerm_key_vault_key" "issuing_ca" {
  name         = "issuing-ca-g1"
  key_vault_id = azurerm_key_vault.pki.id
  key_type     = "EC-HSM"
  curve        = "P-384"
  key_opts     = ["sign", "verify"]
}

# ---- Logging ----
resource "azurerm_log_analytics_workspace" "siem" {
  name                = "law-hub-siem"
  resource_group_name = azurerm_resource_group.hub.name
  location            = var.location
  sku                 = "PerGB2018"
  retention_in_days   = 90
}

resource "azurerm_storage_account" "archive" {
  name                            = "sthubarchive${substr(data.azurerm_client_config.me.subscription_id, 0, 6)}"
  resource_group_name             = azurerm_resource_group.hub.name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "GRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  blob_properties {
    versioning_enabled = true
  }
  # Start Unlocked, validate, then set state = "Locked" (irreversible; this is the WORM guarantee).
  immutability_policy {
    allow_protected_append_writes = true
    state                         = "Unlocked"
    period_since_creation_in_days = var.retention_days
  }
}

# ---- Identity (Entra ID) ----
resource "azuread_group" "breakglass" {
  display_name     = "hub-breakglass"
  security_enabled = true
}

resource "azuread_group" "platform_admins" {
  display_name     = "hub-platform-admins"
  security_enabled = true
}

resource "azuread_conditional_access_policy" "mfa" {
  display_name = "hub-require-mfa"
  state        = "enabledForReportingButNotEnforced"
  conditions {
    client_app_types = ["all"]
    applications {
      included_applications = ["All"]
    }
    users {
      included_users  = ["All"]
      excluded_groups = [azuread_group.breakglass.object_id]
    }
  }
  grant_controls {
    operator          = "OR"
    built_in_controls = ["mfa"]
  }
}

output "inbound_resolver_ip" {
  value = azurerm_private_dns_resolver_inbound_endpoint.in.ip_configurations[0].private_ip_address
}

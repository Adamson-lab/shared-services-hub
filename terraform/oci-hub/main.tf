# OCI hub: VCN + DRG, DNS resolver (forwarding endpoint + rules, private view/zone),
# Vault HSM key + Certificates service root/issuing CA, Object Storage archive + Service Connector, IAM group.
terraform {
  required_version = ">= 1.6"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 6.0"
    }
  }
}

provider "oci" {
  region = var.region
}

variable "tenancy_ocid" { type = string }
variable "compartment_ocid" { type = string }

variable "region" {
  type    = string
  default = "us-ashburn-1"
}

variable "onprem_dns_ips" {
  type    = list(string)
  default = ["10.250.0.10", "10.250.0.11"]
}

variable "retention_years" {
  type    = number
  default = 7
}

data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.compartment_ocid
}

resource "oci_core_vcn" "hub" {
  compartment_id = var.compartment_ocid
  display_name   = "hub-services"
  cidr_blocks    = ["10.30.0.0/22"]
  dns_label      = "hub"
}

resource "oci_core_subnet" "svc" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.hub.id
  display_name   = "svc"
  cidr_block     = "10.30.0.0/24"
}

resource "oci_core_drg" "hub" {
  compartment_id = var.compartment_ocid
  display_name   = "hub-drg"
}

resource "oci_core_drg_attachment" "hub" {
  drg_id       = oci_core_drg.hub.id
  display_name = "hub-vcn"
  network_details {
    type = "VCN"
    id   = oci_core_vcn.hub.id
  }
}

# ---- DNS ----
data "oci_core_vcn_dns_resolver_association" "hub" {
  vcn_id = oci_core_vcn.hub.id
}

resource "oci_dns_view" "corp" {
  compartment_id = var.compartment_ocid
  scope          = "PRIVATE"
  display_name   = "corp-view"
}

resource "oci_dns_zone" "corp" {
  compartment_id = var.compartment_ocid
  name           = "corp.internal"
  zone_type      = "PRIMARY"
  scope          = "PRIVATE"
  view_id        = oci_dns_view.corp.id
}

resource "oci_dns_resolver_endpoint" "fwd" {
  resolver_id   = data.oci_core_vcn_dns_resolver_association.hub.dns_resolver_id
  name          = "to_onprem"
  subnet_id     = oci_core_subnet.svc.id
  scope         = "PRIVATE"
  is_forwarding = true
  is_listening  = false
}

resource "oci_dns_resolver_endpoint" "listen" {
  resolver_id   = data.oci_core_vcn_dns_resolver_association.hub.dns_resolver_id
  name          = "from_spokes"
  subnet_id     = oci_core_subnet.svc.id
  scope         = "PRIVATE"
  is_forwarding = false
  is_listening  = true
}

resource "oci_dns_resolver" "hub" {
  resolver_id = data.oci_core_vcn_dns_resolver_association.hub.dns_resolver_id
  scope       = "PRIVATE"
  attached_views {
    view_id = oci_dns_view.corp.id
  }
  rules {
    action                    = "FORWARD"
    destination_addresses     = var.onprem_dns_ips
    source_endpoint_name      = oci_dns_resolver_endpoint.fwd.name
    qname_cover_conditions    = ["corp.example.com"]
  }
}

# ---- PKI ----
resource "oci_kms_vault" "pki" {
  compartment_id = var.compartment_ocid
  display_name   = "hub-pki-vault"
  vault_type     = "VIRTUAL_PRIVATE"
}

resource "oci_kms_key" "ca" {
  compartment_id      = var.compartment_ocid
  display_name        = "ca-signing-key"
  management_endpoint = oci_kms_vault.pki.management_endpoint
  protection_mode     = "HSM"
  key_shape {
    algorithm = "ECDSA"
    length    = 48
    curve_id  = "NIST_P384"
  }
}

resource "oci_certificates_management_certificate_authority" "root" {
  compartment_id = var.compartment_ocid
  name           = "corp-root-g1"
  kms_key_id     = oci_kms_key.ca.id
  certificate_authority_config {
    config_type       = "ROOT_CA_GENERATED_INTERNALLY"
    signing_algorithm = "SHA384_WITH_ECDSA"
    subject {
      common_name  = "Corp Root CA G1"
      organization = "Corp"
    }
  }
}

resource "oci_certificates_management_certificate_authority" "issuing" {
  compartment_id = var.compartment_ocid
  name           = "corp-issuing-g1"
  kms_key_id     = oci_kms_key.ca.id
  certificate_authority_config {
    config_type                    = "SUBORDINATE_CA_ISSUED_BY_INTERNAL_CA"
    signing_algorithm              = "SHA384_WITH_ECDSA"
    issuer_certificate_authority_id = oci_certificates_management_certificate_authority.root.id
    subject {
      common_name  = "Corp Issuing CA G1"
      organization = "Corp"
    }
  }
}

# ---- Logging ----
resource "oci_objectstorage_bucket" "archive" {
  compartment_id = var.compartment_ocid
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = "hub-log-archive"
  access_type    = "NoPublicAccess"
  versioning     = "Enabled"
  kms_key_id     = oci_kms_key.ca.id
  # Retention rule with time_rule_locked = a date: after that date the lock is irreversible (WORM).
  # VERIFY against your provider version: retention_rules support differs across oci provider releases.
  retention_rules {
    display_name = "seven-years"
    duration {
      time_amount = var.retention_years
      time_unit   = "YEARS"
    }
  }
}

resource "oci_logging_log_group" "hub" {
  compartment_id = var.compartment_ocid
  display_name   = "hub-logs"
}

resource "oci_sch_service_connector" "to_archive" {
  compartment_id = var.compartment_ocid
  display_name   = "logs-to-archive"
  source {
    kind = "logging"
    log_sources {
      compartment_id = var.compartment_ocid
      log_group_id   = oci_logging_log_group.hub.id
    }
  }
  target {
    kind      = "objectStorage"
    bucket    = oci_objectstorage_bucket.archive.name
    namespace = data.oci_objectstorage_namespace.ns.namespace
  }
}

# ---- Identity (federation to the enterprise IdP is configured per Identity Domain: SAML/OIDC) ----
resource "oci_identity_group" "platform_admins" {
  compartment_id = var.tenancy_ocid
  name           = "hub-platform-admins"
  description    = "Hub platform administrators (mapped from IdP group)"
}

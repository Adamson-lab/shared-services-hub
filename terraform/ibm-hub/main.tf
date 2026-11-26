# IBM Cloud hub: VPC + Transit Gateway, DNS Services custom resolver w/ forwarding, Secrets Manager private CA
# (root + intermediate + 72h template), COS archive with retention rule, Activity Tracker routing, access group + App ID.
terraform {
  required_version = ">= 1.6"
  required_providers {
    ibm = {
      source  = "IBM-Cloud/ibm"
      version = "~> 1.70"
    }
  }
}

provider "ibm" {
  region = var.region
}

variable "region" {
  type    = string
  default = "us-south"
}

variable "zones" {
  type    = list(string)
  default = ["us-south-1", "us-south-2"]
}

variable "resource_group_id" { type = string }

variable "onprem_dns_ips" {
  type    = list(string)
  default = ["10.250.0.10", "10.250.0.11"]
}

resource "ibm_is_vpc" "hub" {
  name           = "hub-services"
  resource_group = var.resource_group_id
}

resource "ibm_is_subnet" "svc" {
  count                    = 2
  name                     = "hub-svc-${count.index}"
  vpc                      = ibm_is_vpc.hub.id
  zone                     = var.zones[count.index]
  total_ipv4_address_count = 64
  resource_group           = var.resource_group_id
}

resource "ibm_tg_gateway" "tgw" {
  name           = "hub-tgw"
  location       = var.region
  global         = true
  resource_group = var.resource_group_id
}

resource "ibm_tg_connection" "hub" {
  gateway      = ibm_tg_gateway.tgw.id
  network_type = "vpc"
  name         = "hub-vpc"
  network_id   = ibm_is_vpc.hub.crn
}

# ---- DNS ----
resource "ibm_resource_instance" "dns" {
  name              = "hub-dns"
  service           = "dns-svcs"
  plan              = "standard-dns"
  location          = "global"
  resource_group_id = var.resource_group_id
}

resource "ibm_dns_zone" "corp" {
  name        = "corp.internal"
  instance_id = ibm_resource_instance.dns.guid
  description = "Hub-owned private zone"
  label       = "corp"
}

resource "ibm_dns_permitted_network" "hub" {
  instance_id = ibm_resource_instance.dns.guid
  zone_id     = ibm_dns_zone.corp.zone_id
  vpc_crn     = ibm_is_vpc.hub.crn
  type        = "vpc"
}

resource "ibm_dns_custom_resolver" "r" {
  name              = "hub-resolver"
  instance_id       = ibm_resource_instance.dns.guid
  high_availability = true
  enabled           = true
  dynamic "locations" {
    for_each = ibm_is_subnet.svc
    content {
      subnet_crn = locations.value.crn
      enabled    = true
    }
  }
}

resource "ibm_dns_custom_resolver_forwarding_rule" "onprem" {
  instance_id = ibm_resource_instance.dns.guid
  resolver_id = ibm_dns_custom_resolver.r.custom_resolver_id
  description = "Forward on-prem zone"
  type        = "zone"
  match       = "corp.example.com"
  forward_to  = var.onprem_dns_ips
}

# ---- PKI: Secrets Manager private CA ----
resource "ibm_resource_instance" "sm" {
  name              = "hub-secrets-manager"
  service           = "secrets-manager"
  plan              = "standard"
  location          = var.region
  resource_group_id = var.resource_group_id
}

resource "ibm_sm_private_certificate_configuration_root_ca" "root" {
  instance_id = ibm_resource_instance.sm.guid
  region      = var.region
  name        = "corp-root-g1"
  common_name = "Corp Root CA G1"
  max_ttl     = "175200h"
  key_type    = "ecdsa"
  key_bits    = 384
}

resource "ibm_sm_private_certificate_configuration_intermediate_ca" "issuing" {
  instance_id    = ibm_resource_instance.sm.guid
  region         = var.region
  name           = "corp-issuing-g1"
  common_name    = "Corp Issuing CA G1"
  issuer         = ibm_sm_private_certificate_configuration_root_ca.root.name
  max_ttl        = "43800h"
  key_type       = "ecdsa"
  key_bits       = 256
  signing_method = "internal"
}

resource "ibm_sm_private_certificate_configuration_template" "workloads" {
  instance_id           = ibm_resource_instance.sm.guid
  region                = var.region
  name                  = "spoke-workloads"
  certificate_authority = ibm_sm_private_certificate_configuration_intermediate_ca.issuing.name
  allowed_domains       = ["corp.internal"]
  allow_subdomains      = true
  max_ttl               = "72h"
  key_type              = "ecdsa"
  key_bits              = 256
}

# ---- Logging ----
resource "ibm_resource_instance" "cos" {
  name              = "hub-archive-cos"
  service           = "cloud-object-storage"
  plan              = "standard"
  location          = "global"
  resource_group_id = var.resource_group_id
}

resource "ibm_cos_bucket" "archive" {
  bucket_name          = "hub-log-archive-${var.region}"
  resource_instance_id = ibm_resource_instance.cos.id
  region_location      = var.region
  storage_class        = "smart"
  # Retention (WORM) is mutually exclusive with versioning on IBM COS. Values are days.
  retention_rule {
    default   = 2555
    minimum   = 2555
    maximum   = 3650
    permanent = false
  }
}

resource "ibm_atracker_target" "archive" {
  name        = "hub-archive-target"
  target_type = "cloud_object_storage"
  region      = var.region
  cos_endpoint {
    endpoint   = "s3.private.${var.region}.cloud-object-storage.appdomain.cloud"
    target_crn = ibm_resource_instance.cos.crn
    bucket     = ibm_cos_bucket.archive.bucket_name
  }
}

resource "ibm_atracker_route" "all" {
  name = "hub-route-all"
  rules {
    target_ids = [ibm_atracker_target.archive.id]
    locations  = ["*", "global"]
  }
}

# ---- Identity ----
resource "ibm_resource_instance" "appid" {
  name              = "hub-appid"
  service           = "appid"
  plan              = "graduated-tier"
  location          = var.region
  resource_group_id = var.resource_group_id
}

resource "ibm_iam_access_group" "platform_admins" {
  name        = "hub-platform-admins"
  description = "Mapped from enterprise IdP group via federation"
}

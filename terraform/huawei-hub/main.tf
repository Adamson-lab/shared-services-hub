# Huawei Cloud hub (SOVEREIGN BOUNDARY: mainland China). Enterprise Router, private DNS + outbound resolver rule,
# CCM private CA (root + subordinate), LTS in-region logs, OBS archive, SAML IdP.
# OBS WORM (object lock) enabled out-of-band; see docs/MULTICLOUD.md. VERIFY CCM args against your provider version.
terraform {
  required_version = ">= 1.6"
  required_providers {
    huaweicloud = {
      source  = "huaweicloud/huaweicloud"
      version = "~> 1.70"
    }
  }
}

provider "huaweicloud" {
  region = var.region
}

variable "region" {
  type    = string
  default = "cn-east-3"
}

variable "az" {
  type    = string
  default = "cn-east-3a"
}

variable "onprem_dns_ips" {
  type    = list(string)
  default = ["10.250.0.10", "10.250.0.11"]
}

variable "idp_saml_metadata" { type = string }

resource "huaweicloud_vpc" "hub" {
  name = "hub-services"
  cidr = "10.60.0.0/22"
}

resource "huaweicloud_vpc_subnet" "svc" {
  name       = "svc"
  cidr       = "10.60.0.0/24"
  gateway_ip = "10.60.0.1"
  vpc_id     = huaweicloud_vpc.hub.id
}

resource "huaweicloud_vpc_subnet" "svc2" {
  name       = "svc2"
  cidr       = "10.60.1.0/24"
  gateway_ip = "10.60.1.1"
  vpc_id     = huaweicloud_vpc.hub.id
}

resource "huaweicloud_er_instance" "er" {
  name                           = "hub-er"
  asn                            = 64512
  availability_zones             = [var.az]
  enable_default_association     = false
  enable_default_propagation     = false
}

resource "huaweicloud_er_vpc_attachment" "hub" {
  instance_id = huaweicloud_er_instance.er.id
  vpc_id      = huaweicloud_vpc.hub.id
  subnet_id   = huaweicloud_vpc_subnet.svc.id
  name        = "hub-vpc"
}

resource "huaweicloud_dns_zone" "corp" {
  name      = "cn3.corp.internal."
  email     = "hostmaster@corp.internal"
  zone_type = "private"
  router {
    router_id = huaweicloud_vpc.hub.id
  }
}

resource "huaweicloud_dns_endpoint" "out" {
  name      = "hub-outbound"
  direction = "outbound"
  ip_addresses {
    subnet_id = huaweicloud_vpc_subnet.svc.id
    ip        = "10.60.0.10"
  }
  ip_addresses {
    subnet_id = huaweicloud_vpc_subnet.svc2.id
    ip        = "10.60.1.10"
  }
}

resource "huaweicloud_dns_resolver_rule" "to_hub" {
  name        = "corp-internal-forward"
  domain_name = "corp.internal."
  endpoint_id = huaweicloud_dns_endpoint.out.id
  dynamic "ip_addresses" {
    for_each = var.onprem_dns_ips
    content {
      ip = ip_addresses.value
    }
  }
}

resource "huaweicloud_ccm_private_ca" "root" {
  type                = "ROOT"
  key_algorithm       = "ECC384"
  signature_algorithm = "SHA384"
  pending_days        = 7
  distinguished_name {
    common_name       = "Corp CN Root CA G1"
    country           = "CN"
    state             = "Shanghai"
    locality          = "Shanghai"
    organization      = "Corp"
    organizational_unit = "Security"
  }
  validity {
    type  = "YEAR"
    value = 20
  }
}

resource "huaweicloud_lts_group" "siem" {
  group_name  = "hub-siem-cn"
  ttl_in_days = 180
}

resource "huaweicloud_lts_stream" "dns" {
  group_id    = huaweicloud_lts_group.siem.id
  stream_name = "dns-query"
}

resource "huaweicloud_obs_bucket" "archive" {
  bucket        = "hub-log-archive-${var.region}"
  storage_class = "STANDARD"
  acl           = "private"
  versioning    = true
}

resource "huaweicloud_identity_provider" "corp" {
  name     = "corp-idp"
  protocol = "saml"
  metadata = var.idp_saml_metadata
}

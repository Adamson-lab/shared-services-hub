# Alibaba Cloud hub (SOVEREIGN BOUNDARY: mainland China regions).
# Runs its OWN root + issuing CA and log store; only alerts/metadata leave (see docs/MULTICLOUD.md).
# Gaps stated honestly: no first-party private CA resource in Terraform (CA software on ECS, KMS HSM key);
# OSS WORM (retention policy) is enabled via ossutil/API, see ../../docs/MULTICLOUD.md.
terraform {
  required_version = ">= 1.6"
  required_providers {
    alicloud = {
      source  = "aliyun/alicloud"
      version = "~> 1.230"
    }
  }
}

provider "alicloud" {
  region = var.region
}

variable "region" {
  type    = string
  default = "cn-shanghai"
}

variable "zone_a" {
  type    = string
  default = "cn-shanghai-b"
}

variable "zone_b" {
  type    = string
  default = "cn-shanghai-g"
}

variable "onprem_dns_ips" {
  type    = list(string)
  default = ["10.250.0.10", "10.250.0.11"]
}

variable "idp_saml_metadata" {
  type        = string
  description = "SAML metadata XML of the in-China IdP"
}

resource "alicloud_vpc" "hub" {
  vpc_name   = "hub-services"
  cidr_block = "10.40.0.0/22"
}

resource "alicloud_vswitch" "a" {
  vpc_id       = alicloud_vpc.hub.id
  cidr_block   = "10.40.0.0/24"
  zone_id      = var.zone_a
  vswitch_name = "svc-a"
}

resource "alicloud_vswitch" "b" {
  vpc_id       = alicloud_vpc.hub.id
  cidr_block   = "10.40.1.0/24"
  zone_id      = var.zone_b
  vswitch_name = "svc-b"
}

resource "alicloud_cen_instance" "cen" {
  cen_instance_name = "hub-cen"
}

resource "alicloud_cen_transit_router" "tr" {
  cen_id              = alicloud_cen_instance.cen.id
  transit_router_name = "hub-tr"
}

resource "alicloud_cen_transit_router_vpc_attachment" "hub" {
  cen_id            = alicloud_cen_instance.cen.id
  transit_router_id = alicloud_cen_transit_router.tr.transit_router_id
  vpc_id            = alicloud_vpc.hub.id
  zone_mappings {
    zone_id    = var.zone_a
    vswitch_id = alicloud_vswitch.a.id
  }
  zone_mappings {
    zone_id    = var.zone_b
    vswitch_id = alicloud_vswitch.b.id
  }
}

# ---- DNS: PrivateZone + outbound endpoint/rule ----
resource "alicloud_pvtz_zone" "corp" {
  zone_name = "cn.corp.internal"
}

resource "alicloud_pvtz_zone_attachment" "corp" {
  zone_id = alicloud_pvtz_zone.corp.id
  vpc_ids = [alicloud_vpc.hub.id]
}

resource "alicloud_security_group" "dns" {
  vpc_id              = alicloud_vpc.hub.id
  security_group_name = "hub-dns"
}

resource "alicloud_pvtz_endpoint" "out" {
  endpoint_name     = "hub-outbound"
  security_group_id = alicloud_security_group.dns.id
  vpc_id            = alicloud_vpc.hub.id
  vpc_region_id     = var.region
  ip_configs {
    zone_id    = var.zone_a
    cidr_block = alicloud_vswitch.a.cidr_block
    vswitch_id = alicloud_vswitch.a.id
  }
  ip_configs {
    zone_id    = var.zone_b
    cidr_block = alicloud_vswitch.b.cidr_block
    vswitch_id = alicloud_vswitch.b.id
  }
}

resource "alicloud_pvtz_rule" "to_global_hub" {
  rule_name   = "corp-internal-to-global-hub"
  endpoint_id = alicloud_pvtz_endpoint.out.id
  zone_name   = "corp.internal"
  type        = "OUTBOUND"
  dynamic "forward_ips" {
    for_each = var.onprem_dns_ips
    content {
      ip   = forward_ips.value
      port = 53
    }
  }
}

# ---- PKI: HSM-protected key; CA software (Vault/EJBCA) on ECS signs with it ----
resource "alicloud_kms_key" "ca" {
  description            = "CN issuing CA signing/encryption key"
  protection_level       = "HSM"
  pending_window_in_days = 30
}

# ---- Logging: SLS hot tier in-region; OSS archive ----
resource "alicloud_log_project" "siem" {
  project_name = "hub-siem-cn"
  description  = "In-region security logs"
}

resource "alicloud_log_store" "dns" {
  project_name     = alicloud_log_project.siem.project_name
  logstore_name    = "dns-query"
  retention_period = 180
}

resource "alicloud_oss_bucket" "archive" {
  bucket = "hub-log-archive-cn-${var.region}"
  acl    = "private"
  versioning {
    status = "Enabled"
  }
  server_side_encryption_rule {
    sse_algorithm = "KMS"
  }
}

# ---- Identity: SAML federation to the in-China IdP ----
resource "alicloud_ram_saml_provider" "corp" {
  saml_provider_name         = "corp-idp"
  encodedsaml_metadata_document = var.idp_saml_metadata
}

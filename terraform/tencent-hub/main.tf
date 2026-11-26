# Tencent Cloud hub (SOVEREIGN BOUNDARY: mainland China). Own CA, in-region logs.
# Gaps stated honestly: no private-CA or DNS-forwarder Terraform resources used here (CA on CVM + KMS;
# Private DNS outbound forwarding configured via console/API); COS WORM/retention lock enabled out-of-band.
terraform {
  required_version = ">= 1.6"
  required_providers {
    tencentcloud = {
      source  = "tencentcloudstack/tencentcloud"
      version = "~> 1.81"
    }
  }
}

provider "tencentcloud" {
  region = var.region
}

variable "region" {
  type    = string
  default = "ap-shanghai"
}

variable "zone" {
  type    = string
  default = "ap-shanghai-2"
}

variable "app_id" { type = string }
variable "idp_saml_metadata" { type = string }

resource "tencentcloud_vpc" "hub" {
  name       = "hub-services"
  cidr_block = "10.50.0.0/22"
}

resource "tencentcloud_subnet" "svc" {
  vpc_id            = tencentcloud_vpc.hub.id
  name              = "svc"
  cidr_block        = "10.50.0.0/24"
  availability_zone = var.zone
}

resource "tencentcloud_ccn" "ccn" {
  name        = "hub-ccn"
  description = "Hub-and-spoke backbone"
}

resource "tencentcloud_ccn_attachment" "hub" {
  ccn_id          = tencentcloud_ccn.ccn.id
  instance_type   = "VPC"
  instance_id     = tencentcloud_vpc.hub.id
  instance_region = var.region
}

resource "tencentcloud_private_dns_zone" "corp" {
  domain = "cn2.corp.internal"
  remark = "Hub-owned private zone (Tencent sovereign boundary)"
  vpc_set {
    region       = var.region
    uniq_vpc_id  = tencentcloud_vpc.hub.id
  }
}

resource "tencentcloud_private_dns_record" "ns" {
  zone_id      = tencentcloud_private_dns_zone.corp.id
  record_type  = "A"
  record_value = "10.50.0.53"
  sub_domain   = "ns1"
  ttl          = 300
}

resource "tencentcloud_kms_key" "archive" {
  alias       = "hub-archive"
  description = "Archive and CA protection key"
  key_usage   = "ENCRYPT_DECRYPT"
  is_enabled  = true
}

resource "tencentcloud_cls_logset" "siem" {
  logset_name = "hub-siem-cn"
}

resource "tencentcloud_cls_topic" "dns" {
  topic_name = "dns-query"
  logset_id  = tencentcloud_cls_logset.siem.id
  period     = 180
}

resource "tencentcloud_cos_bucket" "archive" {
  bucket            = "hub-log-archive-${var.app_id}"
  acl               = "private"
  versioning_enable = true
  encryption_algorithm = "AES256"
}

resource "tencentcloud_cam_saml_provider" "corp" {
  name        = "corp-idp"
  description = "Enterprise IdP"
  meta_data   = var.idp_saml_metadata
}

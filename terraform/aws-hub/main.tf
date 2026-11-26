terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.60" }
  }
}

provider "aws" { region = var.region }

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "hub_cidr" {
  type    = string
  default = "10.0.0.0/22"
}

variable "org_arn" {
  type        = string
  description = "AWS Organizations ARN to share hub resources with"
}

variable "onprem_dns_ips" {
  type        = list(string)
  description = "On-prem DNS resolvers for outbound forwarding"
  default     = ["10.250.0.10", "10.250.0.11"]
}

variable "retention_years" {
  type    = number
  default = 7
}

data "aws_availability_zones" "az" { state = "available" }

# ---------------- Network hub ----------------
resource "aws_vpc" "hub" {
  cidr_block           = var.hub_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "shared-services-hub" }
}

resource "aws_subnet" "svc" {
  count             = 2
  vpc_id            = aws_vpc.hub.id
  cidr_block        = cidrsubnet(var.hub_cidr, 2, count.index)
  availability_zone = data.aws_availability_zones.az.names[count.index]
  tags              = { Name = "hub-svc-${count.index}" }
}

resource "aws_ec2_transit_gateway" "tgw" {
  description                     = "Hub transit"
  default_route_table_association = "disable" # segmentation: spokes must be explicitly associated
  default_route_table_propagation = "disable"
  auto_accept_shared_attachments  = "enable"
}

resource "aws_ram_resource_share" "tgw" {
  name                      = "hub-tgw"
  allow_external_principals = false
}
resource "aws_ram_resource_association" "tgw" {
  resource_arn       = aws_ec2_transit_gateway.tgw.arn
  resource_share_arn = aws_ram_resource_share.tgw.arn
}
resource "aws_ram_principal_association" "org" {
  principal          = var.org_arn
  resource_share_arn = aws_ram_resource_share.tgw.arn
}

# ---------------- DNS: hybrid resolver hub ----------------
resource "aws_security_group" "dns" {
  name   = "hub-dns"
  vpc_id = aws_vpc.hub.id
  ingress {
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = ["10.0.0.0/8"]
  }
  ingress {
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/8"]
  }
  egress {
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = ["10.0.0.0/8"]
  }
}

resource "aws_route53_resolver_endpoint" "inbound" {
  name               = "hub-inbound"
  direction          = "INBOUND"
  security_group_ids = [aws_security_group.dns.id]
  dynamic "ip_address" {
    for_each = aws_subnet.svc[*].id
    content { subnet_id = ip_address.value }
  }
}

resource "aws_route53_resolver_endpoint" "outbound" {
  name               = "hub-outbound"
  direction          = "OUTBOUND"
  security_group_ids = [aws_security_group.dns.id]
  dynamic "ip_address" {
    for_each = aws_subnet.svc[*].id
    content { subnet_id = ip_address.value }
  }
}

resource "aws_route53_resolver_rule" "corp_onprem" {
  domain_name          = "corp.example.com"
  rule_type            = "FORWARD"
  resolver_endpoint_id = aws_route53_resolver_endpoint.outbound.id
  dynamic "target_ip" {
    for_each = var.onprem_dns_ips
    content { ip = target_ip.value }
  }
}

resource "aws_ram_resource_share" "dns_rules" {
  name                      = "hub-dns-rules"
  allow_external_principals = false
}
resource "aws_ram_resource_association" "dns_rule" {
  resource_arn       = aws_route53_resolver_rule.corp_onprem.arn
  resource_share_arn = aws_ram_resource_share.dns_rules.arn
}
resource "aws_ram_principal_association" "dns_org" {
  principal          = var.org_arn
  resource_share_arn = aws_ram_resource_share.dns_rules.arn
}

resource "aws_route53_resolver_firewall_domain_list" "threat" {
  name    = "threat-intel"
  domains = ["malware.test."]
}
resource "aws_route53_resolver_firewall_rule_group" "baseline" {
  name = "baseline-dns-firewall"
}
resource "aws_route53_resolver_firewall_rule" "block" {
  name                    = "block-threat-intel"
  action                  = "BLOCK"
  block_response          = "NXDOMAIN"
  firewall_domain_list_id = aws_route53_resolver_firewall_domain_list.threat.id
  firewall_rule_group_id  = aws_route53_resolver_firewall_rule_group.baseline.id
  priority                = 100
}
resource "aws_route53_resolver_firewall_rule_group_association" "hub" {
  name                   = "hub"
  firewall_rule_group_id = aws_route53_resolver_firewall_rule_group.baseline.id
  vpc_id                 = aws_vpc.hub.id
  priority               = 101
}

# ---------------- PKI: private CA hierarchy (root offline-equivalent, subordinate issuing) ----------------
resource "aws_acmpca_certificate_authority" "root" {
  type = "ROOT"
  certificate_authority_configuration {
    key_algorithm     = "EC_secp384r1"
    signing_algorithm = "SHA384WITHECDSA"
    subject { common_name = "Corp Root CA G1" }
  }
  permanent_deletion_time_in_days = 30
}

resource "aws_acmpca_certificate_authority" "issuing" {
  type = "SUBORDINATE"
  certificate_authority_configuration {
    key_algorithm     = "EC_prime256v1"
    signing_algorithm = "SHA256WITHECDSA"
    subject { common_name = "Corp Issuing CA G1" }
  }
  revocation_configuration {
    crl_configuration {
      enabled            = true
      expiration_in_days = 7
      s3_bucket_name     = aws_s3_bucket.pki_crl.id
    }
  }
}

resource "aws_s3_bucket" "pki_crl" { bucket_prefix = "hub-pki-crl-" }

# ---------------- Logging: immutable archive (WORM) ----------------
resource "aws_kms_key" "logs" {
  description         = "Log archive CMK"
  enable_key_rotation = true
}

resource "aws_s3_bucket" "log_archive" {
  bucket_prefix       = "hub-log-archive-"
  object_lock_enabled = true
}
resource "aws_s3_bucket_versioning" "log_archive" {
  bucket = aws_s3_bucket.log_archive.id
  versioning_configuration { status = "Enabled" }
}
resource "aws_s3_bucket_object_lock_configuration" "log_archive" {
  bucket = aws_s3_bucket.log_archive.id
  rule {
    default_retention {
      mode  = "COMPLIANCE"
      years = var.retention_years
    }
  }
}
resource "aws_s3_bucket_server_side_encryption_configuration" "log_archive" {
  bucket = aws_s3_bucket.log_archive.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.logs.arn
    }
  }
}
resource "aws_s3_bucket_public_access_block" "log_archive" {
  bucket                  = aws_s3_bucket.log_archive.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "inbound_resolver_ips" {
  value = aws_route53_resolver_endpoint.inbound.ip_address[*].ip
}

output "tgw_id" {
  value = aws_ec2_transit_gateway.tgw.id
}

output "log_archive_bucket" {
  value = aws_s3_bucket.log_archive.id
}

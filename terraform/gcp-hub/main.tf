# GCP hub: NCC, Cloud DNS (private, forwarding, inbound policy, response-policy sinkhole),
# CA Service (root pool + issuing pool), locked-retention log archive, Workforce Identity Federation.
terraform {
  required_version = ">= 1.6"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

variable "project_id" { type = string }
variable "org_id" { type = string }

variable "region" {
  type    = string
  default = "us-central1"
}

variable "onprem_dns_ips" {
  type    = list(string)
  default = ["10.250.0.10", "10.250.0.11"]
}

variable "idp_issuer_uri" { type = string }
variable "idp_client_id" { type = string }

variable "retention_seconds" {
  type    = number
  default = 220752000 # 7 years
}

variable "lock_retention" {
  type        = bool
  default     = false
  description = "IRREVERSIBLE. Set true only after validating the archive."
}

resource "google_compute_network" "hub" {
  name                    = "hub-services"
  auto_create_subnetworks = false
}

resource "google_network_connectivity_hub" "ncc" {
  name        = "hub-ncc"
  description = "Spoke connectivity"
}

# ---- DNS ----
resource "google_dns_managed_zone" "corp" {
  name       = "corp-internal"
  dns_name   = "corp.internal."
  visibility = "private"
  private_visibility_config {
    networks {
      network_url = google_compute_network.hub.id
    }
  }
}

resource "google_dns_managed_zone" "onprem" {
  name       = "corp-example-com-fwd"
  dns_name   = "corp.example.com."
  visibility = "private"
  private_visibility_config {
    networks {
      network_url = google_compute_network.hub.id
    }
  }
  forwarding_config {
    dynamic "target_name_servers" {
      for_each = var.onprem_dns_ips
      content {
        ipv4_address    = target_name_servers.value
        forwarding_path = "private"
      }
    }
  }
}

resource "google_dns_policy" "inbound" {
  name                      = "hub-inbound"
  enable_inbound_forwarding = true
  enable_logging            = true
  networks {
    network_url = google_compute_network.hub.id
  }
}

resource "google_dns_response_policy" "sinkhole" {
  response_policy_name = "hub-sinkhole"
  networks {
    network_url = google_compute_network.hub.id
  }
}

resource "google_dns_response_policy_rule" "malware" {
  response_policy = google_dns_response_policy.sinkhole.response_policy_name
  rule_name       = "block-malware-test"
  dns_name        = "malware.test."
  local_data {
    local_datas {
      name    = "malware.test."
      type    = "A"
      ttl     = 300
      rrdatas = ["0.0.0.0"]
    }
  }
}

# ---- PKI: CA Service ----
resource "google_privateca_ca_pool" "root" {
  name     = "root-pool"
  location = var.region
  tier     = "DEVOPS"
}

resource "google_privateca_ca_pool" "issuing" {
  name     = "issuing-pool"
  location = var.region
  tier     = "ENTERPRISE"
  publishing_options {
    publish_ca_cert = true
    publish_crl     = true
  }
}

resource "google_privateca_certificate_authority" "root" {
  pool                     = google_privateca_ca_pool.root.name
  certificate_authority_id = "corp-root-g1"
  location                 = var.region
  type                     = "SELF_SIGNED"
  lifetime                 = "630720000s"
  deletion_protection      = true
  key_spec {
    algorithm = "EC_P384_SHA384"
  }
  config {
    subject_config {
      subject {
        organization = "Corp"
        common_name  = "Corp Root CA G1"
      }
    }
    x509_config {
      ca_options {
        is_ca                  = true
        max_issuer_path_length = 1
      }
      key_usage {
        base_key_usage {
          cert_sign = true
          crl_sign  = true
        }
        extended_key_usage {
          server_auth = false
        }
      }
    }
  }
}

resource "google_privateca_certificate_authority" "issuing" {
  pool                     = google_privateca_ca_pool.issuing.name
  certificate_authority_id = "corp-issuing-g1"
  location                 = var.region
  type                     = "SUBORDINATE"
  lifetime                 = "157680000s"
  deletion_protection      = true
  key_spec {
    algorithm = "EC_P256_SHA256"
  }
  subordinate_config {
    certificate_authority = google_privateca_certificate_authority.root.name
  }
  config {
    subject_config {
      subject {
        organization = "Corp"
        common_name  = "Corp Issuing CA G1"
      }
    }
    x509_config {
      ca_options {
        is_ca                  = true
        max_issuer_path_length = 0
      }
      key_usage {
        base_key_usage {
          cert_sign = true
          crl_sign  = true
        }
        extended_key_usage {
          server_auth = true
          client_auth = true
        }
      }
    }
  }
}

# ---- Logging ----
resource "google_storage_bucket" "archive" {
  name                        = "${var.project_id}-hub-log-archive"
  location                    = "US"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  versioning {
    enabled = true
  }
  retention_policy {
    retention_period = var.retention_seconds
    is_locked        = var.lock_retention
  }
}

resource "google_logging_organization_sink" "archive" {
  name             = "hub-archive"
  org_id           = var.org_id
  destination      = "storage.googleapis.com/${google_storage_bucket.archive.name}"
  include_children = true
  filter           = "logName:\"cloudaudit.googleapis.com\" OR logName:\"dns.googleapis.com\""
}

resource "google_storage_bucket_iam_member" "sink_writer" {
  bucket = google_storage_bucket.archive.name
  role   = "roles/storage.objectCreator"
  member = google_logging_organization_sink.archive.writer_identity
}

# ---- Identity: workforce federation to the enterprise IdP ----
resource "google_iam_workforce_pool" "corp" {
  workforce_pool_id = "corp-workforce"
  parent            = "organizations/${var.org_id}"
  location          = "global"
  session_duration  = "3600s"
}

resource "google_iam_workforce_pool_provider" "idp" {
  workforce_pool_id = google_iam_workforce_pool.corp.workforce_pool_id
  location          = "global"
  provider_id       = "corp-idp"
  attribute_mapping = {
    "google.subject" = "assertion.sub"
    "google.groups"  = "assertion.groups"
  }
  oidc {
    issuer_uri = var.idp_issuer_uri
    client_id  = var.idp_client_id
    web_sso_config {
      response_type               = "CODE"
      assertion_claims_behavior   = "ONLY_ID_TOKEN_CLAIMS"
    }
  }
}

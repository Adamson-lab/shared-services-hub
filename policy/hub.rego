# Guardrails evaluated in CI against `terraform show -json plan.out` via conftest.
package main

import rego.v1

resources[r] if { r := input.planned_values.root_module.resources[_] }

deny contains msg if {
  some r in resources
  r.type == "aws_s3_bucket"
  contains(r.name, "log_archive")
  not r.values.object_lock_enabled
  msg := sprintf("%s: log archive bucket must enable Object Lock (WORM)", [r.address])
}

deny contains msg if {
  some r in resources
  r.type == "aws_s3_bucket_object_lock_configuration"
  r.values.rule[0].default_retention[0].mode != "COMPLIANCE"
  msg := sprintf("%s: retention mode must be COMPLIANCE, not GOVERNANCE", [r.address])
}

deny contains msg if {
  some r in resources
  r.type == "aws_ec2_transit_gateway"
  r.values.default_route_table_association != "disable"
  msg := sprintf("%s: TGW default association must be disabled (segmentation)", [r.address])
}

deny contains msg if {
  some r in resources
  r.type == "aws_kms_key"
  not r.values.enable_key_rotation
  msg := sprintf("%s: KMS key rotation required", [r.address])
}

deny contains msg if {
  some r in resources
  r.type == "aws_ram_resource_share"
  r.values.allow_external_principals
  msg := sprintf("%s: RAM share must not allow external principals", [r.address])
}

# ---- Cross-cloud archive guardrails (warn until the irreversible lock is deliberately applied) ----
warn contains msg if {
  some r in resources
  r.type == "google_storage_bucket"
  not r.values.retention_policy[0].is_locked
  msg := sprintf("%s: GCS retention policy not locked yet (WORM not yet irreversible)", [r.address])
}

deny contains msg if {
  some r in resources
  r.type == "google_storage_bucket"
  count(r.values.retention_policy) == 0
  msg := sprintf("%s: GCS log archive must have a retention policy", [r.address])
}

deny contains msg if {
  some r in resources
  r.type == "ibm_cos_bucket"
  count(r.values.retention_rule) == 0
  msg := sprintf("%s: IBM COS archive must define retention_rule", [r.address])
}

warn contains msg if {
  some r in resources
  r.type == "azurerm_storage_account"
  r.values.immutability_policy[0].state != "Locked"
  msg := sprintf("%s: Azure immutability policy still Unlocked", [r.address])
}

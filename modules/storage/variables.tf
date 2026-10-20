variable "prefix" { type = string }
variable "common_tags" { type = map(string) }
variable "create_s3_bucket" { type = bool }
variable "s3_bucket_name" { type = string }
variable "s3_bucket_advanced_features" { type = bool }
variable "prereqs_force_destroy" { type = bool }

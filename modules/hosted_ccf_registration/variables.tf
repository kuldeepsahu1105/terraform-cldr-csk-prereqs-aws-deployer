variable "enabled" {
  type        = bool
  description = "Enable hosted CCF cloud-credential registration."
  default     = false
}

variable "ccf_url" {
  type        = string
  description = "Hosted CCF base URL."
  default     = ""
}

variable "ccf_domain" {
  type        = string
  description = "Hosted CCF domain or organization."
  default     = ""
}

variable "robot_access_key" {
  type        = string
  description = "Hosted CCF robot user access key."
  default     = ""
  sensitive   = true
}

variable "robot_secret_key" {
  type        = string
  description = "Hosted CCF robot user secret key."
  default     = ""
  sensitive   = true
}

variable "credential_name" {
  type        = string
  description = "Cloud credential name to register in hosted CCF."
  default     = ""
}

variable "aws_account_id" {
  type        = string
  description = "AWS account ID associated with the cloud credential."
  default     = ""
}

variable "aws_region" {
  type        = string
  description = "AWS region associated with the cloud credential."
  default     = ""
}

variable "aws_access_key_id" {
  type        = string
  description = "AWS access key ID registered with hosted CCF."
  default     = ""
  sensitive   = true
}

variable "aws_secret_access_key" {
  type        = string
  description = "AWS secret access key registered with hosted CCF."
  default     = ""
  sensitive   = true
}

variable "transport_mode" {
  type        = string
  description = "Registration transport: manual validates the handoff only; external invokes an operator-supplied executable."
  default     = "manual"
}

variable "transport_command" {
  type        = string
  description = "Absolute path to an operator-supplied transport executable. Required only for external transport."
  default     = ""
}

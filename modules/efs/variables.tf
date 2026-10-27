variable "prefix" { type = string }
variable "common_tags" { type = map(string) }
variable "create_efs" { type = bool }
variable "vpc_id" { type = string }
variable "vpc_cidr" { type = string }
variable "private_subnets" {
  type = map(object({
    id                = string
    name              = string
    availability_zone = string
  }))
}

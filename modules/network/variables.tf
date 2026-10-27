variable "prefix" { type = string }
variable "owner" { type = string }
variable "tags" { type = map(string) }
variable "vpc_name" { type = string }
variable "create_vpc" { type = bool }
variable "existing_vpc_id" { type = string }
variable "vpc_cidr" { type = string }
variable "private_subnet_name" { type = string }
variable "private_subnets" {
  type = list(object({
    name = string
    cidr = string
    az   = string
    tags = map(string)
  }))
}
variable "enable_private_subnet_internal_elb_tag" { type = bool }
variable "private_route_table_name" { type = string }
variable "create_public_subnet" { type = bool }
variable "enable_public_subnet_elb_tag" { type = bool }
variable "public_subnet_name" { type = string }
variable "public_subnets" {
  type = list(object({
    name = string
    cidr = string
    az   = string
    tags = map(string)
  }))
}
variable "public_route_table_name" { type = string }
variable "nat_gateway_name" { type = string }
variable "security_group_intra_name" { type = string }

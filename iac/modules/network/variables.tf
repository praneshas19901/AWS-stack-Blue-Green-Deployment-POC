variable "name" {
  type = string
}

variable "cidr_block" {
  type = string
}

variable "az_count" {
  description = "Number of availability zones to use."
  type        = number
  default     = 2
}

variable "nat_gateway_count" {
  description = "1 keeps the cost low. Use 2 for full AZ failover."
  type        = number
  default     = 2
}

variable "name" {
  type = string
}

variable "index_html_path" {
  description = "Path of the static maintenance page on disk."
  type        = string
}

variable "force_destroy" {
  description = "Delete the bucket and its objects on destroy."
  type        = bool
  default     = false
}

variable "error_html_path" {
  description = "Path of the error page on disk."
  type        = string
}

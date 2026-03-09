variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "ap-south-1"
}

variable "project" {
  description = "Project name prefix for all resources"
  type        = string
  default     = "distridns"
}

variable "instance_type" {
  description = "EC2 instance type for Vault"
  type        = string
  default     = "t2.micro"
}

variable "existing_key_name" {
  description = "Name of an existing AWS key pair to use"
  type        = string
  default     = "root"  # Change to "gpu" if you want to use the other key
}

variable "ssh_private_key_path" {
  description = "Path to your SSH private key (for Ansible)"
  type        = string
  default     = "/home/vallabh2909/aws-ec2-key/root.pem"
}

variable "allowed_cidr_blocks" {
  description = "CIDRs allowed to reach Vault port 8200"
  type        = list(string)
  default     = ["0.0.0.0/0"] # Lock this down to your VPC CIDR in production
}

variable "ssh_allowed_cidr" {
  description = "CIDRs allowed SSH access — restrict to your IP"
  type        = list(string)
  default     = ["0.0.0.0/0"] # Override with your IP: ["x.x.x.x/32"]
}

variable "vault_version" {
  description = "HashiCorp Vault version to install"
  type        = string
  default     = "1.21.1"
}

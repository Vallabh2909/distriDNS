terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# ── Use existing VPC + Subnets (created by vault-infra) ─────────────────────

data "aws_vpc" "main" {
  id = var.vpc_id
}

data "aws_subnet" "public" {
  count = 3
  id    = var.subnet_ids[count.index]
}

# ── Subnet lookup (map node AZ → subnet) ───────────────────────────────────

locals {
  az_to_subnet = {
    for s in data.aws_subnet.public :
    s.availability_zone => s.id
  }
}

# ── Security Group ──────────────────────────────────────────────────────────

resource "aws_security_group" "dns_nodes" {
  name        = "${var.project}-dns-nodes-sg"
  description = "DistriDNS cluster nodes"
  vpc_id      = data.aws_vpc.main.id

  # SSH
  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.ssh_allowed_cidr
  }

  # DNS (UDP + TCP)
  ingress {
    description = "DNS UDP"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = ["10.0.0.0/16"]
  }

  ingress {
    description = "DNS TCP"
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"]
  }

  # etcd client
  ingress {
    description = "etcd client"
    from_port   = 2379
    to_port     = 2379
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"]
  }

  # etcd peer
  ingress {
    description = "etcd peer"
    from_port   = 2380
    to_port     = 2380
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"]
  }

  # vDNS REST API
  ingress {
    description = "vDNS API"
    from_port   = 8000
    to_port     = 8000
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name    = "${var.project}-dns-nodes-sg"
    Project = var.project
  }
}

# ── Fedora CoreOS AMI ───────────────────────────────────────────────────────

data "aws_ami" "fcos" {
  most_recent = true
  owners      = ["125523088429"] # Fedora

  filter {
    name   = "name"
    values = ["fedora-coreos-*-x86_64"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ── Key Pair ────────────────────────────────────────────────────────────────

data "aws_key_pair" "existing" {
  key_name = var.existing_key_name
}

# ── EC2 Instances (DNS Nodes) ───────────────────────────────────────────────

resource "aws_instance" "dns_node" {
  count = var.cluster_size

  ami                    = data.aws_ami.fcos.id
  instance_type          = var.instance_type
  subnet_id              = local.az_to_subnet[var.node_azs[count.index]]
  vpc_security_group_ids = [aws_security_group.dns_nodes.id]
  key_name               = data.aws_key_pair.existing.key_name
  private_ip             = var.node_ips[count.index]

  user_data = file(var.ignition_files[count.index])

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 30
    delete_on_termination = true
    encrypted             = true
  }

  tags = {
    Name     = "${var.project}-node-${count.index + 1}"
    Project  = var.project
    Role     = "dns-node"
    EtcdName = "etcd-${count.index + 1}"
  }
}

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

# ── Shared VPC (10.0.0.0/16) ────────────────────────────────────────────────
# This VPC is shared by both Vault and the DistriDNS cluster.

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name    = "${var.project}-vpc"
    Project = var.project
  }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name    = "${var.project}-igw"
    Project = var.project
  }
}

# ── 3 Public Subnets (one per AZ) ───────────────────────────────────────────

resource "aws_subnet" "public" {
  count = 3

  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.${count.index + 1}.0/24"
  availability_zone       = "${var.aws_region}${["a", "b", "c"][count.index]}"
  map_public_ip_on_launch = true

  tags = {
    Name    = "${var.project}-public-${["a", "b", "c"][count.index]}"
    Project = var.project
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name    = "${var.project}-public-rt"
    Project = var.project
  }
}

resource "aws_route_table_association" "public" {
  count = 3

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# ── Vault Security Group ─────────────────────────────────────────────────────

resource "aws_security_group" "vault" {
  name        = "${var.project}-vault-sg"
  description = "Vault server security group"
  vpc_id      = aws_vpc.main.id

  # Vault HTTPS — from VPC + external
  ingress {
    description = "Vault HTTPS"
    from_port   = 8200
    to_port     = 8200
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  # SSH
  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.ssh_allowed_cidr
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name    = "${var.project}-vault-sg"
    Project = var.project
  }
}

# ── Key Pair ─────────────────────────────────────────────────────────────────

data "aws_key_pair" "existing" {
  key_name = var.existing_key_name
}

# ── Ubuntu AMI ───────────────────────────────────────────────────────────────

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ── Vault EC2 Instance (reserved IP: 10.0.1.5) ──────────────────────────────

resource "aws_instance" "vault" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public[0].id   # Subnet-A
  vpc_security_group_ids = [aws_security_group.vault.id]
  key_name               = data.aws_key_pair.existing.key_name
  private_ip             = "10.0.1.5"                 # Reserved IP

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    delete_on_termination = true
    encrypted             = true
  }

  tags = {
    Name    = "${var.project}-server"
    Project = var.project
    Role    = "vault"
  }
}

# ── Elastic IP ───────────────────────────────────────────────────────────────

resource "aws_eip" "vault" {
  instance = aws_instance.vault.id
  domain   = "vpc"

  tags = {
    Name    = "${var.project}-eip"
    Project = var.project
  }
}

# ── Ansible Inventory ────────────────────────────────────────────────────────

resource "local_file" "ansible_inventory" {
  content = templatefile("${path.module}/inventory.tpl", {
    vault_ip = aws_eip.vault.public_ip
    ssh_user = "ubuntu"
    ssh_key  = var.ssh_private_key_path
  })
  filename = "${path.module}/../ansible/inventory/hosts.ini"
}

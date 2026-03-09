output "vault_public_ip" {
  description = "Public IP of the Vault server"
  value       = aws_eip.vault.public_ip
}

output "vault_private_ip" {
  description = "Private IP of the Vault server (reserved)"
  value       = aws_instance.vault.private_ip
}

output "vault_url" {
  description = "Vault HTTPS endpoint (public)"
  value       = "https://${aws_eip.vault.public_ip}:8200"
}

output "vault_internal_url" {
  description = "Vault HTTPS endpoint (VPC internal — use this in dns-infra config.env)"
  value       = "https://${aws_instance.vault.private_ip}:8200"
}

output "ssh_command" {
  description = "SSH into the Vault server"
  value       = "ssh -i ${var.ssh_private_key_path} ubuntu@${aws_eip.vault.public_ip}"
}

output "instance_id" {
  description = "EC2 instance ID"
  value       = aws_instance.vault.id
}

# ── Shared VPC outputs (used by dns-infra) ───────────────────────────────────

output "vpc_id" {
  description = "Shared VPC ID — pass to dns-infra"
  value       = aws_vpc.main.id
}

output "subnet_ids" {
  description = "Public subnet IDs [a, b, c] — pass to dns-infra"
  value       = aws_subnet.public[*].id
}

output "security_group_id" {
  description = "Vault security group ID"
  value       = aws_security_group.vault.id
}

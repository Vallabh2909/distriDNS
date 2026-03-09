output "node_private_ips" {
  description = "Private IPs of DNS nodes"
  value       = aws_instance.dns_node[*].private_ip
}

output "node_public_ips" {
  description = "Public IPs of DNS nodes (for SSH)"
  value       = aws_instance.dns_node[*].public_ip
}

output "fcos_ami_id" {
  description = "Fedora CoreOS AMI used"
  value       = data.aws_ami.fcos.id
}

output "security_group_id" {
  description = "DNS nodes security group ID"
  value       = aws_security_group.dns_nodes.id
}

output "ssh_commands" {
  description = "SSH commands for each node"
  value = [
    for i, instance in aws_instance.dns_node :
    "ssh core@${instance.public_ip}  # node-${i + 1} (${instance.private_ip})"
  ]
}

output "etcd_cluster" {
  description = "etcd initial cluster string"
  value = join(",", [
    for i, ip in var.node_ips :
    "etcd-${i + 1}=https://${ip}:2380"
  ])
}

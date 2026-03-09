[vault]
vault-server ansible_host=${vault_ip} ansible_user=${ssh_user} ansible_ssh_private_key_file=${ssh_key}

[vault:vars]
ansible_ssh_common_args='-o StrictHostKeyChecking=no'

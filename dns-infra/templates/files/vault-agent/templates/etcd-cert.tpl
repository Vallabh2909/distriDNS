{{ with secret "pki_int/issue/etcd" "common_name=${NODE_NAME}.vdns.internal" "alt_names=etcd,localhost" "ip_sans=${ALL_IP_SANS}" }}
{{ .Data.certificate }}
{{ end }}

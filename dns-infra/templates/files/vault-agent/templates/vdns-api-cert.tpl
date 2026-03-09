{{ with secret "pki_int/issue/vdns-api" "common_name=vdns-api.vdns.internal" "alt_names=vdns-api,localhost" "ip_sans=127.0.0.1" }}
{{ .Data.certificate }}
{{ end }}

{{- with secret "pki_int/issue/coredns" "common_name=coredns.vdns.internal" "alt_names=coredns,localhost" "ip_sans=127.0.0.1" -}}
{{ .Data.private_key }}
{{- end }}

{{- /* True for true or "true". Omnistrate substitutes Terraform outputs
textually, then YAML-parses: unquoted true/false/numbers become typed, quoted
refs stay strings (and "false" is truthy in templates). */ -}}
{{- define "pavo.on" -}}
{{- if eq (toString .) "true" -}}true{{- end -}}
{{- end -}}

{{/* Omnistrate may pass booleans as strings; "false" is truthy in Helm. */}}
{{- define "pavo.on" -}}
{{- if eq (toString .) "true" }}true{{ end -}}
{{- end }}

{{/* observability.tf local.obs_sanitizer_enabled */}}
{{- define "pavo.sanitizerOn" -}}
{{- $o := .Values.observability -}}
{{- if and (include "pavo.on" $o.enabled) (include "pavo.on" $o.sanitizer.enabled) (ne $o.sanitizer.image "") }}true{{ end -}}
{{- end }}

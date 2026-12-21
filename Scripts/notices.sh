#!/bin/bash
set -euo pipefail
go list -deps -f '{{with .Module}}{{.Path}}|{{.Version}}|{{.Dir}}{{end}}' . | sort -u |
while IFS='|' read -r name version folder; do
    [[ -n "$version" ]] || continue
    printf '\n%s %s\nhttps://pkg.go.dev/%s@%s\n' "$name" "$version" "$name" "$version"
    for file in "$folder"/{LICENSE,LICENSE.md,LICENSE.txt,LICENSE-MIT,LICENCE,COPYING,NOTICE,PATENTS};do
        if [[ -f "$file" ]];then cat "$file"; printf '\n';fi
    done
done

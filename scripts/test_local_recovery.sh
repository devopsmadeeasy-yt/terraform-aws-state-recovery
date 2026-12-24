#!/usr/bin/env bash
# Offline rehearsal: simulate restoring a versioned remote object locally.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$root/main.tf" "$work/main.tf"
cd "$work"
terraform init -input=false -no-color
terraform apply -auto-approve -input=false -no-color
test "$(terraform state list)" = "terraform_data.demo"
cp terraform.tfstate good.tfstate
terraform state rm terraform_data.demo
test -z "$(terraform state list)"
cp terraform.tfstate broken.tfstate
set +e
terraform plan -detailed-exitcode -input=false -no-color
status=$?
set -e
test "$status" -eq 2
# Simulate copying known-good S3 version over the current state file.
cp good.tfstate terraform.tfstate
test "$(terraform state list)" = "terraform_data.demo"
terraform plan -detailed-exitcode -input=false -no-color
printf 'Offline recovery test passed.\n'

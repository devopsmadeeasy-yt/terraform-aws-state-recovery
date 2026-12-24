# DevOps Made Easy | Terraform on AWS - EP04: AWS State Recovery

**Real DevOps. Real Solutions. Real Fast.**

Recover a lost Terraform state mapping from S3 version history. This lab deliberately removes a built-in `terraform_data` resource from state, observes the proposed recreation, and restores the exact known-good snapshot as a new S3 version. The built-in resource does not provision any AWS infrastructure.

[EP02 - S3 Remote State](https://github.com/devopsmadeeasy-yt/terraform-aws-state) · [EP03 - State Locking](https://github.com/devopsmadeeasy-yt/terraform-aws-locking) · [Follow us on X](https://x.com/DevOpsMadeEz)

## Safety and prerequisites

- macOS or Linux, Terraform 1.10+, AWS CLI v2, Git, configured AWS profile.
- Reuse only the **private versioned disposable lab bucket** from EP02. Versioning must be Enabled. Do not use a production account or existing state key. Only the default Terraform workspace is used.
- Permissions: scoped S3 ListBucket, ListBucketVersions, GetBucketVersioning, GetObject, GetObjectVersion, PutObject for the dedicated demo prefix, and GetObject/PutObject/DeleteObject for the sibling lockfile. No state object deletion permission is needed. Bucket policy or SSE-KMS may require additional permissions; the example uses SSE-S3 like EP02.
- Run commands one block at a time in the same shell; stop if a command fails, output differs from expectations, or a value is missing. Do not blindly copy the commands into production. S3 API calls and storage may incur charges.
- State can contain secrets. The example itself is synthetic; never show real state in public or commit it. Direct S3 restoration does not acquire Terraform locking, so all writers **must** be stopped for the entire recovery, including CI, scheduled operations and teammates.

## 1. Prepare a fresh lab

```bash
cd ~
ORG=https://github.com/devopsmadeeasy-yt
git clone "$ORG/terraform-aws-state-recovery.git"
cd ~/terraform-aws-state-recovery

export AWS_PROFILE=dev
aws sts get-caller-identity
```

```bash
ACCOUNT_ID=$(aws sts get-caller-identity \
  --query Account --output text)
BUCKET="devops-made-easy-tfstate-${ACCOUNT_ID}"
REGION="us-west-2"
RUN=$(date +%Y%m%d-%H%M%S)
KEY="ep04-recovery/$RUN/terraform.tfstate"
```

Use your actual EP02 bucket name and region if customized. Confirm the identity and bucket owner match your intended lab account. Keep the new key and all variables in the current shell.

```bash
aws s3api get-bucket-versioning \
  --bucket "$BUCKET" --region "$REGION" \
  --expected-bucket-owner "$ACCOUNT_ID"

aws s3api list-object-versions \
  --bucket "$BUCKET" --region "$REGION" \
  --expected-bucket-owner "$ACCOUNT_ID" \
  --prefix "$KEY"
```

Verify Status is Enabled and that no versions, delete markers or lockfile versions exist under the fresh prefix. Stop on an AWS error. If the key or its lock already has history, choose a new run identifier and repeat the check. Wait until versioning is fully enabled before starting (see EP02).

## 2. Create a known-good state

Review [main.tf](main.tf) and [backend.tf](backend.tf). The backend has native S3 locking and encryption enabled; the resource is Terraform's built-in test resource, not a cloud service.

```bash
terraform init \
  -backend-config="bucket=$BUCKET" \
  -backend-config="region=$REGION" \
  -backend-config="key=$KEY"

terraform workspace show
terraform plan
terraform apply
```

Only approve the apply when it proposes exactly one `terraform_data.demo` creation and no other change. The workspace must be `default`. If not, stop.

```bash
terraform state list
# terraform_data.demo

GOOD_VERSION=$(aws s3api head-object \
  --bucket "$BUCKET" --key "$KEY" \
  --region "$REGION" \
  --expected-bucket-owner "$ACCOUNT_ID" \
  --query VersionId --output text)
printf '%s\n' "$GOOD_VERSION"
```

Verify the state list contains exactly `terraform_data.demo`; the saved version ID must be present, not None, null or empty. Do not continue if it is missing.

## 3. Simulate a lost mapping (lab only)

```bash
terraform state rm terraform_data.demo
terraform state list

terraform plan

# Expected:
# Plan: 1 to add, 0 to change, 0 to destroy.
```

Do not apply the proposed recreation. In real infrastructure, removing a mapping from state generally leaves the actual remote object behind, and blindly applying can create duplicate resources or fail. This demo has no remote managed object at all.

```bash
QUERY="Versions[?Key=='$KEY']"
aws s3api list-object-versions \
  --bucket "$BUCKET" --prefix "$KEY" \
  --region "$REGION" \
  --expected-bucket-owner "$ACCOUNT_ID" \
  --query "$QUERY.[VersionId,IsLatest,LastModified]" \
  --output table
```

The query deliberately filters the exact key to exclude historical lockfile versions. Confirm the known-good ID is present and the new version is marked latest. The previous version is not necessarily correct in production.

## 4. Freeze writers and recover the snapshot

Verify no Terraform operations are active; pause any pipelines and other operators. Keep them paused throughout backup, restoration and verification, not just at the moment of writing.

```bash
aws s3api list-objects-v2 \
  --bucket "$BUCKET" --region "$REGION" \
  --expected-bucket-owner "$ACCOUNT_ID" \
  --prefix "$KEY.tflock" \
  --query 'Contents[].Key'
```

Expected: no current lock object. Absence of a lock alone is not sufficient proof that no other process can write. If a lock exists or coordination is incomplete, stop.

```bash
umask 077
BACKUP=$(mktemp -d)
terraform state pull > "$BACKUP/current.tfstate"

aws s3api get-object \
  --bucket "$BUCKET" --key "$KEY" \
  --region "$REGION" \
  --expected-bucket-owner "$ACCOUNT_ID" \
  --version-id "$GOOD_VERSION" \
  "$BACKUP/good.tfstate"
```

The temporary directory is private. Verify both commands succeeded and the files are nonempty. Do not restore an empty or partial file. `terraform state pull` is a Terraform-formatted backup of the current remote state; the raw S3 current version stays preserved separately.

```bash
terraform show "$BACKUP/good.tfstate"

# Expected:
# terraform_data.demo
# input = "DevOps Made Easy"
```

The known-good snapshot should contain the expected demo mapping and value. Review privately. Before the write, recheck that there are no active writers, the version list has not changed unexpectedly, and the configured bucket/key/workspace are exactly the disposable lab. In production compare lineage, serial, configuration and actual infrastructure with your incident owner; this example deliberately restores an earlier serial and is not a general-purpose rollback command.

```bash
aws s3api put-object \
  --bucket "$BUCKET" --key "$KEY" \
  --region "$REGION" \
  --expected-bucket-owner "$ACCOUNT_ID" \
  --body "$BACKUP/good.tfstate" \
  --server-side-encryption AES256
```

The upload creates a **new current version** without permanently deleting any existing version. Confirm a new VersionId is returned. The command explicitly uses SSE-S3 for the EP02 bucket; on a bucket requiring a different encryption policy, stop and use its approved encryption configuration. Direct S3 writes bypass Terraform's serial, lineage and lock protections. Never use this approach against active or unreviewed state.

## 5. Verify the recovery

```bash
terraform state list
# terraform_data.demo

terraform plan
# No changes.
```

Expected: the resource mapping returns and the plan reports no changes. List the S3 versions again (step 3) to verify the new current version and retained history. Do not resume other writers until the result is verified.

No AWS managed resources were created by the demo. If retiring the lab, do so intentionally; versioned snapshots may incur storage costs. Keep private backups according to your retention policy and remove them securely when no longer needed.

## Production lesson

Restoring a state snapshot does not roll back actual infrastructure. For a missing mapping to a still-existing resource, a reviewed import may be safer. For state corruption, freeze writers, preserve all snapshots, identify a proven recovery point, reconcile infrastructure/configuration and review a plan. Never use `-lock=false` or `terraform state push -force` as a routine recovery shortcut.

CI validates the configuration and rehearses the break/restore/verify flow locally using a temporary directory. It does **not** write to a real S3 bucket or claim to validate an AWS-backed restore.

References: [S3 previous-version restoration](https://docs.aws.amazon.com/AmazonS3/latest/userguide/RestoringPreviousVersions.html) · [Terraform state push safeguards](https://developer.hashicorp.com/terraform/cli/commands/state/push) · [S3 backend](https://developer.hashicorp.com/terraform/language/backend/s3).

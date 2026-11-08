# Bastion bootstrap

The bastion receives compressed user data containing the CSK installer
prerequisites and, by default, the CCF DNS toolkit. The EC2 user-data limit is
16 KiB after Base64 decoding; the module rejects a larger compressed payload.

When SSH is enabled, `bastion_ready` waits for cloud-init before checking or
installing the AWS CLI. A nonzero cloud-init status now fails the provisioner
instead of allowing a later successful AWS CLI check to mask it. SSM-only
bastions do not run this SSH readiness check. Inspect cloud-init logs and
`/var/log/csk-bastion-userdata.log` on the instance to diagnose bootstrap
failures.

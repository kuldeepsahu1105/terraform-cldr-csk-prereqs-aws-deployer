# Bastion bootstrap

The bastion receives compressed user data containing the CSK installer
prerequisites and, by default, the CCF DNS toolkit. The EC2 user-data limit is
16 KiB after Base64 decoding; the module rejects a larger compressed payload.

Cloud-init installs AWS CLI v2 and records each bootstrap step in
`/var/log/csk-bastion-userdata.log`. When SSH is enabled, `bastion_ready` waits
for cloud-init, installs AWS CLI v2 if it is still missing (including on
existing bastions), and verifies `aws --version`. The fallback installer logs
each command and retries transient download failures. SSM-only bastions do not
run this SSH readiness check. Inspect cloud-init status and the bootstrap log
on the instance to diagnose failures.

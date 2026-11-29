# Bastion bootstrap

## Table of contents

- [Bastion preservation](#bastion-preservation)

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

Python packages are installed through `/opt/csk-venv/bin/pip`, supplied by
`python3-venv`. System preparation explicitly installs `make` and verifies
`make --version`; installer execution must not depend on recommended compiler
packages supplying it indirectly. Existing bastions do not rerun user data:
install only the missing prerequisite with
`sudo apt-get install -y --no-install-recommends make`, then verify
`make --version` before resuming the installer. No bastion replacement or
full bootstrap replay is required.
System preparation does not install global `python3-pip` or
recommended packages, avoiding the compiler/development toolchain pulled in
by global pip's recommendations. Docker, Kubernetes and Caddy repositories
are registered together before one shared metadata refresh. Only an image
missing CA certificates, curl or gpg needs an additional seed refresh.
Docker, Podman, Ansible, AWS CLI and the other installer tools remain installed.
The initial Ubuntu metadata refresh and CA/curl/gpg install are skipped when those
repository prerequisites are already installed. All bootstrap APT installs
disable recommended packages; mandatory package dependencies are still installed.
Podman uses Ubuntu's Universe repository, with explicit runtime helpers for
networking/DNS, rootless user mappings and storage (`netavark`, `aardvark-dns`,
`uidmap`, `slirp4netns`, `fuse-overlayfs`). Recommended Buildah/CRIU utilities
and their development/checkpoint dependencies are not requested.
Package installation is noninteractive; no OS upgrade is run.
APT requests use 30-second HTTP/HTTPS inactivity timeouts, two acquisition
retries and a 300-second package-lock wait. Active dpkg transactions are not
killed by an overall command deadline, and failed repository refreshes stop
bootstrap instead of pretending the metadata is fresh.
Cold hosts still download required runtime packages, so this does not guarantee
a fixed provisioning duration or change an existing bastion's user data.
The combined repository refresh requires every configured index to succeed
before recording APT's `update-success-stamp`. The E2E LDAP installer can reuse
that fresh metadata instead of immediately refreshing the same repositories.
Ansible Core and netaddr share one pip transaction; all required Ansible
collections share one dependency-resolution/install transaction.

## Bastion preservation

The bastion is the deployment's persistent entry point, not a disposable host.
AMI lookup selects the newest matching image for **first creation only**.
Terraform ignores subsequent AMI and user-data changes on an existing instance;
publishing another matching Ubuntu image or bootstrap revision does not schedule
an AMI replacement or reboot. New hosts default to Ubuntu 26.04 with its default
Python venv and compatible Ansible Core; explicit Ubuntu 24.04 selections retain
the previous Ansible pin.
Other changes that would replace the instance, including taint or subnet/key
changes, fail Terraform planning because `prevent_destroy` is always enabled.
There is no automatic replacement or auto-approval bypass.

EC2 API termination protection is enabled and the root volume is retained on
termination. These settings are applied in place to existing instances by a
reviewed normal apply; updating source alone does not protect a running host.
The guards do not restore an already terminated instance or deleted volume.

Ordinary Terraform destroy is also blocked while this protection is present.
Intentional host replacement or full teardown requires a separate maintenance
procedure: verify off-host backups of the installer workspace, cluster state and
keys, and all host-local service data, then explicitly review protection removal.
Never delete Terraform state or automatically clear the protections on failure.
Removing a resource block also removes its Terraform lifecycle guard, so retain
the module configuration; API termination protection is an additional safeguard,
not a substitute for controlled access and backups.

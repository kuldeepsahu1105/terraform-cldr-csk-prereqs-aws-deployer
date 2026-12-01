#!/usr/bin/env python3
"""Preview or delete prefix-owned AWS resources without Terraform state."""

import argparse
import json
import os
import re
import subprocess
import sys
import time


class CleanupError(RuntimeError):
    pass


class AWS:
    def __init__(self, region, profile=None):
        self.options = ["--region", region, "--output", "json", "--no-cli-pager"]
        if profile:
            self.options += ["--profile", profile]

    def call(self, service, operation, *, absent=(), waiter=None, **params):
        command = ["aws", service, operation, *self.options]
        if waiter:
            command = ["aws", service, operation, waiter, *self.options]
        for key, value in params.items():
            command.append("--" + key.replace("_", "-"))
            if isinstance(value, bool):
                if not value:
                    command[-1] = "--no-" + key.replace("_", "-")
            elif isinstance(value, (dict, list)):
                command.append(json.dumps(value))
            else:
                command.append(str(value))
        for attempt in range(8):
            result = subprocess.run(
                command, capture_output=True, text=True,
                env={**os.environ, "AWS_PAGER": "", "AWS_CLI_AUTO_PROMPT": "off"},
            )
            if result.returncode == 0:
                return json.loads(result.stdout) if result.stdout.strip() else {}
            match = re.search(r"\(([^)]+)\) when calling", result.stderr)
            code = match.group(1) if match else ""
            if code in absent:
                return {}
            if code in {
                "DependencyViolation", "DeleteConflict", "ResourceInUse",
                "ResourceInUseException", "InvalidGroup.InUse", "FileSystemInUse",
            } and attempt < 7:
                print(f"Waiting for dependency: {service} {operation}", file=sys.stderr)
                time.sleep(min(2 ** attempt, 20))
                continue
            raise CleanupError(f"{service} {operation}: {result.stderr.strip()}")
        raise AssertionError("unreachable")


def named(prefix, name):
    return name.startswith((prefix + "-", "ccf-restricted-" + prefix + "-"))


def tags_dict(tags):
    return {tag["Key"]: tag["Value"] for tag in tags or []}


def owned(prefix, item, name=""):
    tags = tags_dict(item.get("Tags", []))
    return (
        named(prefix, name) or named(prefix, tags.get("Name", ""))
        or any(
            key.startswith("kubernetes.io/cluster/")
            and named(prefix, key.removeprefix("kubernetes.io/cluster/"))
            and value == "owned"
            for key, value in tags.items()
        )
        or any(named(prefix, tags.get(key, "")) for key in
               ("elbv2.k8s.aws/cluster", "eks:cluster-name"))
    )


class Cleanup:
    def __init__(self, aws, prefix, region):
        self.aws, self.prefix, self.region = aws, prefix, region
        self.steps = []

    def add(self, phase, kind, identifier, **params):
        self.steps.append((phase, kind, identifier, params))

    def list(self, service, operation, key, **params):
        return self.aws.call(service, operation, **params).get(key, [])

    def wait_empty(self, service, operation, key, **params):
        deadline = time.monotonic() + 1200
        while self.list(service, operation, key, **params):
            if time.monotonic() >= deadline:
                raise CleanupError(f"Timed out waiting for {service} {operation}: {params}")
            time.sleep(10)

    def discover(self, caller_arn):
        p = self.prefix
        all_instances = [
            instance
            for reservation in self.list("ec2", "describe-instances", "Reservations")
            for instance in reservation["Instances"]
            if instance["State"]["Name"] != "terminated"
        ]
        instances = [instance for instance in all_instances if owned(p, instance)]
        instance_ids = {item["InstanceId"] for item in instances}

        for group in self.list("autoscaling", "describe-auto-scaling-groups", "AutoScalingGroups"):
            if owned(p, group, group["AutoScalingGroupName"]):
                self.add(10, "asg", group["AutoScalingGroupName"])
                instance_ids.update(item["InstanceId"] for item in group["Instances"])
            elif instance_ids.intersection(item["InstanceId"] for item in group["Instances"]):
                raise CleanupError("Selected instance belongs to an unselected Auto Scaling group: "
                                   + group["AutoScalingGroupName"])
        for config in self.list("autoscaling", "describe-launch-configurations", "LaunchConfigurations"):
            if named(p, config["LaunchConfigurationName"]):
                self.add(135, "launch-configuration", config["LaunchConfigurationName"])
        if instance_ids:
            self.add(20, "instances", ",".join(sorted(instance_ids)), ids=sorted(instance_ids))

        for service, key, name_key, id_key, kind in [
            ("elbv2", "LoadBalancers", "LoadBalancerName", "LoadBalancerArn", "elb"),
            ("elb", "LoadBalancerDescriptions", "LoadBalancerName", "LoadBalancerName", "classic-elb"),
        ]:
            for item in self.list(service, "describe-load-balancers", key):
                identifier = item[id_key]
                tag_params = {"resource_arns": [identifier]} if service == "elbv2" else {
                    "load_balancer_names": [identifier]}
                tag_key = "TagDescriptions"
                item["Tags"] = self.list(service, "describe-tags", tag_key, **tag_params)[0]["Tags"]
                if owned(p, item, item[name_key]):
                    self.add(30, kind, identifier)
        for item in self.list("elbv2", "describe-target-groups", "TargetGroups"):
            item["Tags"] = self.list(
                "elbv2", "describe-tags", "TagDescriptions",
                resource_arns=[item["TargetGroupArn"]],
            )[0]["Tags"]
            if owned(p, item, item["TargetGroupName"]):
                self.add(40, "target-group", item["TargetGroupArn"])

        for fs in self.list("efs", "describe-file-systems", "FileSystems"):
            if owned(p, fs):
                self.add(50, "efs", fs["FileSystemId"])
        for cert in self.list("acm", "list-certificates", "CertificateSummaryList"):
            arn = cert["CertificateArn"]
            tags = self.list("acm", "list-tags-for-certificate", "Tags", certificate_arn=arn)
            if owned(p, {"Tags": tags}):
                self.add(60, "certificate", arn)

        for bucket in self.list("s3api", "list-buckets", "Buckets"):
            if named(p, bucket["Name"]):
                location = self.aws.call(
                    "s3api", "get-bucket-location", bucket=bucket["Name"]
                ).get("LocationConstraint") or "us-east-1"
                if location == "EU":
                    location = "eu-west-1"
                if location == self.region:
                    self.add(70, "bucket", bucket["Name"])

        self.discover_dns()
        volume_ids = {
            mapping["Ebs"]["VolumeId"]
            for instance in all_instances if instance["InstanceId"] in instance_ids
            for mapping in instance.get("BlockDeviceMappings", []) if "Ebs" in mapping
        }
        eni_ids = {
            interface["NetworkInterfaceId"]
            for instance in all_instances if instance["InstanceId"] in instance_ids
            for interface in instance.get("NetworkInterfaces", [])
        }
        self.discover_network(instance_ids, volume_ids, eni_ids)
        self.discover_iam(caller_arn, all_instances, instance_ids)
        self.steps.sort(key=lambda step: step[0])

    def discover_dns(self):
        zones = self.list("route53", "list-hosted-zones", "HostedZones")
        selected = []
        for zone in zones:
            if not zone["Name"].startswith(self.prefix + "."):
                continue
            zone_id = zone["Id"].split("/")[-1]
            tags = self.aws.call(
                "route53", "list-tags-for-resource", resource_type="hostedzone",
                resource_id=zone_id,
            )["ResourceTagSet"].get("Tags", [])
            if tags_dict(tags).get("Name", "").rstrip(".") == zone["Name"].rstrip("."):
                selected.append(zone)
                self.add(80, "zone", zone_id)
        for child in selected:
            if child["Config"]["PrivateZone"]:
                continue
            details = self.aws.call("route53", "get-hosted-zone", id=child["Id"])
            servers = {name.rstrip(".").lower() for name in
                       details["DelegationSet"]["NameServers"]}
            parent_name = child["Name"].split(".", 1)[1]
            if not any(z["Name"] == parent_name and not z["Config"]["PrivateZone"] for z in zones):
                print(f"WARNING: Parent zone for {child['Name']} is not in this account; "
                      "remove its delegation separately.", file=sys.stderr)
            for parent in zones:
                if parent["Name"] != parent_name or parent["Config"]["PrivateZone"]:
                    continue
                for record in self.list(
                    "route53", "list-resource-record-sets", "ResourceRecordSets",
                    hosted_zone_id=parent["Id"],
                ):
                    if record["Name"] == child["Name"] and record["Type"] == "NS":
                        values = {r["Value"].rstrip(".").lower()
                                  for r in record.get("ResourceRecords", [])}
                        if values == servers:
                            self.add(75, "delegation", parent["Id"], record=record)

    def discover_network(self, instance_ids, volume_ids=(), eni_ids=()):
        p = self.prefix
        definitions = [
            ("describe-vpc-endpoints", "VpcEndpoints", "VpcEndpointId", "endpoint", 90),
            ("describe-nat-gateways", "NatGateways", "NatGatewayId", "nat", 100),
            ("describe-addresses", "Addresses", "AllocationId", "eip", 110),
            ("describe-network-interfaces", "NetworkInterfaces", "NetworkInterfaceId", "eni", 120),
            ("describe-volumes", "Volumes", "VolumeId", "volume", 125),
            ("describe-key-pairs", "KeyPairs", "KeyName", "key", 130),
            ("describe-launch-templates", "LaunchTemplates", "LaunchTemplateId", "template", 135),
            ("describe-security-groups", "SecurityGroups", "GroupId", "sg", 140),
            ("describe-route-tables", "RouteTables", "RouteTableId", "route-table", 150),
            ("describe-network-acls", "NetworkAcls", "NetworkAclId", "acl", 165),
            ("describe-subnets", "Subnets", "SubnetId", "subnet", 160),
            ("describe-internet-gateways", "InternetGateways", "InternetGatewayId", "igw", 170),
            ("describe-vpcs", "Vpcs", "VpcId", "vpc", 180),
        ]
        groups = []
        for operation, key, id_key, kind, phase in definitions:
            for item in self.list("ec2", operation, key):
                related = ((kind == "volume" and item[id_key] in volume_ids)
                           or (kind == "eni" and item[id_key] in eni_ids))
                if not related and not owned(p, item, item.get("KeyName", item.get("LaunchTemplateName", ""))):
                    continue
                if kind == "nat" and item["State"] == "deleted":
                    continue
                if kind == "sg" and item["GroupName"] == "default":
                    continue
                if kind == "acl" and item["IsDefault"]:
                    continue
                if kind == "vpc" and item.get("IsDefault"):
                    raise CleanupError("Refusing to delete the default VPC")
                if kind == "route-table" and any(a.get("Main") for a in item["Associations"]):
                    continue
                if kind == "eni" and item.get("RequesterManaged"):
                    continue
                attachments = item.get("Attachments", []) if kind == "volume" else (
                    [item["Attachment"]] if kind == "eni" and item.get("Attachment") else []
                )
                if any(a.get("InstanceId") not in instance_ids for a in attachments):
                    raise CleanupError(f"Selected {kind} is attached outside the selected instances: "
                                       + item[id_key])
                self.add(phase, kind, item[id_key], item=item)
                if kind == "sg":
                    groups.append(item)
        # Revoke rules in every selected SG before deleting any selected SG.
        for group in groups:
            self.add(138, "sg-rules", group["GroupId"], item=group)
        selected_enis = {
            identifier for _, kind, identifier, _ in self.steps if kind == "eni"
        }
        for _, kind, identifier, params in self.steps:
            if kind == "eip":
                interface = params["item"].get("NetworkInterfaceId")
                if (interface and interface not in selected_enis
                        and params["item"].get("InstanceId") not in instance_ids):
                    # NAT-owned EIPs have requester-managed ENIs, released by deleting the NAT.
                    nats = [data["item"] for _, resource, _, data in self.steps if resource == "nat"]
                    if not any(identifier == address.get("AllocationId")
                               for nat in nats for address in nat.get("NatGatewayAddresses", [])):
                        raise CleanupError("Selected EIP is attached outside selected resources: " + identifier)

    def discover_iam(self, caller_arn, instances, instance_ids):
        selected = {}
        for kind, plural, name_key in [
            ("user", "Users", "UserName"),
            ("group", "Groups", "GroupName"),
            ("role", "Roles", "RoleName"),
            ("instance-profile", "InstanceProfiles", "InstanceProfileName"),
            ("policy", "Policies", "PolicyName"),
        ]:
            params = {"scope": "Local"} if kind == "policy" else {}
            items = self.list("iam", "list-" + plural_to_operation(plural), plural, **params)
            selected[kind] = [item for item in items if named(self.prefix, item[name_key])]
        users = {u["UserName"] for u in selected["user"]}
        groups = {g["GroupName"] for g in selected["group"]}
        roles = {r["RoleName"] for r in selected["role"]}
        profiles = {r["InstanceProfileName"] for r in selected["instance-profile"]}
        if any(caller_arn.endswith(":user/" + u) or caller_arn.endswith("/" + u)
               for u in users) or any(":assumed-role/" + r + "/" in caller_arn for r in roles):
            raise CleanupError("Use an independent provisioning/admin identity, not a selected user/role")
        for profile in selected["instance-profile"]:
            profile = self.aws.call(
                "iam", "get-instance-profile", instance_profile_name=profile["InstanceProfileName"]
            )["InstanceProfile"]
            if any(role["RoleName"] not in roles for role in profile["Roles"]):
                raise CleanupError("Selected profile contains an unselected role: "
                                   + profile["InstanceProfileName"])
            if any(instance.get("IamInstanceProfile", {}).get("Arn") == profile["Arn"]
                   and instance["InstanceId"] not in instance_ids for instance in instances):
                raise CleanupError("Selected profile is used by an unselected instance")
            self.add(200, "profile", profile["InstanceProfileName"])
        for role in selected["role"]:
            for profile in self.list(
                "iam", "list-instance-profiles-for-role", "InstanceProfiles", role_name=role["RoleName"]
            ):
                if profile["InstanceProfileName"] not in profiles:
                    raise CleanupError("Selected role is used by an unselected instance profile")
            if role["Path"].startswith("/aws-service-role/"):
                raise CleanupError("Refusing service-linked role: " + role["RoleName"])
            self.add(210, "role", role["RoleName"])
        for user in selected["user"]:
            if self.list("iam", "list-mfa-devices", "MFADevices", user_name=user["UserName"]):
                raise CleanupError("Remove MFA devices manually before deleting user: " + user["UserName"])
            self.add(220, "user", user["UserName"])
        for group in selected["group"]:
            members = self.list("iam", "get-group", "Users", group_name=group["GroupName"])
            if any(user["UserName"] not in users for user in members):
                raise CleanupError("Selected IAM group has unselected users: " + group["GroupName"])
            self.add(225, "group", group["GroupName"])
        for policy in selected["policy"]:
            entities = self.aws.call("iam", "list-entities-for-policy", policy_arn=policy["Arn"])
            if (any(g["GroupName"] not in groups for g in entities.get("PolicyGroups", []))
                    or any(u["UserName"] not in users for u in entities.get("PolicyUsers", []))
                    or any(r["RoleName"] not in roles for r in entities.get("PolicyRoles", []))):
                raise CleanupError("Policy is attached outside the selected prefix: " + policy["Arn"])
            # Permissions-boundary usage must be removed manually, never from unrelated identities.
            boundaries = self.aws.call(
                "iam", "list-entities-for-policy", policy_arn=policy["Arn"],
                policy_usage_filter="PermissionsBoundary",
            )
            if any(boundaries.get(key) for key in ("PolicyUsers", "PolicyRoles", "PolicyGroups")):
                raise CleanupError("Policy is used as a permissions boundary: " + policy["Arn"])
            self.add(230, "policy", policy["Arn"])

    def delete_bucket(self, name):
        if self.aws.call(
            "s3api", "get-bucket-versioning", bucket=name
        ).get("MFADelete") == "Enabled":
            raise CleanupError("MFA Delete enabled; remove the bucket manually: " + name)
        for upload in self.list("s3api", "list-multipart-uploads", "Uploads", bucket=name):
            self.aws.call("s3api", "abort-multipart-upload", bucket=name,
                          key=upload["Key"], upload_id=upload["UploadId"])
        # Fetch one batch repeatedly: never paginate through a collection being mutated.
        while True:
            page = self.aws.call("s3api", "list-object-versions", bucket=name, max_keys=1000,
                                 no_paginate=True)
            objects = [{"Key": obj["Key"], "VersionId": obj["VersionId"]}
                       for key in ("Versions", "DeleteMarkers") for obj in page.get(key, [])]
            if not objects:
                break
            self.delete_objects(name, objects)
        while True:
            objects = [{"Key": obj["Key"]} for obj in self.aws.call(
                "s3api", "list-objects-v2", bucket=name, max_keys=1000, no_paginate=True
            ).get("Contents", [])]
            if not objects:
                break
            self.delete_objects(name, objects)
        self.aws.call("s3api", "delete-bucket", bucket=name)

    def delete_objects(self, bucket, objects):
        for offset in range(0, len(objects), 1000):
            result = self.aws.call(
                "s3api", "delete-objects", bucket=bucket,
                delete={"Objects": objects[offset:offset + 1000], "Quiet": True},
            )
            if result.get("Errors"):
                raise CleanupError("S3 object deletion failed: " + json.dumps(result["Errors"]))

    def delete_zone(self, zone_id):
        zone = self.aws.call("route53", "get-hosted-zone", id=zone_id)["HostedZone"]
        records = self.list(
            "route53", "list-resource-record-sets", "ResourceRecordSets", hosted_zone_id=zone_id
        )
        records = [r for r in records
                   if not (r["Name"] == zone["Name"] and r["Type"] in ("SOA", "NS"))]
        # Route 53's batch limit counts resource record values, so submit individually.
        for record in records:
            self.aws.call("route53", "change-resource-record-sets", hosted_zone_id=zone_id,
                          change_batch={"Changes": [{"Action": "DELETE", "ResourceRecordSet": record}]})
        self.aws.call("route53", "delete-hosted-zone", id=zone_id)

    def delete_identity(self, kind, name):
        if kind == "profile":
            profile = self.aws.call(
                "iam", "get-instance-profile", instance_profile_name=name
            )["InstanceProfile"]
            for role in profile["Roles"]:
                self.aws.call("iam", "remove-role-from-instance-profile",
                              instance_profile_name=name, role_name=role["RoleName"])
            self.aws.call("iam", "delete-instance-profile", instance_profile_name=name)
            return
        if kind == "policy":
            for version in self.list(
                "iam", "list-policy-versions", "Versions", policy_arn=name
            ):
                if not version["IsDefaultVersion"]:
                    self.aws.call("iam", "delete-policy-version",
                                  policy_arn=name, version_id=version["VersionId"])
            self.aws.call("iam", "delete-policy", policy_arn=name)
            return
        params = {kind + "_name": name}
        if kind in ("user", "role"):
            details = self.aws.call("iam", "get-" + kind, **params)[kind.title()]
            if details.get("PermissionsBoundary"):
                self.aws.call("iam", f"delete-{kind}-permissions-boundary", **params)
        for policy in self.list("iam", f"list-attached-{kind}-policies", "AttachedPolicies", **params):
            self.aws.call("iam", f"detach-{kind}-policy", **params, policy_arn=policy["PolicyArn"])
        for policy in self.list("iam", f"list-{kind}-policies", "PolicyNames", **params):
            self.aws.call("iam", f"delete-{kind}-policy", **params, policy_name=policy)
        if kind == "user":
            for group in self.list("iam", "list-groups-for-user", "Groups", **params):
                self.aws.call("iam", "remove-user-from-group", **params, group_name=group["GroupName"])
            for operation, key, id_key, delete_op, arg in [
                ("list-access-keys", "AccessKeyMetadata", "AccessKeyId", "delete-access-key", "access_key_id"),
                ("list-signing-certificates", "Certificates", "CertificateId", "delete-signing-certificate", "certificate_id"),
                ("list-ssh-public-keys", "SSHPublicKeys", "SSHPublicKeyId", "delete-ssh-public-key", "ssh_public_key_id"),
                ("list-service-specific-credentials", "ServiceSpecificCredentials", "ServiceSpecificCredentialId",
                 "delete-service-specific-credential", "service_specific_credential_id"),
            ]:
                for credential in self.list("iam", operation, key, **params):
                    self.aws.call("iam", delete_op, **params, **{arg: credential[id_key]})
            devices = self.list("iam", "list-mfa-devices", "MFADevices", **params)
            if devices:
                raise CleanupError("Remove MFA devices manually before deleting user: " + name)
            self.aws.call("iam", "delete-login-profile", **params, absent=("NoSuchEntity",))
        self.aws.call("iam", "delete-" + kind, **params)

    def execute_step(self, kind, identifier, params):
        a = self.aws
        item = params.get("item", {})
        if kind in ("profile", "policy", "user", "role", "group"):
            self.delete_identity(kind, identifier)
        elif kind == "bucket":
            self.delete_bucket(identifier)
        elif kind == "zone":
            self.delete_zone(identifier)
        elif kind == "delegation":
            a.call("route53", "change-resource-record-sets", hosted_zone_id=identifier,
                   change_batch={"Changes": [{"Action": "DELETE", "ResourceRecordSet": params["record"]}]})
        elif kind == "asg":
            a.call("autoscaling", "delete-auto-scaling-group",
                   auto_scaling_group_name=identifier, force_delete=True)
            self.wait_empty("autoscaling", "describe-auto-scaling-groups", "AutoScalingGroups",
                            auto_scaling_group_names=[identifier])
        elif kind == "instances":
            ids = params["ids"]
            active = [i["InstanceId"] for r in self.list(
                "ec2", "describe-instances", "Reservations", instance_ids=ids
            ) for i in r["Instances"] if i["State"]["Name"] not in ("terminated", "shutting-down")]
            if active:
                a.call("ec2", "terminate-instances", instance_ids=active)
            a.call("ec2", "wait", waiter="instance-terminated", instance_ids=ids)
        elif kind == "efs":
            for ap in self.list("efs", "describe-access-points", "AccessPoints", file_system_id=identifier):
                a.call("efs", "delete-access-point", access_point_id=ap["AccessPointId"])
            for target in self.list("efs", "describe-mount-targets", "MountTargets", file_system_id=identifier):
                a.call("efs", "delete-mount-target", mount_target_id=target["MountTargetId"])
            self.wait_empty("efs", "describe-mount-targets", "MountTargets", file_system_id=identifier)
            a.call("efs", "delete-file-system", file_system_id=identifier)
        elif kind in ("elb", "classic-elb"):
            service = "elbv2" if kind == "elb" else "elb"
            argument = {"load_balancer_arn": identifier} if kind == "elb" else {"load_balancer_name": identifier}
            a.call(service, "delete-load-balancer", **argument)
            if kind == "elb":
                a.call("elbv2", "wait", waiter="load-balancers-deleted", load_balancer_arns=[identifier])
        elif kind == "target-group":
            a.call("elbv2", "delete-target-group", target_group_arn=identifier)
        elif kind == "launch-configuration":
            a.call("autoscaling", "delete-launch-configuration", launch_configuration_name=identifier)
        elif kind == "certificate":
            a.call("acm", "delete-certificate", certificate_arn=identifier)
        elif kind == "nat":
            a.call("ec2", "delete-nat-gateway", nat_gateway_id=identifier)
            a.call("ec2", "wait", waiter="nat-gateway-deleted", nat_gateway_ids=[identifier])
        elif kind == "eip":
            current = self.list("ec2", "describe-addresses", "Addresses", allocation_ids=[identifier])[0]
            if current.get("AssociationId"):
                a.call("ec2", "disassociate-address", association_id=current["AssociationId"])
            a.call("ec2", "release-address", allocation_id=identifier)
        elif kind == "sg-rules":
            for direction, key in [("ingress", "IpPermissions"), ("egress", "IpPermissionsEgress")]:
                if item.get(key):
                    a.call("ec2", "revoke-security-group-" + direction,
                           group_id=identifier, ip_permissions=item[key])
        elif kind == "route-table":
            for association in item["Associations"]:
                a.call("ec2", "disassociate-route-table", association_id=association["RouteTableAssociationId"])
            a.call("ec2", "delete-route-table", route_table_id=identifier)
        elif kind == "igw":
            for attachment in item["Attachments"]:
                a.call("ec2", "detach-internet-gateway",
                       internet_gateway_id=identifier, vpc_id=attachment["VpcId"])
            a.call("ec2", "delete-internet-gateway", internet_gateway_id=identifier)
        elif kind == "endpoint":
            result = a.call("ec2", "delete-vpc-endpoints", vpc_endpoint_ids=[identifier])
            if result.get("Unsuccessful"):
                raise CleanupError(json.dumps(result["Unsuccessful"]))
        else:
            operation, argument = {
                "eni": ("delete-network-interface", "network_interface_id"),
                "volume": ("delete-volume", "volume_id"),
                "key": ("delete-key-pair", "key_name"),
                "template": ("delete-launch-template", "launch_template_id"),
                "sg": ("delete-security-group", "group_id"),
                "acl": ("delete-network-acl", "network_acl_id"),
                "subnet": ("delete-subnet", "subnet_id"),
                "vpc": ("delete-vpc", "vpc_id"),
            }[kind]
            absent = {
                "volume": ("InvalidVolume.NotFound",),
                "eni": ("InvalidNetworkInterfaceID.NotFound",),
            }.get(kind, ())
            a.call("ec2", operation, absent=absent, **{argument: identifier})


def plural_to_operation(plural):
    return {"Users": "users", "Groups": "groups", "Roles": "roles", "InstanceProfiles": "instance-profiles",
            "Policies": "policies"}[plural]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prefix", help="Exact deployment prefix, 4-10 lowercase letters/digits")
    parser.add_argument("--region", required=True, help="One AWS region; IAM/Route53 are account-global")
    parser.add_argument("--profile", help="Independent provisioning/admin AWS profile")
    parser.add_argument("--execute", action="store_true", help="Delete resources, including ALL stored data")
    args = parser.parse_args(argv)
    if not re.fullmatch(r"[a-z][a-z0-9]{3,9}", args.prefix):
        parser.error("prefix must be 4-10 lowercase letters/digits starting with a letter")
    aws = AWS(args.region, args.profile)
    caller = aws.call("sts", "get-caller-identity")
    print(f"Account: {caller['Account']}  Region: {args.region}  Prefix: {args.prefix}")
    cleanup = Cleanup(aws, args.prefix, args.region)
    cleanup.discover(caller["Arn"])
    for phase, kind, identifier, _ in cleanup.steps:
        print(f"{phase:03d}  {kind:15s} {identifier}")
    print(f"{len(cleanup.steps)} cleanup steps. Prefix discovery is not proof of Terraform ownership.")
    if not args.execute:
        print("PREVIEW ONLY. No changes made. Review targets before using --execute.")
        return 0
    print("PERMANENT DATA LOSS: S3 versions, EFS contents, volumes, IAM credentials, DNS.")
    print("Stop installers/Kubernetes/controllers first. Never run from a selected bastion.")
    expected = f"DELETE {caller['Account']} {args.prefix} {args.region}"
    if not sys.stdin.isatty():
        raise CleanupError("Execution requires interactive confirmation")
    if input(f"Type exactly '{expected}': ") != expected:
        raise CleanupError("Confirmation did not match; nothing deleted")
    for _, kind, identifier, params in cleanup.steps:
        print(f"Deleting {kind}: {identifier}", flush=True)
        cleanup.execute_step(kind, identifier, params)
    print("Selected cleanup steps completed. Re-run preview to check for leftovers.")
    print("Terraform state was NOT modified. Reconcile state before any future apply.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (CleanupError, OSError, KeyboardInterrupt) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)

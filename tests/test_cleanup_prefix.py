import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("cleanup_prefix", ROOT / "scripts/cleanup-prefix.py")
cleanup = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cleanup)


class FakeAWS:
    def __init__(self, responses=None):
        self.responses = responses or {}
        self.calls = []

    def call(self, service, operation, **params):
        self.calls.append((service, operation, params))
        value = self.responses.get((service, operation), {})
        return value(params) if callable(value) else value


class CleanupTests(unittest.TestCase):
    def test_prefix_boundaries_and_cluster_ownership(self):
        self.assertTrue(cleanup.named("test", "test-csk-vpc"))
        self.assertTrue(cleanup.named("test", "ccf-restricted-test-s3-policy"))
        self.assertFalse(cleanup.named("test", "testing-csk-vpc"))
        self.assertFalse(cleanup.named("test", "production-test-csk-vpc"))
        self.assertFalse(cleanup.named("test", "test2-csk-vpc"))
        self.assertTrue(cleanup.owned("test", {"Tags": [
            {"Key": "kubernetes.io/cluster/test-awc-1", "Value": "owned"}
        ]}))
        self.assertFalse(cleanup.owned("test", {"Tags": [
            {"Key": "kubernetes.io/cluster/test-awc-1", "Value": "shared"}
        ]}))

    def test_preview_is_read_only_and_dependency_ordered(self):
        aws = FakeAWS({
            ("sts", "get-caller-identity"): {"Account": "123456789012", "Arn": "arn:aws:iam::123456789012:root"},
            ("ec2", "describe-instances"): {"Reservations": [{"Instances": [{
                "InstanceId": "i-test", "State": {"Name": "running"},
                "Tags": [{"Key": "Name", "Value": "test-bastion"}],
            }]}]},
            ("ec2", "describe-nat-gateways"): {"NatGateways": [{
                "NatGatewayId": "nat-test", "State": "available",
                "Tags": [{"Key": "Name", "Value": "test-nat"}],
            }]},
            ("ec2", "describe-vpcs"): {"Vpcs": [{
                "VpcId": "vpc-test", "Tags": [{"Key": "Name", "Value": "test-vpc"}],
            }]},
            ("iam", "list-users"): {"Users": [{"UserName": "test-user"}]},
        })
        with patch.object(cleanup, "AWS", return_value=aws), contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(cleanup.main(["test", "--region", "us-east-1"]), 0)
        self.assertIn("PREVIEW ONLY", out.getvalue())
        text = out.getvalue()
        self.assertLess(text.index("instances"), text.index("nat-test"))
        self.assertLess(text.index("nat-test"), text.index("vpc-test"))
        self.assertLess(text.index("vpc-test"), text.index("test-user"))
        self.assertTrue(all(op.startswith(("get-", "list-", "describe-"))
                            for _, op, _ in aws.calls))

    def test_noninteractive_execution_cannot_delete(self):
        aws = FakeAWS({("sts", "get-caller-identity"): {
            "Account": "123456789012", "Arn": "arn:aws:iam::123456789012:root",
        }})
        with patch.object(cleanup, "AWS", return_value=aws), \
                patch.object(cleanup.sys.stdin, "isatty", return_value=False), \
                contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(cleanup.CleanupError, "interactive confirmation"):
                cleanup.main(["test", "--region", "us-east-1", "--execute"])
        self.assertFalse(any(op.startswith("delete") for _, op, _ in aws.calls))

    def test_wrong_account_confirmation_cannot_delete(self):
        aws = FakeAWS({("sts", "get-caller-identity"): {
            "Account": "123456789012", "Arn": "arn:aws:iam::123456789012:root",
        }})
        with patch.object(cleanup, "AWS", return_value=aws), \
                patch.object(cleanup.sys.stdin, "isatty", return_value=True), \
                patch("builtins.input", return_value="DELETE 999999999999 test us-east-1"), \
                contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(cleanup.CleanupError, "Confirmation did not match"):
                cleanup.main(["test", "--region", "us-east-1", "--execute"])

    def test_refuses_current_identity_and_external_policy_attachments(self):
        for responses, caller, expected in [
            ({("iam", "list-roles"): {"Roles": [{"RoleName": "test-role", "Path": "/"}]}},
             "arn:aws:sts::123:assumed-role/test-role/session", "independent"),
            ({("iam", "list-policies"): {"Policies": [{"PolicyName": "test-policy", "Arn": "policy"}]},
              ("iam", "list-entities-for-policy"): {"PolicyUsers": [{"UserName": "production"}]}},
             "arn:aws:iam::123:root", "outside"),
        ]:
            with self.subTest(expected=expected):
                tool = cleanup.Cleanup(FakeAWS(responses), "test", "us-east-1")
                with self.assertRaisesRegex(cleanup.CleanupError, expected):
                    tool.discover_iam(caller, [], set())

    def test_refuses_volume_attached_to_foreign_instance(self):
        aws = FakeAWS({("ec2", "describe-volumes"): {"Volumes": [{
            "VolumeId": "vol-test", "Tags": [{"Key": "Name", "Value": "test-data"}],
            "Attachments": [{"InstanceId": "i-production"}],
        }]}})
        with self.assertRaisesRegex(cleanup.CleanupError, "attached outside"):
            cleanup.Cleanup(aws, "test", "us-east-1").discover_network({"i-test"})

    def test_untagged_retained_disk_and_eni_of_selected_instance_are_included(self):
        aws = FakeAWS({
            ("ec2", "describe-instances"): {"Reservations": [{"Instances": [{
                "InstanceId": "i-test", "State": {"Name": "running"},
                "Tags": [{"Key": "Name", "Value": "test-bastion"}],
                "BlockDeviceMappings": [{"Ebs": {"VolumeId": "vol-root"}}],
                "NetworkInterfaces": [{"NetworkInterfaceId": "eni-root"}],
            }]}]},
            ("ec2", "describe-volumes"): {"Volumes": [{
                "VolumeId": "vol-root", "Attachments": [{"InstanceId": "i-test"}],
            }]},
            ("ec2", "describe-network-interfaces"): {"NetworkInterfaces": [{
                "NetworkInterfaceId": "eni-root", "Attachment": {"InstanceId": "i-test"},
            }]},
        })
        tool = cleanup.Cleanup(aws, "test", "us-east-1")
        tool.discover("arn:aws:iam::123:root")
        self.assertEqual([kind for _, kind, _, _ in tool.steps], ["instances", "eni", "volume"])

    def test_eip_on_foreign_eni_is_rejected_but_nat_allocation_is_allowed(self):
        aws = FakeAWS({("ec2", "describe-addresses"): {"Addresses": [{
            "AllocationId": "eip-test", "NetworkInterfaceId": "eni-foreign",
            "Tags": [{"Key": "Name", "Value": "test-eip"}],
        }]}})
        with self.assertRaisesRegex(cleanup.CleanupError, "EIP is attached outside"):
            cleanup.Cleanup(aws, "test", "us-east-1").discover_network(set())
        aws.responses[("ec2", "describe-nat-gateways")] = {"NatGateways": [{
            "NatGatewayId": "nat-test", "State": "available",
            "Tags": [{"Key": "Name", "Value": "test-nat"}],
            "NatGatewayAddresses": [{"AllocationId": "eip-test"}],
        }]}
        tool = cleanup.Cleanup(aws, "test", "us-east-1")
        tool.discover_network(set())
        self.assertEqual({kind for _, kind, _, _ in tool.steps}, {"nat", "eip"})

    def test_refuses_profile_used_by_foreign_instance(self):
        aws = FakeAWS({
            ("iam", "list-instance-profiles"): {"InstanceProfiles": [
                {"InstanceProfileName": "test-profile"},
            ]},
            ("iam", "get-instance-profile"): {"InstanceProfile": {
                "InstanceProfileName": "test-profile", "Arn": "profile-arn", "Roles": [],
            }},
        })
        with self.assertRaisesRegex(cleanup.CleanupError, "unselected instance"):
            cleanup.Cleanup(aws, "test", "us-east-1").discover_iam(
                "arn:aws:iam::123:root",
                [{"InstanceId": "foreign", "IamInstanceProfile": {"Arn": "profile-arn"}}],
                set(),
            )

    def test_all_selected_sg_rules_are_removed_before_groups(self):
        aws = FakeAWS({("ec2", "describe-security-groups"): {"SecurityGroups": [
            {"GroupId": name, "GroupName": name,
             "Tags": [{"Key": "Name", "Value": name}]}
            for name in ("test-sg-one", "test-sg-two")
        ]}})
        tool = cleanup.Cleanup(aws, "test", "us-east-1")
        tool.discover_network(set())
        tool.steps.sort(key=lambda step: step[0])
        self.assertEqual([kind for _, kind, _, _ in tool.steps],
                         ["sg-rules", "sg-rules", "sg", "sg"])

    def test_nlb_and_nat_deletion_wait_for_resource_release(self):
        aws = FakeAWS()
        tool = cleanup.Cleanup(aws, "test", "us-east-1")
        tool.execute_step("elb", "load-balancer-arn", {})
        self.assertEqual([op for _, op, _ in aws.calls], ["delete-load-balancer", "wait"])
        self.assertEqual(aws.calls[-1][2]["waiter"], "load-balancers-deleted")
        aws.calls.clear()
        tool.execute_step("nat", "nat-test", {})
        self.assertEqual([op for _, op, _ in aws.calls], ["delete-nat-gateway", "wait"])
        self.assertEqual(aws.calls[-1][2]["waiter"], "nat-gateway-deleted")

    def test_efs_targets_are_deleted_before_filesystem(self):
        targets = iter([{"MountTargets": [{"MountTargetId": "target"}]}, {}])
        aws = FakeAWS({
            ("efs", "describe-access-points"): {"AccessPoints": [{"AccessPointId": "access-point"}]},
            ("efs", "describe-mount-targets"): lambda _: next(targets),
        })
        cleanup.Cleanup(aws, "test", "us-east-1").execute_step("efs", "fs-test", {})
        operations = [op for _, op, _ in aws.calls]
        self.assertLess(operations.index("delete-access-point"), operations.index("delete-mount-target"))
        self.assertLess(operations.index("delete-mount-target"), operations.index("delete-file-system"))

    def test_versioned_bucket_and_multipart_cleanup(self):
        pages = iter([
            {"Versions": [{"Key": "key", "VersionId": "v1"}],
             "DeleteMarkers": [{"Key": "key", "VersionId": "marker"}]},
            {},
        ])
        aws = FakeAWS({
            ("s3api", "list-object-versions"): lambda _: next(pages),
            ("s3api", "list-multipart-uploads"): {"Uploads": [{"Key": "upload", "UploadId": "id"}]},
        })
        cleanup.Cleanup(aws, "test", "us-east-1").delete_bucket("test-bucket")
        deletions = [p for _, op, p in aws.calls if op == "delete-objects"]
        self.assertEqual(deletions[0]["delete"]["Objects"], [
            {"Key": "key", "VersionId": "v1"}, {"Key": "key", "VersionId": "marker"},
        ])
        self.assertEqual(aws.calls[-1][1], "delete-bucket")
        self.assertLess(next(i for i, c in enumerate(aws.calls) if c[1] == "abort-multipart-upload"),
                        next(i for i, c in enumerate(aws.calls) if c[1] == "delete-objects"))

    def test_s3_partial_failure_stops_before_bucket_deletion(self):
        aws = FakeAWS({
            ("s3api", "list-object-versions"): {"Versions": [{"Key": "locked", "VersionId": "1"}]},
            ("s3api", "delete-objects"): {"Errors": [{"Code": "AccessDenied", "Key": "locked"}]},
        })
        with self.assertRaisesRegex(cleanup.CleanupError, "AccessDenied"):
            cleanup.Cleanup(aws, "test", "us-east-1").delete_bucket("test-bucket")
        self.assertNotIn("delete-bucket", [op for _, op, _ in aws.calls])

    def test_zone_preserves_apex_records_until_zone_deletion(self):
        records = [
            {"Name": "test.example.com.", "Type": "SOA"},
            {"Name": "test.example.com.", "Type": "NS"},
            {"Name": "app.test.example.com.", "Type": "A", "TTL": 60,
             "ResourceRecords": [{"Value": "192.0.2.1"}]},
        ]
        aws = FakeAWS({
            ("route53", "get-hosted-zone"): {"HostedZone": {"Name": "test.example.com."}},
            ("route53", "list-resource-record-sets"): {"ResourceRecordSets": records},
        })
        cleanup.Cleanup(aws, "test", "us-east-1").delete_zone("ZONE")
        changes = [p["change_batch"]["Changes"] for _, op, p in aws.calls
                   if op == "change-resource-record-sets"]
        self.assertEqual(changes, [[{"Action": "DELETE", "ResourceRecordSet": records[2]}]])
        self.assertEqual(aws.calls[-1][1], "delete-hosted-zone")

    def test_user_credentials_removed_before_user(self):
        aws = FakeAWS({
            ("iam", "get-user"): {"User": {}},
            ("iam", "list-attached-user-policies"): {"AttachedPolicies": [{"PolicyArn": "policy"}]},
            ("iam", "list-user-policies"): {"PolicyNames": ["inline"]},
            ("iam", "list-access-keys"): {"AccessKeyMetadata": [{"AccessKeyId": "key"}]},
            ("iam", "list-groups-for-user"): {"Groups": [{"GroupName": "shared-group"}]},
        })
        cleanup.Cleanup(aws, "test", "us-east-1").delete_identity("user", "test-user")
        operations = [op for _, op, _ in aws.calls]
        self.assertEqual(operations[-1], "delete-user")
        for operation in ("detach-user-policy", "delete-user-policy", "delete-access-key",
                          "remove-user-from-group", "delete-login-profile"):
            self.assertIn(operation, operations)
        self.assertNotIn("delete-group", operations)

    def test_aws_cli_waiter_and_no_pagination_arguments(self):
        aws = cleanup.AWS("us-east-1")
        with patch.object(cleanup.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "{}")) as run:
            aws.call("ec2", "wait", waiter="instance-terminated", instance_ids=["i-test"])
            command = run.call_args.args[0]
            self.assertEqual(command[:4], ["aws", "ec2", "wait", "instance-terminated"])
            self.assertNotIn("--instance-terminated", command)
            aws.call("s3api", "list-object-versions", bucket="test-bucket", no_paginate=True)
            self.assertIn("--no-paginate", run.call_args.args[0])

    def test_access_denied_is_not_silently_ignored(self):
        result = subprocess.CompletedProcess([], 255, "", "An error occurred (AccessDenied) when calling the ListBuckets operation")
        with patch.object(cleanup.subprocess, "run", return_value=result):
            with self.assertRaisesRegex(cleanup.CleanupError, "AccessDenied"):
                cleanup.AWS("us-east-1").call("s3api", "list-buckets")


if __name__ == "__main__":
    unittest.main()

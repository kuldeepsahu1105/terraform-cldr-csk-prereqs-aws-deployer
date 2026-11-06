"""Verify bucket-tag actions stay in the exact-bucket IAM statement."""
import re
import unittest
from pathlib import Path


class BucketTagPolicyTests(unittest.TestCase):
    def test_bucket_tag_actions_use_bucket_not_object_scope(self):
        source = (Path(__file__).resolve().parents[1] / "modules/identity/main.tf").read_text()
        statement = source.split('sid = "AllowBucketList"', 1)[1].split('statement {', 1)[0]
        for action in ("s3:GetBucketTagging", "s3:PutBucketTagging"):
            self.assertEqual(source.count(f'"{action}"'), 1)
            self.assertIn(f'"{action}"', statement)
        resources = re.search(r"resources\s*=\s*\[(.*?)\]", statement, re.S).group(1).strip()
        self.assertEqual(resources, "var.s3_bucket_arn")


if __name__ == "__main__":
    unittest.main()

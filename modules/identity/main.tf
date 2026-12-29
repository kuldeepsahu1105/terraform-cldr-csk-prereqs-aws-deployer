data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

locals {
  route53_zone_arns = [
    var.route53_public_zone_arn,
    var.route53_private_zone_arn,
    "arn:aws:route53:::change/*",
  ]

  # Role / instance-profile / EC2 Name tags: <prefix>-* (CSK/CCF workload naming).
  iam_resource_name_patterns = concat(
    ["${var.prefix}-*"],
    var.iam_additional_name_patterns,
  )

  # Customer-managed policy names include both workload and CCF guardrail patterns.
  # Installers attach ccf-restricted-<prefix>-* policies to instance roles — not only <prefix>-*.
  iam_policy_name_patterns = concat(
    ["${var.prefix}-*"],
    ["ccf-restricted-${var.prefix}-*"],
    var.iam_additional_name_patterns,
  )

  iam_csk_role_arns = [
    for pattern in local.iam_resource_name_patterns :
    "arn:${data.aws_partition.current.partition}:iam::*:role/${pattern}"
  ]

  iam_node_role_arns = [
    for pair in setproduct(local.iam_resource_name_patterns, ["controlplane", "worker"]) :
    "arn:${data.aws_partition.current.partition}:iam::*:role/${pair[0]}-${pair[1]}"
  ]

  iam_csk_policy_arns = [
    for pattern in local.iam_policy_name_patterns :
    "arn:${data.aws_partition.current.partition}:iam::*:policy/${pattern}"
  ]

  iam_attachable_policy_arns = concat(local.iam_csk_policy_arns, [
    "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore",
  ])
  iam_boundary_name = "ccf-restricted-${var.prefix}-workload-boundary"
  iam_boundary_arn  = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:policy/${local.iam_boundary_name}"
  iam_protected_policy_arns = [
    for name in [
      local.iam_policy_ec2_name, local.iam_policy_glue_name, local.iam_policy_iam_name,
      local.iam_policy_route53_name, local.iam_policy_s3_name, local.iam_boundary_name,
    ] : "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:policy/${name}"
  ]

  iam_csk_instance_profile_arns = [
    for pattern in local.iam_resource_name_patterns :
    "arn:${data.aws_partition.current.partition}:iam::*:instance-profile/${pattern}"
  ]

  vpc_arn = "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:vpc/${var.vpc_id}"

  iam_policy_ec2_name     = "ccf-restricted-${var.prefix}-ec2-policy"
  iam_policy_glue_name    = "ccf-restricted-${var.prefix}-glue-policy"
  iam_policy_iam_name     = "ccf-restricted-${var.prefix}-iam-policy"
  iam_policy_route53_name = "ccf-restricted-${var.prefix}-route53-policy"
  iam_policy_s3_name      = "ccf-restricted-${var.prefix}-s3-policy"
  iam_user_name           = "${var.prefix}-csk-ccf-awc-restricted"

  # TerminateInstances uses resource tags, not ec2:Vpc, for authorization context.
  ec2_instance_name_tag_patterns = concat(
    ["${var.prefix}-*"],
    var.iam_additional_name_patterns,
  )
}

# ------- IAM User + Policies (optional) -------

resource "aws_iam_user" "restricted" {
  count = var.create_iam_user ? 1 : 0

  name = local.iam_user_name
  path = "/"

  tags = merge(var.common_tags, {
    Name = local.iam_user_name
  })
}

resource "aws_iam_access_key" "aws_keys" {
  count = var.create_iam_user ? 1 : 0
  user  = aws_iam_user.restricted[0].name
}

# Automatically Create the CSV File Locally
resource "local_file" "credentials_csv" {
  count           = var.create_iam_user ? 1 : 0
  filename        = "${var.root_path}/${var.prefix}-iam-credentials.csv"
  file_permission = "0600" # Restricts file access to the owner only for security

  # Constructs the CSV header and injects the sensitive values into the row
  content = <<EOF
User Name,Access key ID,Secret access key
${aws_iam_user.restricted[0].name},${aws_iam_access_key.aws_keys[0].id},${aws_iam_access_key.aws_keys[0].secret}
EOF
}

data "aws_iam_policy_document" "ccf_restricted_ec2" {
  count = var.create_iam_policies ? 1 : 0

  statement {
    sid       = "GetCcfTaggedResources"
    effect    = "Allow"
    actions   = ["tag:GetResources"]
    resources = ["*"]
  }

  dynamic "statement" {
    for_each = var.efs_file_system_arn != "" ? [var.efs_file_system_arn] : []
    content {
      sid       = "TagStackEfs"
      effect    = "Allow"
      actions   = ["elasticfilesystem:TagResource"]
      resources = [statement.value]
    }
  }

  statement {
    effect = "Allow"

    actions = [
      "ec2:AssignPrivateIpAddresses",
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:CreateNetworkInterface",
      "ec2:DeleteInternetGateway",
      "ec2:DeleteNatGateway",
      "ec2:DeleteNetworkInterface",
      "ec2:DeleteRoute",
      "ec2:DeleteRouteTable",
      "ec2:DeleteSecurityGroup",
      "ec2:DeleteSubnet",
      "ec2:DeleteVpc",
      "ec2:DetachInternetGateway",
      "ec2:DisassociateRouteTable",
      "ec2:ModifyNetworkInterfaceAttribute",
      "ec2:RequestSpotInstances",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:RunInstances",
      "ec2:UnassignPrivateIpAddresses",
    ]

    resources = ["*"]

    condition {
      test     = "ArnLike"
      variable = "ec2:Vpc"
      values   = [local.vpc_arn]
    }
  }

  statement {
    effect = "Allow"

    actions = [
      "ec2:ModifyInstanceAttribute",
      "ec2:RebootInstances",
      "ec2:StartInstances",
      "ec2:StopInstances",
      "ec2:TerminateInstances",
    ]

    resources = ["*"]

    condition {
      test     = "StringLike"
      variable = "ec2:ResourceTag/Name"
      values   = local.ec2_instance_name_tag_patterns
    }
  }

  statement {
    effect = "Allow"

    actions = [
      "ec2:AttachNetworkInterface",
      "ec2:AttachVolume",
      "ec2:DetachNetworkInterface",
      "ec2:DetachVolume",
      "ec2:GetConsoleScreenshot",
    ]

    resources = ["*"]

    condition {
      test     = "StringLike"
      variable = "ec2:ResourceTag/Name"
      values   = local.ec2_instance_name_tag_patterns
    }
  }

  statement {
    effect = "Allow"

    actions = [
      "ec2:CreateSecurityGroup",
    ]

    resources = [
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:security-group/*",
      local.vpc_arn,
    ]
  }

  statement {
    effect = "Allow"

    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:RequestSpotInstances",
      "ec2:RunInstances",
    ]

    resources = [
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:subnet/*",
    ]

    condition {
      test     = "ArnLike"
      variable = "ec2:Vpc"
      values   = [local.vpc_arn]
    }
  }

  statement {
    effect = "Allow"

    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:RequestSpotInstances",
      "ec2:RunInstances",
    ]

    resources = [
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:elastic-ip/*",
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:image/*",
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:instance/*",
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:key-pair/*",
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:network-interface/*",
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:security-group/*",
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:spot-instances-request/*",
      "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:*:volume/*",
    ]
  }

  statement {
    effect = "Allow"

    actions = [
      "ec2:AttachNetworkInterface",
      "ec2:AttachVolume",
      "ec2:DetachNetworkInterface",
      "ec2:DetachVolume",
    ]

    resources = [
      "arn:${data.aws_partition.current.partition}:ec2:*:*:network-interface/*",
      "arn:${data.aws_partition.current.partition}:ec2:*:*:volume/*",
    ]
  }

  statement {
    effect = "Allow"

    actions = [
      "ec2:AllocateAddress",
      "ec2:AssociateAddress",
      "ec2:CancelSpotInstanceRequests",
      "ec2:CreateTags",
      "ec2:CreateVolume",
      "ec2:DeleteKeyPair",
      "ec2:DeleteTags",
      "ec2:DeleteVolume",
      "ec2:Describe*",
      "ec2:DisassociateAddress",
      "ec2:GetCoipPoolUsage",
      "ec2:ImportKeyPair",
      "ec2:ModifyVolume",
      "ec2:ReleaseAddress",
    ]

    resources = ["*"]
  }

  statement {
    effect    = "Allow"
    actions   = ["elasticloadbalancing:*"]
    resources = ["*"]
  }

  statement {
    effect = "Allow"

    actions = [
      "elasticfilesystem:DeleteFileSystem",
      "elasticfilesystem:DeleteMountTarget",
      "elasticfilesystem:Describe*",
      "pricing:GetProducts",
      "servicequotas:Get*",
      "servicequotas:List*",
      "sts:GetCallerIdentity",
    ]

    resources = ["*"]
  }
}

data "aws_iam_policy_document" "ccf_restricted_iam" {
  count = var.create_iam_policies ? 1 : 0

  statement {
    sid    = "IAMReadOnly"
    effect = "Allow"

    actions = [
      "iam:GetInstanceProfile",
      "iam:GetPolicy",
      "iam:GetPolicyVersion",
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:List*",
    ]

    resources = ["*"]
  }

  statement {
    sid       = "CreateBoundaryProtectedRoles"
    effect    = "Allow"
    actions   = ["iam:CreateRole"]
    resources = local.iam_csk_role_arns
    condition {
      test     = "ArnEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.iam_boundary_arn]
    }
  }

  statement {
    sid       = "PreventUnboundedRoleCreation"
    effect    = "Deny"
    actions   = ["iam:CreateRole"]
    resources = ["*"]
    condition {
      test     = "ArnNotEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.iam_boundary_arn]
    }
  }

  statement {
    sid       = "ProtectRoleBoundaries"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary", "iam:PutRolePermissionsBoundary"]
    resources = ["*"]
  }

  statement {
    sid    = "ProtectProvisionerManagedPolicies"
    effect = "Deny"
    actions = [
      "iam:CreatePolicy", "iam:CreatePolicyVersion", "iam:DeletePolicy",
      "iam:DeletePolicyVersion", "iam:SetDefaultPolicyVersion",
    ]
    resources = local.iam_protected_policy_arns
  }

  # The boundary condition lets installers manage roles they create without a second apply.
  statement {
    sid       = "ManageBoundedRolePolicies"
    effect    = "Allow"
    actions   = ["iam:PutRolePolicy", "iam:DeleteRolePolicy"]
    resources = local.iam_csk_role_arns
    condition {
      test     = "ArnEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.iam_boundary_arn]
    }
  }

  statement {
    sid       = "AttachPoliciesToBoundedRoles"
    effect    = "Allow"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = local.iam_csk_role_arns
    condition {
      test     = "ArnEquals"
      variable = "iam:PermissionsBoundary"
      values   = [local.iam_boundary_arn]
    }
    condition {
      test     = "ArnLike"
      variable = "iam:PolicyARN"
      values   = local.iam_attachable_policy_arns
    }
  }

  # These actions cannot be conditioned on the boundary, so they are limited to node role names.
  statement {
    sid       = "ManageNodeRoles"
    effect    = "Allow"
    actions   = ["iam:DeleteRole", "iam:TagRole", "iam:UntagRole"]
    resources = local.iam_node_role_arns
  }

  statement {
    sid       = "PassNodeRoles"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = local.iam_node_role_arns
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com"]
    }
  }

  dynamic "statement" {
    for_each = length(var.iam_approved_role_arns) > 0 ? [1] : []
    content {
      sid    = "ManageApprovedRoles"
      effect = "Allow"
      actions = [
        "iam:DeleteRole", "iam:DeleteRolePolicy", "iam:PutRolePolicy",
        "iam:UpdateAssumeRolePolicy", "iam:TagRole", "iam:UntagRole",
      ]
      resources = var.iam_approved_role_arns
    }
  }

  dynamic "statement" {
    for_each = length(var.iam_approved_role_arns) > 0 ? [1] : []
    content {
      sid       = "AttachApprovedPolicies"
      effect    = "Allow"
      actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
      resources = var.iam_approved_role_arns
      condition {
        test     = "ArnLike"
        variable = "iam:PolicyARN"
        values   = local.iam_attachable_policy_arns
      }
    }
  }

  statement {
    effect = "Allow"

    actions = [
      "iam:AddRoleToInstanceProfile",
      "iam:CreateInstanceProfile",
      "iam:DeleteInstanceProfile",
      "iam:RemoveRoleFromInstanceProfile",
      "iam:TagInstanceProfile",
      "iam:UntagInstanceProfile",
    ]

    resources = local.iam_csk_instance_profile_arns
  }

  statement {
    effect = "Allow"

    actions = [
      "iam:CreatePolicy",
      "iam:CreatePolicyVersion",
      "iam:DeletePolicyVersion",
      "iam:SetDefaultPolicyVersion",
      "iam:DeletePolicy",
      "iam:TagPolicy",
      "iam:UntagPolicy",
    ]

    resources = local.iam_csk_policy_arns
  }

  dynamic "statement" {
    for_each = length(var.iam_approved_role_arns) > 0 ? [1] : []
    content {
      effect    = "Allow"
      actions   = ["iam:PassRole"]
      resources = var.iam_approved_role_arns
      condition {
        test     = "StringEquals"
        variable = "iam:PassedToService"
        values   = ["ec2.amazonaws.com", "elasticloadbalancing.amazonaws.com", "autoscaling.amazonaws.com"]
      }
    }

  }

  statement {
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:${data.aws_partition.current.partition}:iam::*:role/aws-service-role/*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["elasticloadbalancing.amazonaws.com", "autoscaling.amazonaws.com"]
    }
  }
}

data "aws_iam_role" "approved" {
  for_each = var.create_iam_policies ? toset(var.iam_approved_role_arns) : toset([])
  name     = split("/", each.value)[1]
  lifecycle {
    postcondition {
      condition     = self.arn == each.value && self.permissions_boundary == local.iam_boundary_arn
      error_message = "Approved workload roles must already exist in this account with the stack workload boundary. Apply the boundary using the provisioning identity first."
    }
  }
}

data "aws_iam_policy_document" "workload_boundary" {
  count = var.create_iam_policies ? 1 : 0
  source_policy_documents = [
    data.aws_iam_policy_document.ccf_restricted_ec2[0].json,
    data.aws_iam_policy_document.ccf_restricted_glue[0].json,
    data.aws_iam_policy_document.ccf_restricted_route53[0].json,
    data.aws_iam_policy_document.ccf_restricted_s3[0].json,
  ]
  # Same bucket-metadata reads as the S3 policy, compacted to fit the 6,144 character limit.
  statement {
    sid       = "AllowBucketRead"
    effect    = "Allow"
    actions   = ["s3:GetBucket*", "s3:Get*Configuration", "s3:ListBucket*", "s3:ListTagsForResource"]
    resources = ["arn:${data.aws_partition.current.partition}:s3:::*"]
  }
  statement {
    sid       = "PreventRoleChaining"
    effect    = "Deny"
    actions   = ["sts:AssumeRole*"]
    resources = ["*"]
  }
  # Cloud controller, load balancer controller and EBS CSI actions used by CSK node role policies.
  statement {
    sid    = "KubernetesNodeControllers"
    effect = "Allow"
    actions = [
      "acm:DescribeCertificate",
      "acm:ListCertificates",
      "autoscaling:Describe*",
      "ec2:CreateRoute",
      "ec2:CreateSnapshot",
      "ec2:DeleteSnapshot",
      "kms:DescribeKey",
      "shield:DescribeProtection",
      "shield:GetSubscriptionState",
      "wafv2:AssociateWebACL",
      "wafv2:DisassociateWebACL",
      "wafv2:GetWebACL",
      "wafv2:GetWebACLForResource",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "LoadBalancerServiceLinkedRole"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:${data.aws_partition.current.partition}:iam::*:role/aws-service-role/*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["elasticloadbalancing.amazonaws.com"]
    }
  }
  statement {
    sid       = "ReadOnlyIAM"
    effect    = "Allow"
    actions   = ["iam:Get*", "iam:List*"]
    resources = ["*"]
  }
  statement {
    sid       = "SSMAgentChannels"
    effect    = "Allow"
    actions   = ["ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel", "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel", "ec2messages:Get*", "ec2messages:AcknowledgeMessage", "ec2messages:DeleteMessage", "ec2messages:FailMessage", "ec2messages:SendReply", "ssm:UpdateInstanceInformation"]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "workload_boundary" {
  count  = var.create_iam_policies ? 1 : 0
  name   = local.iam_boundary_name
  policy = data.aws_iam_policy_document.workload_boundary[0].json
  tags   = merge(var.common_tags, { Name = local.iam_boundary_name })
  lifecycle {
    precondition {
      condition     = length(data.aws_iam_policy_document.workload_boundary[0].minified_json) <= 6144
      error_message = "Workload boundary exceeds AWS managed-policy size; reduce or split permissions before applying."
    }
  }
}

resource "aws_iam_policy" "ccf_restricted_ec2" {
  count = var.create_iam_policies ? 1 : 0

  name   = local.iam_policy_ec2_name
  policy = data.aws_iam_policy_document.ccf_restricted_ec2[0].json

  tags = merge(var.common_tags, {
    Name = local.iam_policy_ec2_name
  })
}

resource "aws_iam_policy" "ccf_restricted_iam" {
  count = var.create_iam_policies ? 1 : 0

  name   = local.iam_policy_iam_name
  policy = data.aws_iam_policy_document.ccf_restricted_iam[0].json

  tags = merge(var.common_tags, {
    Name = local.iam_policy_iam_name
  })
}

data "aws_iam_policy_document" "ccf_restricted_glue" {
  count = var.create_iam_policies ? 1 : 0

  statement {
    sid    = "GlueCatalogReadOnly"
    effect = "Allow"

    actions = [
      "glue:BatchGet*",
      "glue:Get*",
      "glue:List*",
      "glue:QuerySchemaVersionMetadata",
      "glue:SearchTables",
    ]

    resources = ["*"]
  }
}

resource "aws_iam_policy" "ccf_restricted_glue" {
  count = var.create_iam_policies ? 1 : 0

  name   = local.iam_policy_glue_name
  policy = data.aws_iam_policy_document.ccf_restricted_glue[0].json

  tags = merge(var.common_tags, {
    Name = local.iam_policy_glue_name
  })
}

data "aws_iam_policy_document" "ccf_restricted_route53" {
  count = var.create_iam_policies ? 1 : 0

  statement {

    effect = "Allow"

    actions = [
      "route53:DeleteHostedZone",
      "route53:GetHostedZone",
      "route53:ListTagsForResource",
      "route53:ListResourceRecordSets",
      "route53:ChangeResourceRecordSets"
    ]

    resources = local.route53_zone_arns
  }

  statement {
    sid       = "WaitForRoute53Reconciliation"
    effect    = "Allow"
    actions   = ["route53:GetChange"]
    resources = ["arn:aws:route53:::change/*"]
  }

  statement {

    effect = "Allow"

    actions = [
      "route53:ListHostedZones",
      "route53:ListHostedZonesByName",
      "route53:ListHostedZonesByVPC"
    ]

    resources = ["*"]
  }
}

resource "aws_iam_policy" "ccf_restricted_route53" {
  count = var.create_iam_policies ? 1 : 0

  name   = local.iam_policy_route53_name
  policy = data.aws_iam_policy_document.ccf_restricted_route53[count.index].json

  tags = merge(var.common_tags, {
    Name = local.iam_policy_route53_name
  })
}

data "aws_iam_policy_document" "ccf_restricted_s3" {
  count = var.create_iam_policies ? 1 : 0

  statement {
    sid    = "AllowBucketDiscovery"
    effect = "Allow"
    actions = [
      "s3:GetAccountPublicAccessBlock",
      "s3:ListAllMyBuckets",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "AllowBucketRead"
    effect = "Allow"
    actions = [
      "s3:GetAccelerateConfiguration",
      "s3:GetAnalyticsConfiguration",
      "s3:GetBucketAbac",
      "s3:GetBucketAcl",
      "s3:GetBucketCORS",
      "s3:GetBucketLocation",
      "s3:GetBucketLogging",
      "s3:GetBucketMetadataTableConfiguration",
      "s3:GetBucketNotification",
      "s3:GetBucketObjectLockConfiguration",
      "s3:GetBucketOwnershipControls",
      "s3:GetBucketPolicy",
      "s3:GetBucketPolicyStatus",
      "s3:GetBucketPublicAccessBlock",
      "s3:GetBucketRequestPayment",
      "s3:GetBucketTagging",
      "s3:GetBucketVersioning",
      "s3:GetBucketWebsite",
      "s3:GetEncryptionConfiguration",
      "s3:GetIntelligentTieringConfiguration",
      "s3:GetInventoryConfiguration",
      "s3:GetLifecycleConfiguration",
      "s3:GetMetricsConfiguration",
      "s3:GetReplicationConfiguration",
      "s3:ListBucket",
      "s3:ListBucketMultipartUploads",
      "s3:ListBucketVersions",
      "s3:ListTagsForResource",
    ]
    resources = ["arn:${data.aws_partition.current.partition}:s3:::*"]
  }

  statement {

    sid = "AllowBucketList"

    effect = "Allow"

    actions = [
      "s3:DeleteBucket",
      "s3:GetBucketTagging",
      "s3:PutBucketTagging",
      "s3:ListBucketMultipartUploads"
    ]

    resources = [
      var.s3_bucket_arn
    ]
  }

  statement {

    sid = "AllowObjectReadWrite"

    effect = "Allow"

    actions = ["s3:*"]

    resources = [
      "${var.s3_bucket_arn}/*"
    ]
  }
}

resource "aws_iam_policy" "ccf_restricted_s3" {
  count = var.create_iam_policies ? 1 : 0

  name   = local.iam_policy_s3_name
  policy = data.aws_iam_policy_document.ccf_restricted_s3[count.index].json

  tags = merge(var.common_tags, {
    Name = local.iam_policy_s3_name
  })
}

resource "aws_iam_user_policy_attachment" "ccf_restricted_s3" {
  count = var.create_iam_user && var.create_iam_policies ? 1 : 0

  user       = aws_iam_user.restricted[0].name
  policy_arn = aws_iam_policy.ccf_restricted_s3[0].arn
}

resource "aws_iam_user_policy_attachment" "ccf_restricted_route53" {
  count = var.create_iam_user && var.create_iam_policies ? 1 : 0

  user       = aws_iam_user.restricted[0].name
  policy_arn = aws_iam_policy.ccf_restricted_route53[0].arn
}

resource "aws_iam_user_policy_attachment" "ccf_restricted_ec2" {
  count = var.create_iam_user && var.create_iam_policies ? 1 : 0

  user       = aws_iam_user.restricted[0].name
  policy_arn = aws_iam_policy.ccf_restricted_ec2[0].arn
}

resource "aws_iam_user_policy_attachment" "ccf_restricted_iam" {
  count = var.create_iam_user && var.create_iam_policies ? 1 : 0

  user       = aws_iam_user.restricted[0].name
  policy_arn = aws_iam_policy.ccf_restricted_iam[0].arn
}

resource "aws_iam_user_policy_attachment" "ccf_restricted_glue" {
  count = var.create_iam_user && var.create_iam_policies ? 1 : 0

  user       = aws_iam_user.restricted[0].name
  policy_arn = aws_iam_policy.ccf_restricted_glue[0].arn
}

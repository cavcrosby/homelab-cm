#!/usr/bin/env python3
"""Bootstraps this repository's OpenTofu states to be managed in AWS."""

from __future__ import annotations

import argparse
import hashlib
import json
import logging
import os
import sys
from typing import TYPE_CHECKING

import boto3

if TYPE_CHECKING:
    from mypy_boto3_iam.service_resource import User
    from mypy_boto3_s3.service_resource import Bucket

logger = logging.getLogger(__name__)


def main(args: argparse.Namespace) -> None:
    """Start the main program execution."""
    logging.basicConfig(level=os.getenv("LOGLEVEL", logging.INFO))
    tfstates_user: User = boto3.resource("iam").User("tfstates")
    bucket: Bucket = boto3.resource("s3").Bucket(
        f"{hashlib.sha256(args.account_name.encode()).hexdigest()[:12]}-homelab-cm"
    )

    if args.undo:
        bucket.object_versions.delete()
        bucket.delete()

        [access_key.delete() for access_key in tfstates_user.access_keys.all()]  # type: ignore[func-returns-value] # list expr used solely for inline iteration
        [policy.delete() for policy in tfstates_user.policies.all()]  # type: ignore[func-returns-value] # list expr used solely for inline iteration
        tfstates_user.delete()
    else:
        tfstates_user.create()
        tfstates_user.create_policy(
            PolicyName="IAMUserTfstates",
            PolicyDocument=json.dumps(
                {
                    "Version": "2012-10-17",
                    "Statement": [
                        {
                            "Sid": "ListObjectsInBucket",
                            "Effect": "Allow",
                            "Action": ["s3:ListBucket"],
                            "Resource": [f"arn:aws:s3:::{bucket.name}"],
                        },
                        {
                            "Sid": "AllObjectActions",
                            "Effect": "Allow",
                            "Action": "s3:*Object",
                            "Resource": [f"arn:aws:s3:::{bucket.name}/*"],
                        },
                    ],
                }
            ),
        )

        access_key = tfstates_user.create_access_key_pair()
        logger.info(f"{tfstates_user.user_name} access key: {access_key.id}")
        logger.info(f"{tfstates_user.user_name} secret key: {access_key.secret}")

        bucket.create()
        bucket.Versioning().enable()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description=__doc__,
        allow_abbrev=False,
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "-u",
        "--undo",
        action="store_true",
        help="undoes changes made",
    )
    parser.add_argument(
        "account_name",
        help="specify the account name",
    )

    main(parser.parse_args())
    sys.exit(0)

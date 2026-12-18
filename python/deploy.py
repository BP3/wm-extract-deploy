############################################################################
#
# Licensed Materials - Property of BP3
#
# Web Modeler Extract Deploy (WMED)
#
# Copyright © BP3 Global Inc. 2024. All Rights Reserved.
# This software is subject to copyright protection under
# the laws of the United States and other countries.
#
############################################################################
from argparse import _MutuallyExclusiveGroup

import configargparse
import asyncio
import base64
import glob
import humanize
import os
import logging
from typing import List, Optional, cast
import grpc
from grpc.aio import AioRpcError
from pyzeebe import (
    ZeebeClient,
    create_camunda_cloud_channel,
    create_insecure_channel,
    create_oauth2_client_credentials_channel,
    create_secure_channel
)
from pyzeebe.errors import ZeebeGatewayUnavailableError, ProcessInvalidError, UnknownGrpcStatusCodeError

from log_masking import add_secret
from model_action import ModelAction, str_to_bool
from oauth import OAuth2

class BasicAuthMetadataPlugin(grpc.AuthMetadataPlugin):
    """Adds HTTP basic authentication to each gRPC call, as Camunda 8.8+ accepts when the cluster's own identity uses
    the basic method."""

    def __init__(self, username: str, password: str):
        token = base64.b64encode(f"{username}:{password}".encode("utf-8")).decode("ascii")
        self.metadata = (("authorization", f"Basic {token}"),)

    def __call__(self, context: grpc.AuthMetadataContext, callback: grpc.AuthMetadataPluginCallback) -> None:
        callback(self.metadata, None)


def create_basic_auth_channel(grpc_address: str, username: str, password: str) -> grpc.aio.Channel:
    """A TLS channel that sends the username and password with each call. gRPC only sends call credentials over a
    secure channel, which also keeps the password from going over the network in clear. GRPC_DEFAULT_SSL_ROOTS_FILE_PATH
    sets the CA to trust, as for OAuth."""
    credentials = grpc.composite_channel_credentials(
        grpc.ssl_channel_credentials(),
        grpc.metadata_call_credentials(BasicAuthMetadataPlugin(username, password)))
    return create_secure_channel(grpc_address=grpc_address, channel_credentials=credentials)


class Deployment(ModelAction):
    logger = None

    def __init__(self, args: configargparse.Namespace):
        super().__init__(args)

        self.logger = logging.getLogger(type(self).__name__)

        self.oauth = OAuth2(args)
        if args.cluster_id is not None:
            self.cluster_id = args.cluster_id
            self.region = args.cluster_region
            self.cluster_host = None
            self.cluster_port = None
        else:
            self.cluster_id = None
            self.region = None
            self.cluster_host = args.cluster_host
            self.cluster_port = args.cluster_port
        self.cluster_username = args.cluster_username
        self.cluster_password = args.cluster_password
        add_secret(self.cluster_password)

        # Blank entries are dropped, so an empty ZEEBE_TENANT_IDS means no tenants rather than a tenant named '' (#150)
        tenant_ids = [tenant.strip() for tenant in (args.tenant_ids or "").split(",") if tenant.strip()]
        self.tenant_ids = tenant_ids or None
        self.continue_on_error = args.continue_on_error

        self.zeebe_client = None

    def create_zeebe_client(self) -> None:
        if self.cluster_id is not None and self.cluster_id != "":
            grpc_channel = create_camunda_cloud_channel(
                client_id = self.oauth.client_id,
                client_secret = self.oauth.client_secret,
                cluster_id = self.cluster_id,
                region = self.region
            )
        elif self.cluster_host is not None and self.cluster_host != "":
            if self.cluster_username:
                grpc_channel = create_basic_auth_channel(
                    grpc_address = self.cluster_host + ':' + str(self.cluster_port),
                    username = self.cluster_username,
                    password = self.cluster_password
                )
            elif self.oauth.client_id:
                grpc_channel = create_oauth2_client_credentials_channel(
                    grpc_address = self.cluster_host + ':' + str(self.cluster_port),
                    client_id = self.oauth.client_id,
                    client_secret = self.oauth.client_secret,
                    authorization_server = self.oauth.token_url,
                    audience = self.oauth.audience,
                    scope = self.oauth.scope
                )
            else:
                grpc_channel = create_insecure_channel(
                    grpc_address = self.cluster_host + ':' + str(self.cluster_port)
                )
        else:
            raise ValueError("Cluster id or host must be specified")

        self.zeebe_client = ZeebeClient(grpc_channel)

    async def deploy(self, resource_file_paths: List[os.PathLike[str]], tenant_id: str = None) -> None:
        if tenant_id is not None:
            self.logger.info("Deploying resources: %s to tenant %s...", resource_file_paths, tenant_id)
        else:
            self.logger.info("Deploying resources: %s...", resource_file_paths)

        total_resource_sizes = sum(self.get_resource_size(resource_file_path)
                                   for resource_file_path in resource_file_paths)
        self.logger.info("Total size of all the resources to be deployed is %s",
                         humanize.naturalsize(total_resource_sizes, binary=True))

        if self.continue_on_error:
            for resource_file_path in resource_file_paths:
                try:
                    await self.zeebe_client.deploy_resource(resource_file_path, tenant_id = tenant_id)
                except Exception as x:
                    self.logger.exception("*** FILE: %s COULD NOT BE DEPLOYED ***", resource_file_path)
        else:
            await self.zeebe_client.deploy_resource(*resource_file_paths, tenant_id = tenant_id)

    def get_resource_size(self, resource_file_path):
        size = os.path.getsize(resource_file_path)
        self.logger.info("Resource '%s' has a size of %s", resource_file_path, humanize.naturalsize(size, binary=True))

        return size

    async def main(self):
        # Types we need to support, according to:
        # https://docs.camunda.io/docs/next/apis-tools/zeebe-api/gateway-service/#input-deployresourcerequest
        # RPA scripts (.rpa) deploy on 8.7 and later (#51). Extract also writes Web Modeler's README files (.md) and
        # connector templates (.json), which belong in the repository but not on the cluster: 8.7 and 8.8 reject the
        # whole deployment if it includes one, and 8.10 accepts them but WMED has no reason to send them. Check what a
        # new Camunda version accepts before adding a type here.
        file_types = ("*.bpmn", "*.dmn", "*.form", "*.rpa")
        files = []
        for file_type in file_types:
            files.extend(glob.glob(f"{self.model_path}/**/{file_type}", recursive=True))
        if len(files) == 0:
            self.logger.warning("Didn't find any files to deploy in '%s' matching %s.", self.model_path, file_types)
            return

        self.logger.debug("Found files: %s", files)

        self.create_zeebe_client()
        try:
            await self.zeebe_client.healthcheck()

            if self.tenant_ids:
                await asyncio.gather(*[self.deploy(files, tenant_id=tenant) for tenant in self.tenant_ids])
            else:
                await self.deploy(files)
        except ZeebeGatewayUnavailableError as ex:
            self.logger.error(ex.grpc_error)
            exit(3)
        except ProcessInvalidError as ex:
            self.logger.error(cast(AioRpcError, ex.__cause__)._details)
            exit(3)
        except UnknownGrpcStatusCodeError as ex:
            code = ex.grpc_error.code()
            if code == grpc.StatusCode.UNAUTHENTICATED:
                self.logger.error("The cluster didn't accept WMED's credentials: %s", ex.grpc_error.details())
                exit(3)
            if code == grpc.StatusCode.PERMISSION_DENIED:
                self.logger.error("The cluster accepted WMED's credentials, but they aren't allowed to deploy: %s",
                                  ex.grpc_error.details())
                exit(3)
            raise

    @staticmethod
    def cluster_auth_error(args: configargparse.Namespace) -> Optional[str]:
        """Checks the basic authentication settings against the others. Returns an error message, or None."""
        if not args.cluster_username and not args.cluster_password:
            return None
        if not args.cluster_username or not args.cluster_password:
            return "arguments --cluster-username and --cluster-password must be given together"
        if args.cluster_id:
            return "argument --cluster-username: not allowed with argument --cluster-id (SaaS uses OAuth2)"
        if args.client_id:
            return "argument --cluster-username: not allowed with argument --oauth2-client-id"
        return None

    @staticmethod
    def add_deprecated_options(cluster_group: _MutuallyExclusiveGroup, cluster_secondary: _MutuallyExclusiveGroup):
        cluster_group.add_argument("--camunda-cluster-id", dest="cluster_id", help = configargparse.SUPPRESS, #"Deprecated: Use --cluster-id instead",
                                       env_var = "CAMUNDA_CLUSTER_ID", deprecated = True)
        cluster_group.add_argument("--zeebe-cluster-id", dest="cluster_id", help = configargparse.SUPPRESS, #"Deprecated: Use --cluster-id instead",
                                       env_var="ZEEBE_CLUSTER_ID", deprecated = True)
        cluster_group.add_argument("--camunda-cluster-host", dest="cluster_host", help = configargparse.SUPPRESS, #"Deprecated: Use --cluster-host instead",
                                       env_var = "CAMUNDA_CLUSTER_HOST", deprecated = True)
        cluster_group.add_argument("--zeebe-cluster-host", dest="cluster_host", help = configargparse.SUPPRESS, #"Deprecated: Use --cluster-host instead",
                                       env_var="ZEEBE_CLUSTER_HOST", deprecated = True)
        cluster_secondary.add_argument("--camunda-cluster-region", dest="cluster_region", help = configargparse.SUPPRESS, #"Deprecated: Use --cluster-region instead",
                                       env_var = "CAMUNDA_CLUSTER_REGION", deprecated = True)
        cluster_secondary.add_argument("--zeebe-cluster-region", dest="cluster_region", help = configargparse.SUPPRESS, #"Deprecated: Use --cluster-region instead",
                                       env_var="ZEEBE_CLUSTER_REGION", deprecated = True)
        cluster_secondary.add_argument("--camunda-cluster-port", dest="cluster_port", help = configargparse.SUPPRESS, #"Deprecated: Use --cluster-port instead",
                                       env_var = "CAMUNDA_CLUSTER_PORT", deprecated = True)
        cluster_secondary.add_argument("--zeebe-cluster-port", dest="cluster_port", help = configargparse.SUPPRESS, #"Deprecated: Use --cluster-port instead",
                                       env_var="ZEEBE_CLUSTER_PORT", deprecated = True)


if __name__ == "__main__":
    parser = configargparse.ArgumentParser(parents = [ModelAction.parser, OAuth2.parser],
                                           formatter_class=configargparse.ArgumentDefaultsHelpFormatter)
    cluster_group = parser.add_mutually_exclusive_group(required = True)
    cluster_group.add_argument("--cluster-id", dest="cluster_id", help="For SaaS",
                               env_var="CLUSTER_ID")
    cluster_group.add_argument("--cluster-host", dest="cluster_host", help="For self managed",
                               env_var="CLUSTER_HOST")
    cluster_secondary = parser.add_mutually_exclusive_group(required = False)
    cluster_secondary.add_argument("--cluster-region", dest="cluster_region", help="For SaaS",
                                   env_var="CLUSTER_REGION")
    cluster_secondary.add_argument("--cluster-port", type=int, dest="cluster_port", help="For self managed",
                                   env_var="CLUSTER_PORT", default=26500)
    Deployment.add_deprecated_options(cluster_group, cluster_secondary)
    parser.add_argument("--cluster-username", dest="cluster_username", env_var="CLUSTER_USERNAME",
                        help="For self managed 8.8+ clusters using basic authentication (needs TLS)")
    parser.add_argument("--cluster-password", dest="cluster_password", env_var="CLUSTER_PASSWORD",
                        help="Password for --cluster-username")
    parser.add_argument("--tenant-ids", dest="tenant_ids", help="Comma separated list of tenant IDs", env_var="ZEEBE_TENANT_IDS")
    parser.add_argument("--continue-on-error", nargs="?", const=True, type=str_to_bool, dest="continue_on_error",
                        help="Continue deploying files even if one has errors", env_var="CONTINUE_ON_ERROR", default=False)
    args = parser.parse_args()
    if args.cluster_id is not None and args.cluster_region is None:
        parser.print_usage()
        print("error: argument --cluster-region is required with argument --cluster-id")
        exit(2)
    if args.cluster_host is not None and args.cluster_port is None:
        parser.print_usage()
        print("error: argument --cluster-port is required with argument --cluster-host")
        exit(2)
    auth_error = Deployment.cluster_auth_error(args)
    if auth_error is not None:
        parser.print_usage()
        print(f"error: {auth_error}")
        exit(2)
    if not os.path.exists(args.model_path):
        print(f"error: argument --model-path: invalid path: '{args.model_path}' does not exist")
        exit(2)
    asyncio.run(Deployment(args).main())

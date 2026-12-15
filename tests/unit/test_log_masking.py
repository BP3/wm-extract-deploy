############################################################################
#
# Licensed Materials - Property of BP3
#
# Web Modeler Extract Deploy (WMED)
#
# Copyright © BP3 Global Inc. 2026. All Rights Reserved.
# This software is subject to copyright protection under
# the laws of the United States and other countries.
#
############################################################################

# Unit tests for masking secrets in the log (#97). At DEBUG, requests_oauthlib logs the client secret (as a Basic auth
# header), the token response and the token, so everything WMED logs goes through SecretMaskingFilter.

import io
import json
import logging
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from types import SimpleNamespace

import pytest

from log_masking import MASK, SecretMaskingFilter, add_secret, mask, mask_secrets_in_log
from deploy import Deployment
from oauth import OAuth2

# A JWT-shaped access token, made up for the tests
JWT = "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiJ3bWVkIn0.c2lnbmF0dXJlLXZhbHVl"
CLIENT_SECRET = "client-secret-value"


@pytest.fixture
def captured_log():
    """A handler on the root logger with the masking filter, as mask_secrets_in_log sets up, writing to a string."""
    stream = io.StringIO()
    handler = logging.StreamHandler(stream)
    handler.setFormatter(logging.Formatter("%(levelname)s:%(name)s:%(message)s"))
    root = logging.getLogger()
    old_level = root.level
    root.addHandler(handler)
    root.setLevel(logging.DEBUG)
    mask_secrets_in_log()
    yield stream
    root.removeHandler(handler)
    root.setLevel(old_level)


# Messages as requests_oauthlib 2.0 logs them at DEBUG, with the secret part that must not be logged
@pytest.mark.parametrize("message, secret", [
    ("Request headers were {'Accept': 'application/json', 'Authorization': 'Basic d21lZC1jbGllbnQ6c2VjcmV0'}",
     "d21lZC1jbGllbnQ6c2VjcmV0"),
    ('Response headers were {} and content {"access_token": "opaque-token-value", "expires_in": 300}.',
     "opaque-token-value"),
    ("Obtained token {'access_token': 'opaque-token-value', 'refresh_token': 'refresh-value', 'expires_in': 300}.",
     "opaque-token-value"),
    ("Obtained token {'access_token': 'opaque-token-value', 'refresh_token': 'refresh-value', 'expires_in': 300}.",
     "refresh-value"),
    ("Request body was grant_type=client_credentials&client_secret=form-secret&audience=zeebe-api", "form-secret"),
    ("Request body was grant_type=password&username=wmed&password=form-password", "form-password"),
    ("{'Authorization': 'Bearer opaque-token-value'}", "opaque-token-value"),
    (f"token {JWT} in some other message", JWT),
])
def test_mask_removes_secrets(message, secret):
    masked = mask(message)
    assert secret not in masked
    assert MASK in masked


@pytest.mark.parametrize("message", [
    'Encoding `client_id` "wmed-client" with `client_secret` as Basic auth credentials.',
    "Requesting url https://login.cloud.camunda.io/oauth/token using method POST.",
    "Deploying resources: ['./process.bpmn']...",
    "'expires_in': 300, 'token_type': 'Bearer'",
])
def test_mask_leaves_other_text_alone(message):
    assert mask(message) == message


def test_mask_keeps_the_rest_of_the_message():
    assert mask("headers {'Authorization': 'Bearer opaque-token-value'} sent") == \
           f"headers {{'Authorization': 'Bearer {MASK}'}} sent"


def test_added_secret_is_masked_anywhere():
    add_secret("s3cr3t-value")
    assert mask("could not connect with s3cr3t-value!") == f"could not connect with {MASK}!"


def test_added_secret_containing_another_is_masked_whole():
    add_secret("abc123")
    add_secret("xyzabc123xyz")
    assert mask("value xyzabc123xyz") == f"value {MASK}"


@pytest.mark.parametrize("value", [None, ""])
def test_add_secret_ignores_unset_values(value):
    add_secret(value)
    assert mask("some text") == "some text"


def test_filter_masks_records_from_other_libraries(captured_log):
    logging.getLogger("requests_oauthlib.oauth2_session").debug("Obtained token %s.", {"access_token": "token-value"})
    output = captured_log.getvalue()
    assert "token-value" not in output
    assert f"Obtained token {{'access_token': '{MASK}'}}." in output


def test_filter_masks_tracebacks(captured_log):
    add_secret(CLIENT_SECRET)
    try:
        raise ValueError(f"rejected {CLIENT_SECRET}")
    except ValueError:
        logging.getLogger("OAuth2").exception("Error while authenticating")
    output = captured_log.getvalue()
    assert CLIENT_SECRET not in output
    assert f"ValueError: rejected {MASK}" in output


def test_filter_is_added_once():
    handler = logging.StreamHandler(io.StringIO())
    root = logging.getLogger()
    root.addHandler(handler)
    try:
        mask_secrets_in_log()
        mask_secrets_in_log()
        assert sum(isinstance(f, SecretMaskingFilter) for f in handler.filters) == 1
    finally:
        root.removeHandler(handler)


class TokenEndpoint(BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        body = json.dumps({"access_token": JWT, "refresh_token": "refresh-value", "expires_in": 300,
                           "token_type": "Bearer"}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def test_oauth_debug_log_has_no_secrets(captured_log, monkeypatch):
    """WMED's OAuth2 class against a local token endpoint, with everything logged at DEBUG, as LOG_LEVEL=DEBUG does.
    Catches a change in what requests_oauthlib logs that the patterns don't cover."""
    # authenticate() sets this for the http token URL; monkeypatch removes it again afterwards
    monkeypatch.setenv("OAUTHLIB_INSECURE_TRANSPORT", "1")
    server = HTTPServer(("127.0.0.1", 0), TokenEndpoint)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        oauth = OAuth2(SimpleNamespace(token_url=f"http://127.0.0.1:{server.server_port}/token", audience="zeebe-api",
                                       grant_type="client_credentials", scope=None, client_id="wmed-client",
                                       client_secret=CLIENT_SECRET))
        oauth.authenticate()
    finally:
        server.shutdown()
        server.server_close()

    output = captured_log.getvalue()
    assert oauth.access_token() == JWT
    assert "requests_oauthlib" in output, "requests_oauthlib logged nothing, so this test checks nothing"
    for secret in [CLIENT_SECRET, JWT, "refresh-value", "d21lZC1jbGllbnQ6"]:
        assert secret not in output


def test_deploy_masks_the_cluster_password(captured_log):
    """#146's CLUSTER_PASSWORD is registered as a secret, so it's masked wherever it's logged."""
    Deployment(SimpleNamespace(log_level="ERROR", model_path=".", cluster_id=None, cluster_region=None,
                               cluster_host="zeebe.local", cluster_port=26500, cluster_username="wmed",
                               cluster_password="cluster-pass-value", tenant_ids=None, continue_on_error=False,
                               client_id=None, client_secret=None, token_url=None, audience=None,
                               grant_type="client_credentials", scope=None))
    logging.getLogger("Deployment").error("could not connect as wmed with cluster-pass-value")
    output = captured_log.getvalue()
    assert "cluster-pass-value" not in output
    assert f"could not connect as wmed with {MASK}" in output

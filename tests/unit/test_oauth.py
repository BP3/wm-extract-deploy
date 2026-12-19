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

import json
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from types import SimpleNamespace
from urllib.parse import parse_qs

import pytest

from oauth import OAuth2
from web_modeler import WebModeler


class RecordingTokenEndpoint(BaseHTTPRequestHandler):
    """A token endpoint that keeps the form fields of the last request, and returns a token."""
    last_form = None

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        RecordingTokenEndpoint.last_form = parse_qs(body)
        response = json.dumps({"access_token": "token-value", "expires_in": 300, "token_type": "Bearer"}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(response)))
        self.end_headers()
        self.wfile.write(response)

    def log_message(self, *args):
        pass


@pytest.fixture
def token_url(monkeypatch):
    # authenticate() sets this for the http token URL; monkeypatch removes it again afterwards
    monkeypatch.setenv("OAUTHLIB_INSECURE_TRANSPORT", "1")
    RecordingTokenEndpoint.last_form = None
    server = HTTPServer(("127.0.0.1", 0), RecordingTokenEndpoint)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{server.server_port}/token"
    server.shutdown()
    server.server_close()


def oauth_args(**overrides):
    args = dict(token_url=None, audience=None, grant_type="client_credentials", scope=None, client_id="wmed-client",
                client_secret="wmed-secret")
    return SimpleNamespace(**(args | overrides))


def web_modeler_args(**overrides):
    args = dict(host="modeler.cloud.camunda.io", ssl=True, config_file="config.yml", oauth2_platform="KEYCLOAK")
    return oauth_args(**(args | overrides))


def test_token_request_sends_the_audience(token_url):
    """#153: the audience went as a form field named "kwargs" and was never sent."""
    oauth = OAuth2(oauth_args(token_url=token_url, audience="zeebe-api"))
    oauth.authenticate()
    form = RecordingTokenEndpoint.last_form
    assert oauth.access_token() == "token-value"
    assert form["grant_type"] == ["client_credentials"]
    assert form["audience"] == ["zeebe-api"]
    assert "kwargs" not in form


def test_token_request_without_an_audience_sends_none(token_url):
    OAuth2(oauth_args(token_url=token_url)).authenticate()
    form = RecordingTokenEndpoint.last_form
    assert "audience" not in form
    assert "kwargs" not in form


def test_token_request_sends_the_scope(token_url):
    OAuth2(oauth_args(token_url=token_url, scope="wmed-client/.default")).authenticate()
    assert RecordingTokenEndpoint.last_form["scope"] == ["wmed-client/.default"]


def test_saas_web_modeler_uses_camunda_saas_audience():
    web_modeler = WebModeler(web_modeler_args())
    assert web_modeler.oauth.audience == "api.cloud.camunda.io"
    assert web_modeler.oauth.token_url == "https://login.cloud.camunda.io/oauth/token"


def test_self_managed_web_modeler_has_no_audience_by_default():
    web_modeler = WebModeler(web_modeler_args(host="localhost:8070", ssl=False,
                                              token_url="http://localhost:18080/auth/realms/camunda-platform/protocol/openid-connect/token"))
    assert web_modeler.oauth.audience is None


@pytest.mark.parametrize("host", ["modeler.cloud.camunda.io", "localhost:8070"])
def test_audience_setting_wins_over_the_platform(host):
    web_modeler = WebModeler(web_modeler_args(host=host, audience="my-audience", token_url="http://idp/token"))
    assert web_modeler.oauth.audience == "my-audience"


def test_entra_scope_defaults_to_the_client():
    web_modeler = WebModeler(web_modeler_args(oauth2_platform="ENTRA"))
    assert web_modeler.oauth.scope == "wmed-client/.default"
    assert web_modeler.oauth.audience is None


def test_scope_setting_wins_over_the_platform():
    web_modeler = WebModeler(web_modeler_args(oauth2_platform="ENTRA", scope="api://wm/.default"))
    assert web_modeler.oauth.scope == "api://wm/.default"

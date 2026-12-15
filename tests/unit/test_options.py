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

# Unit tests for the on/off options CONTINUE_ON_ERROR and CAMUNDA_WM_SSL (#140). configargparse passes an environment
# variable's value through as a string, so they used to be on for any non-empty value, "false" included.

import argparse
import os
import subprocess
import sys

import pytest

from model_action import none_if_empty, str_to_bool
from web_modeler import WebModeler

ON = ["true", "TRUE", "True", "1", "yes", " true "]
OFF = ["false", "FALSE", "False", "0", "no", ""]


@pytest.mark.parametrize("value", ON)
def test_str_to_bool_on(value):
    assert str_to_bool(value) is True


@pytest.mark.parametrize("value", OFF)
def test_str_to_bool_off(value):
    assert str_to_bool(value) is False


@pytest.mark.parametrize("value", ["maybe", "on", "2", "truthy"])
def test_str_to_bool_rejects_other_values(value):
    with pytest.raises(argparse.ArgumentTypeError):
        str_to_bool(value)


def test_str_to_bool_passes_bools_through():
    # nargs="?" with const=True gives the bare flag the value True, and the default is False.
    assert str_to_bool(True) is True
    assert str_to_bool(False) is False


def parse_ssl(monkeypatch, value=None, argv=()):
    if value is None:
        monkeypatch.delenv("CAMUNDA_WM_SSL", raising=False)
    else:
        monkeypatch.setenv("CAMUNDA_WM_SSL", value)
    return WebModeler.parser.parse_args(list(argv)).ssl


def test_ssl_unset_is_off(monkeypatch):
    assert parse_ssl(monkeypatch) is False


@pytest.mark.parametrize("value", ["true", "1", "yes"])
def test_ssl_env_on(monkeypatch, value):
    assert parse_ssl(monkeypatch, value) is True


@pytest.mark.parametrize("value", ["false", "0", "no", ""])
def test_ssl_env_off(monkeypatch, value):
    assert parse_ssl(monkeypatch, value) is False


def test_ssl_bare_flag_is_on(monkeypatch):
    assert parse_ssl(monkeypatch, argv=["--ssl"]) is True


def test_ssl_flag_with_value(monkeypatch):
    assert parse_ssl(monkeypatch, argv=["--ssl", "false"]) is False


def test_ssl_env_other_value_is_an_error(monkeypatch):
    with pytest.raises(SystemExit) as exit_info:
        parse_ssl(monkeypatch, "maybe")
    assert exit_info.value.code == 2


def test_continue_on_error_rejects_other_values():
    # deploy.py declares its options under __main__, so run it. Parsing fails on the bad value before it connects.
    python_dir = os.path.join(os.path.dirname(__file__), "..", "..", "python")
    env = dict(os.environ, CONTINUE_ON_ERROR="maybe", CLUSTER_HOST="localhost")
    result = subprocess.run([sys.executable, os.path.join(python_dir, "deploy.py")],
                            env=env, capture_output=True, text=True, timeout=60)
    assert result.returncode == 2
    assert "--continue-on-error" in result.stderr
    assert "expected true or false, not 'maybe'" in result.stderr


# Empty settings (#150). CI systems give a variable that references an undefined one an empty value, and configargparse
# passes it through as "", so empty settings have to count as not set.

@pytest.mark.parametrize("value", [None, "", "  "])
def test_none_if_empty_unset(value):
    assert none_if_empty(value) is None


@pytest.mark.parametrize("value", ["https://idp.example.com/token", " zeebe-api ", 0, False])
def test_none_if_empty_keeps_values(value):
    assert none_if_empty(value) == value


SAAS_TOKEN_URL = "https://login.cloud.camunda.io/oauth/token"


def web_modeler(monkeypatch, **env):
    for name in ("CAMUNDA_WM_HOST", "OAUTH2_TOKEN_URL", "OAUTH2_AUDIENCE", "OAUTH2_SCOPE", "OAUTH_PLATFORM"):
        monkeypatch.delenv(name, raising=False)
    for name, value in env.items():
        monkeypatch.setenv(name, value)
    return WebModeler(WebModeler.parser.parse_args([]))


@pytest.mark.parametrize("token_url", [None, "", " "])
def test_saas_uses_the_saas_token_url_when_unset_or_empty(monkeypatch, token_url):
    env = {} if token_url is None else {"OAUTH2_TOKEN_URL": token_url}
    assert web_modeler(monkeypatch, **env).oauth.token_url == SAAS_TOKEN_URL


def test_saas_uses_a_token_url_that_is_set(monkeypatch):
    wm = web_modeler(monkeypatch, OAUTH2_TOKEN_URL="https://idp.example.com/token")
    assert wm.oauth.token_url == "https://idp.example.com/token"


@pytest.mark.parametrize("token_url", [None, ""])
def test_self_managed_needs_a_token_url(monkeypatch, token_url):
    env = {"CAMUNDA_WM_HOST": "modeler.example.com"}
    if token_url is not None:
        env["OAUTH2_TOKEN_URL"] = token_url
    with pytest.raises(ValueError, match="OAuth token url must be specified"):
        web_modeler(monkeypatch, **env)

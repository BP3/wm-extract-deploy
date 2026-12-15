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

from model_action import str_to_bool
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

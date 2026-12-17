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

import pytest

import log_masking


@pytest.fixture(autouse=True)
def no_registered_secrets():
    """Secrets registered with log_masking.add_secret are global, so clear them around every test. Otherwise a
    secret from one test, such as a client secret of "secret", would be masked in the logs of the tests after it."""
    log_masking._secret_values.clear()
    yield
    log_masking._secret_values.clear()

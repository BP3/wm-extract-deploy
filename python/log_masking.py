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
import logging
import re

MASK = "****"

# Patterns for secrets in log messages, whichever library logs them. At DEBUG, requests_oauthlib (used by WMED's own
# OAuth2 class and by pyzeebe) logs the token request's Basic auth header, the token response and the token it got.
_PATTERNS = [
    # Authorization header values: "Bearer <token>", "Basic <base64 of client id:secret>". At least 8 characters, so
    # that prose such as "Basic auth" is left alone
    (re.compile(r"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}"), r"\1 " + MASK),
    # Named values, as JSON ("key": "value"), Python dicts ('key': 'value') and form or query strings (key=value)
    (re.compile(r"""(?i)(["']?\b(?:access_token|refresh_token|id_token|client_secret|password)["']?\s*[:=]\s*["']?)"""
                r"""[^"'&\s,}]+"""), r"\1" + MASK),
    # Any JSON Web Token, wherever it appears
    (re.compile(r"\beyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*"), MASK),
]

# Secret values from WMED's settings, masked wherever they appear, whatever surrounds them
_secret_values = set()


def add_secret(value) -> None:
    """Mask this value wherever it appears in the log. Use it for settings such as client secrets and passwords, so
    that they're masked even in messages the patterns don't recognise."""
    if value:
        _secret_values.add(str(value))


def mask(text: str) -> str:
    """Return the text with every secret in it replaced by MASK."""
    # Longest first, so a secret that contains another is masked whole
    for value in sorted(_secret_values, key=len, reverse=True):
        text = text.replace(value, MASK)
    for pattern, replacement in _PATTERNS:
        text = pattern.sub(replacement, text)
    return text


class SecretMaskingFilter(logging.Filter):
    """Masks secrets in every record a handler writes, including those from other libraries' loggers.

    Attach it to the handler rather than to a logger: a logger's filters don't apply to records from its children,
    while a handler's apply to every record it handles."""

    def filter(self, record: logging.LogRecord) -> bool:
        message = record.getMessage()
        masked = mask(message)
        if masked != message:
            record.msg = masked
            record.args = None
        if record.exc_info and not record.exc_text:
            # The formatter uses exc_text when it's set, so the traceback is written masked
            record.exc_text = mask(logging.Formatter().formatException(record.exc_info))
        elif record.exc_text:
            record.exc_text = mask(record.exc_text)
        return True


def mask_secrets_in_log() -> None:
    """Add the masking filter to the root logger's handlers, which every logger's records reach unless a library turns
    off propagation."""
    for handler in logging.getLogger().handlers:
        if not any(isinstance(f, SecretMaskingFilter) for f in handler.filters):
            handler.addFilter(SecretMaskingFilter())

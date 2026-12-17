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
import argparse
import configargparse
import logging
import sys

from log_masking import mask_secrets_in_log

def str_to_bool(value) -> bool:
    """Parse an on/off setting. configargparse passes an environment variable's value through as a string, so without
    this, any non-empty value, including "false", would turn the option on. Declare such options with
    type=str_to_bool, nargs="?" and const=True, so that the bare flag still turns the option on."""
    if isinstance(value, bool):
        return value
    text = value.strip().lower()
    if text in ("true", "1", "yes"):
        return True
    if text in ("false", "0", "no", ""):
        return False
    raise argparse.ArgumentTypeError(f"expected true or false, not '{value}'")

def none_if_empty(value):
    """configargparse passes an environment variable that is set but empty through as "", not None. CI systems give
    a variable that references an undefined one an empty value, so treat an empty or blank setting as not set (#150)."""
    if value is None or (isinstance(value, str) and value.strip() == ""):
        return None
    return value

class ModelAction:
    parser = configargparse.ArgumentParser(add_help = False)
    parser.add_argument("--log-level", dest="log_level", help = "Log level", env_var = "LOG_LEVEL", default = "ERROR",
                        choices = ["CRITICAL", "ERROR", "WARNING", "INFO", "DEBUG", "NOTSET"], nargs = "?")
    parser.add_argument("--model-path", dest="model_path", help = "Model file path", env_var = "MODEL_PATH", default=".")

    def __init__(self, args):
        super().__init__()
        self.model_path = args.model_path
        logging.basicConfig(stream=sys.stdout, level=args.log_level.upper())
        # Mask secrets in everything logged, as some libraries log tokens and credentials at DEBUG (#97)
        mask_secrets_in_log()

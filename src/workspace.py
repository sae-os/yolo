"""Local workspace operations. Plan decoding always goes through Yolo.Saved."""
import json
import subprocess
import sys


class Failure(Exception):
    def __init__(self, message, code=3):
        super().__init__(message)
        self.code = code


def plan_input(binary, args, saved, trusted):
    if saved is not None:
        if args or not trusted:
            raise Failure("saved plans require --trust-plan and no selection options", 2)
        cmd = ["inspect", "--plan", saved]
    else:
        if trusted or "--help" in args:
            raise Failure("unexpected planning arguments", 2)
        cmd = ["plan", "--strict", *args]
    result = subprocess.run([binary, *cmd, "--json"], stdout=subprocess.PIPE)
    if result.returncode:
        raise Failure("plan verification failed", result.returncode if result.returncode > 0 else 4)
    if not json.loads(result.stdout)["reproducible"]:
        raise Failure("preparation requires a reproducible distribution")
    return result.stdout

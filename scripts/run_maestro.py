"""Launch Maestro on Chrome or Android with public Supabase configuration."""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlparse


ROOT = Path(__file__).resolve().parents[1]
MOBILE = ROOT / "maestro-mobile"
STAGING_URL = "https://jplmrmxibajrvrlhmvkp.supabase.co"


def config_for(mode: str, device: str) -> tuple[Path, int | None]:
    if mode == "local":
        platform = "web" if device == "chrome" else "android"
        return MOBILE / f".local.flutter.{platform}.json", 7357 if device == "chrome" else None
    return MOBILE / "config/cloud-staging.json", 7358 if device == "chrome" else None


def validate_config(path: Path, mode: str, device: str) -> None:
    if not path.is_file():
        if mode == "local":
            raise ValueError(
                "Local config is missing. Start local Supabase with "
                "`npx --no-install supabase start`; the launcher will then "
                "generate the public Flutter config."
            )
        raise ValueError(f"Configuration file is missing: {path}")
    data = json.loads(path.read_text())
    allowed = {"MAESTRO_ENV", "SUPABASE_URL", "SUPABASE_PUBLISHABLE_KEY"}
    if not isinstance(data, dict) or set(data) - allowed:
        raise ValueError("Flutter config contains unsupported or privileged fields.")
    if not {"SUPABASE_URL", "SUPABASE_PUBLISHABLE_KEY"}.issubset(data):
        raise ValueError(
            "Flutter config requires SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY."
        )
    if data.get("MAESTRO_ENV", "local") != mode:
        raise ValueError(f"Flutter config must select {mode} mode.")
    key = data.get("SUPABASE_PUBLISHABLE_KEY")
    if not isinstance(key, str) or not key.startswith("sb_publishable_"):
        raise ValueError("Flutter config requires a public sb_publishable_ key.")
    url = data.get("SUPABASE_URL")
    if not isinstance(url, str):
        raise ValueError("Flutter config requires SUPABASE_URL.")
    parsed = urlparse(url)
    if mode == "local":
        hosts = {"127.0.0.1", "localhost"} if device == "chrome" else {"10.0.2.2"}
        valid_url = (
            parsed.scheme == "http"
            and parsed.hostname in hosts
            and parsed.port == 54321
            and parsed.path in {"", "/"}
            and not parsed.query
            and not parsed.fragment
            and not parsed.username
        )
    else:
        valid_url = url == STAGING_URL
    if not valid_url:
        raise ValueError(f"Flutter config has an invalid {mode} Supabase URL.")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("local", "cloud-staging"))
    parser.add_argument("--device", choices=("chrome", "android"), default="chrome")
    parser.add_argument("--check", action="store_true", help="Validate without launching")
    args = parser.parse_args()
    path, port = config_for(args.mode, args.device)
    if args.mode == "local" and not path.is_file() and not args.check:
        try:
            subprocess.run([sys.executable, str(ROOT / "scripts/write_local_flutter_config.py")], cwd=ROOT, check=True)
        except subprocess.CalledProcessError:
            parser.exit(1, "Maestro configuration error: Could not generate local Flutter config.\n")
    try:
        validate_config(path, args.mode, args.device)
    except (ValueError, OSError, json.JSONDecodeError) as error:
        parser.exit(1, f"Maestro configuration error: {error}\n")
    print(
        f"Maestro {args.mode} on {args.device}: "
        f"public configuration valid ({path.relative_to(ROOT)})",
        flush=True,
    )
    if args.check:
        return
    os.chdir(MOBILE)
    command = ["flutter", "run", "-d", args.device]
    if port is not None:
        command.append(f"--web-port={port}")
    command.append(f"--dart-define-from-file={path}")
    os.execvp("flutter", command)


if __name__ == "__main__":
    main()

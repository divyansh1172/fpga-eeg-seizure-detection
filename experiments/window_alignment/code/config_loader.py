"""
Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
Project: 22-Channel FPGA Seizure Detector
Module: experiments.window_alignment.code.config_loader
Purpose: Loads experiment configuration from JSON (stdlib) or YAML (requires PyYAML).
         Fails loudly if neither JSON nor PyYAML is available instead of silently dropping lists.
"""

import json
from pathlib import Path
from typing import Dict, Any


def load_config(config_path_or_name: str) -> Dict[str, Any]:
    """Loads experiment configuration by filename, path, or key ('1s', '2s')."""
    configs_dir = Path(__file__).resolve().parent.parent / "configs"

    path = Path(config_path_or_name)
    explicit_file = path.is_file()
    if not explicit_file:
        if config_path_or_name in ("1s", "window_1s", "A", "a"):
            candidates = [configs_dir / "window_1s.json", configs_dir / "window_1s.yaml"]
        elif config_path_or_name in ("2s", "window_2s", "B", "b"):
            candidates = [configs_dir / "window_2s.json", configs_dir / "window_2s.yaml"]
        else:
            candidates = [
                configs_dir / f"{config_path_or_name}.json",
                configs_dir / f"{config_path_or_name}.yaml",
                configs_dir / config_path_or_name,
            ]
        path = next((c for c in candidates if c.is_file()), None)
        if path is None:
            raise FileNotFoundError(f"Configuration not found: {config_path_or_name} in {configs_dir}")

    text = path.read_text(encoding="utf-8")
    if path.suffix.lower() == ".json":
        return json.loads(text)

    # Prefer sibling .json only for shorthand key lookups, never override an explicit .yaml path
    if not explicit_file:
        json_alt = path.with_suffix(".json")
        if json_alt.is_file():
            return json.loads(json_alt.read_text(encoding="utf-8"))

    import yaml  # Raises ImportError loudly if PyYAML is missing
    return yaml.safe_load(text)

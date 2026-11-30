#!/usr/bin/env python3
"""Build against this machine's exact Hyprland and Lua headers; never load it.

Exit 2: the environment refuses (GCC or Lua differs from Hyprland's, the pin names another Hyprland, no headers).
Any other failure is a compile error in the source."""

import argparse
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile


def output(*arguments):
    return subprocess.check_output(arguments, text=True).strip()


def load_pin(path):
    """The Hyprland build this source is reviewed for: PIN.json's version, tag and 40-hex commit."""
    pin = json.loads(Path(path).read_text())
    if not all(isinstance(pin.get(key), str) for key in ("version", "tag", "commit")) or not re.fullmatch(r"[0-9a-f]{40}", pin["commit"]):
        raise ValueError(f"{path} needs string version, tag and a 40-hex commit")
    return pin


def abi_marker(header="/usr/include/hyprland/src/version.h"):
    """The string the plugin carries to say what it was built for: Hyprland's own plugin ABI hash (its commit and the
    library minors with patch levels stripped, as __hyprland_api_get_client_hash builds it), prefixed so a byte search finds it."""
    text = Path(header).read_text()

    def define(name):
        match = re.search(rf'#define\s+{name}\s+"([^"]+)"', text)
        if not match:
            raise ValueError(f"{name} is not in {header}")
        return match.group(1)

    def minor(name):
        version = define(name)
        return version[:version.rindex(".")] if "." in version else version

    return (f"goose-abi:{define('GIT_COMMIT_HASH')}_aq_{minor('AQUAMARINE_VERSION')}_hu_{minor('HYPRUTILS_VERSION')}"
            f"_hg_{minor('HYPRGRAPHICS_VERSION')}_hc_{minor('HYPRCURSOR_VERSION')}_hlg_{minor('HYPRLANG_VERSION')}")


def main():
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pin", type=Path, default=here / "PIN.json", help="the pin to build for (default: PIN.json beside this script)")
    parser.add_argument("--output", type=Path, default=here.parents[1] / "home/.local/lib/xhr1s-mouse-release/hyprland-mouse-release.so")
    args = parser.parse_args()
    compiler = shlex.split(os.environ.get("CXX", "c++"))
    compiler_version = output(*compiler, "-dumpfullversion")
    binary_comment = output("readelf", "-p", ".comment", "/usr/bin/Hyprland")
    binary_compiler = re.search(r"GCC: \(GNU\) (\d+\.\d+\.\d+)", binary_comment)
    if not binary_compiler or compiler_version != binary_compiler.group(1):
        parser.error(f"CXX must match Hyprland's GCC {binary_compiler.group(1) if binary_compiler else 'build'}; found {compiler_version}")
    pin = load_pin(args.pin)
    installed = output("pkg-config", "--modversion", "hyprland")
    if installed != pin["version"]:
        parser.error(f"{args.pin.name} pins Hyprland {pin['version']} but {installed} is installed; port the source and update the pin")
    if not output("pkg-config", "--modversion", "lua").startswith("5.5."):
        parser.error("the installed Hyprland build uses Lua 5.5")

    try:
        marker = abi_marker()
    except (OSError, ValueError) as error:
        parser.error(f"cannot read Hyprland's version.h: {error}")
    flags = shlex.split(output("pkg-config", "--cflags", "hyprland", "lua"))
    libraries = shlex.split(output("pkg-config", "--libs", "hyprland", "lua"))
    destination = args.output.resolve()
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".build-", dir=destination.parent) as temporary:
        artifact = Path(temporary) / destination.name
        # Copied compositor callback batches can outlive pluginExit. Keep their
        # invoker/destructor code mapped after our state and listeners are gone.
        command = [*compiler, "-std=c++23", "-O2", "-fPIC", "-fno-gnu-unique", "-shared", "-Wl,-z,nodelete", "-Wall", "-Wextra",
                   f'-DMOUSE_RELEASE_PIN_COMMIT="{pin["commit"]}"', f'-DMOUSE_RELEASE_PIN_TAG="{pin["tag"]}"',
                   f'-DMOUSE_RELEASE_ABI_MARKER="{marker}"', *flags, str(here / "mouse-release.cpp"), "-o", str(artifact), *libraries]
        subprocess.run(command, check=True)
        artifact.chmod(0o755)
        os.replace(artifact, destination)
    print(destination)


if __name__ == "__main__":
    main()

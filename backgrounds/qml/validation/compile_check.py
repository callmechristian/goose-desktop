#!/usr/bin/env python3
"""Compile every installed wallpaper QML file, the production shell.qml included.

    python3 qml/validation/compile_check.py [DIR]    default: the repo mirror's
                                                    home/.config/xhr1s-backgrounds/qml

The production shell.qml hosts a layer-shell PanelWindow per screen, which cannot
run on X11, so it is compiled here rather than run (outputs_check.py runs what it
hosts). This uses goose-deploy's own preflight: a throwaway Quickshell on a private
Xvfb from :200 up, a private runtime directory and no session bus, which compiles
each file as a component and creates nothing. goose-deploy itself preflights only
the desktop shell and the agent UI. The Goose.Ascii and Goose.Gif plugins load from
this checkout's native/ and gif_native/.
"""
import os
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
BACKGROUNDS = HERE.parent.parent
REPO = BACKGROUNDS.parent
MIRROR = REPO / "home/.config/xhr1s-backgrounds/qml"


def main(argv: list) -> int:
    directory = Path(argv[1]).resolve() if len(argv) > 1 else MIRROR
    os.environ["QML_IMPORT_PATH"] = os.pathsep.join([str(BACKGROUNDS / "native"), str(BACKGROUNDS / "gif_native")])
    sys.path.insert(0, str(REPO))
    import deploy  # noqa: E402  (goose-deploy: preflight and qml_files)
    files = deploy.qml_files(directory)
    verdict, problems = deploy.preflight(files)
    for name, cause in problems:
        print("FAIL", name, cause)
    print(f"COMPILE RESULT {len(files) - len(problems) if verdict is not None else 0} of {len(files)} compiled"
          + ("" if verdict is not None else " (the check could not run)"))
    return 0 if verdict else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))

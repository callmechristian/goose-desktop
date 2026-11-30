#!/usr/bin/python3
"""Link Notes controls to the shared, pinned Lucide desktop icons."""
import importlib.util
from pathlib import Path

base = Path(__file__).resolve().parent
shared = Path.home() / '.local/lib/goose-style/lucide.py'
spec = importlib.util.spec_from_file_location('goose_lucide', shared)
icons = importlib.util.module_from_spec(spec)
spec.loader.exec_module(icons)
output = base / 'icons'
output.mkdir(exist_ok=True)
for name in ['plus', 'x', 'list-checks', 'palette', 'folder-open', 'refresh-cw', 'arrow-up-right', 'trash', 'notebook-pen']:
    source = Path(icons.path(name))
    if not source.is_file():
        raise FileNotFoundError(source)
    target = output / f'goose-{name}-symbolic.svg'
    temporary = target.with_suffix('.svg.tmp')
    temporary.unlink(missing_ok=True)
    temporary.symlink_to(source)
    temporary.replace(target)

"""Remove uv's absolute installation prefix from CPython's generated config."""
import ast
from pathlib import Path
import pprint
import sys

path = Path(sys.argv[1])
tree = ast.parse(path.read_text())
assignment, = tree.body
values = ast.literal_eval(assignment.value)
prefix = values["prefix"]
if not Path(prefix).is_absolute() or prefix == "/":
    raise ValueError("Unexpected CPython build prefix")
values.pop("abs_builddir", None)
values.pop("abs_srcdir", None)
for key, value in values.items():
    if isinstance(value, str):
        values[key] = value.replace(prefix, "@APP_PYTHON@")
path.write_text(
    "import sys\n\nbuild_time_vars = " + pprint.pformat(values) +
    "\nfor key, value in build_time_vars.items():\n"
    "    if isinstance(value, str):\n"
    "        build_time_vars[key] = value.replace('@APP_PYTHON@', sys.prefix)\n"
)

"""Optional separate Python environment for the PDF reader. Read only first pages, never links."""
from __future__ import annotations

import json
from pathlib import Path
import sys

from pypdf import PdfReader
from pypdf.errors import PdfReadError


def first_page(path):
    try:
        with path.open("rb") as stream:
            pdf = PdfReader(stream, strict=False)
            if pdf.is_encrypted or not len(pdf.pages):
                return ""
            return (pdf.pages[0].extract_text() or "").strip()
    except (PdfReadError, ValueError, IndexError, OSError):
        return ""


if __name__ == "__main__":
    root = Path(sys.argv[1])
    pages = {}
    for folder in (root, root / "mem-train/papers"):
        if folder.is_symlink() or not folder.resolve().is_relative_to(root.resolve()):
            continue
        for path in sorted(folder.glob("*.pdf")):
            if path.is_file() and not path.is_symlink():
                pages[str(path.relative_to(root))] = first_page(path)
    print(json.dumps(pages))

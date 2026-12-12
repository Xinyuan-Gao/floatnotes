"""Render the production vector paper artwork as offline editor textures."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parent.parent
source = (root / 'Sources/FloatNotes/PaperThemes.swift').read_text().split('struct LibraryPaperSurface:')[0]
with tempfile.TemporaryDirectory(prefix='floatnotes-paper-art.') as temp:
    main = Path(temp) / 'main.swift'
    main.write_text(source + '\n' + (root / 'tools/generate-paper-themes.swift').read_text())
    subprocess.run(['swift', str(main)], cwd=root, check=True)

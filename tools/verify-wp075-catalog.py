"""Check Swift compiler-extracted keys and localization resources in the release bundle."""

from collections import Counter
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys


TAGS = ("zh-Hans", "zh-Hant", "en")
SPECIFIER = re.compile(r"%%|%(?:([1-9]\d*)\$)?([-+#0 ]*\d*(?:\.\d+)?)(hh|ll|[hlzjtqL])?([@diouxXfFeEgGaAcsp])")


def arguments(value):
    types = {}
    sequential = 0
    for token in SPECIFIER.finditer(value):
        if token[0] == "%%":
            continue
        if token[1]:
            index = int(token[1])
        else:
            sequential += 1
            index = sequential
        code = (token[3] or "") + token[4]
        assert types.setdefault(index, code) == code, (value, index, code)
    return types


def load_strings(path):
    if not path.is_file():
        raise AssertionError(f"Missing {path}")
    data = subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)])
    return json.loads(data)


def main():
    source, emitted, app = map(Path, sys.argv[1:])
    catalog = {tag: load_strings(source / f"{tag}.lproj/Localizable.strings") for tag in TAGS}
    keys = set(catalog[TAGS[0]])
    assert keys and all(set(catalog[tag]) == keys for tag in TAGS), "catalogs have different keys"

    extracted = Counter()
    for file in emitted.glob("*.stringsdata"):
        strings = json.loads(file.read_text())["tables"].get("Localizable", [])
        extracted.update(item["key"] for item in strings)
    assert extracted, "Swift compiler did not extract any localization keys"
    missing = set(extracted) - keys
    assert not missing, f"Swift localization keys missing from catalog: {sorted(missing)!r}"

    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    assert info["CFBundleDevelopmentRegion"] == TAGS[0]
    assert set(info["CFBundleLocalizations"]) == set(TAGS)
    for tag in TAGS:
        packaged = contents / "Resources" / f"{tag}.lproj"
        assert load_strings(packaged / "Localizable.strings") == catalog[tag]
        assert load_strings(packaged / "InfoPlist.strings")["CFBundleDisplayName"].strip()
        for key, translation in catalog[tag].items():
            assert translation.strip(), f"Empty translation for {tag}: {key!r}"
            assert arguments(key) == arguments(translation), (tag, key, translation)
            if tag == "en" and re.search(r"[\u3400-\u9fff]", key):
                assert not re.search(r"[\u3400-\u9fff]", translation), (tag, key, translation)
    print(f"PASS {len(keys)} translations per language, {len(extracted)} Swift keys across "
          f"{sum(extracted.values())} source references, formatting and packaged resources match")


if __name__ == "__main__":
    main()

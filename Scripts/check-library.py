#!/usr/bin/env python3
"""Check the symbols and footprints of this KiCad library against the library standard.

The rules are described in 'Library Standard.md' in the root of the repository. The script only reads the
files and changes nothing.

Usage:
    python3 Scripts/check-library.py [--warnings] [--kicad-footprints DIR]

    --warnings          Also list the warnings, not only their number
    --kicad-footprints  Footprint directory of the KiCad installation (default: KICAD10_FOOTPRINT_DIR or
                        /usr/share/kicad/footprints). Used to resolve footprint links into the KiCad libraries
                        and to find library names that hide a KiCad library

The library nickname of a footprint library is its directory name without '.pretty', the nickname of a symbol
library its file name without '.kicad_sym', as in the library tables of the README.

Exit codes:
    0   No errors (warnings are allowed)
    1   At least one error
"""

import argparse
import collections
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# File format versions written by KiCad 10
SYMBOL_VERSION = "20251024"
FOOTPRINT_VERSION = "20260206"

STANDARD_FIELDS = {"Reference", "Value", "Footprint", "Datasheet", "Description",
                   "ki_keywords", "ki_fp_filters", "ki_locked"}
ORDER_FIELDS = {"manf", "manf#", "mouser#", "tme#", "alt_manf", "alt_manf#", "Config", "assembly"}

# Libraries without real parts: no courtyard, 3D model or component type needed
SPECIAL_LIBRARIES = {"FabDrawings", "Mounting Hole", "Testpoints", "Edge", "CapSense", "Antenna"}

PIN_LENGTHS = {0.0, 2.54, 3.81, 5.08, 7.62}
GRID = 1.27


class Report:
    def __init__(self):
        self.items = collections.defaultdict(list)

    def error(self, rule, item):
        self.items[("error", rule)].append(item)

    def warning(self, rule, item):
        self.items[("warning", rule)].append(item)

    def count(self, level):
        return sum(len(v) for (lvl, _), v in self.items.items() if lvl == level)

    def print(self, show_warnings):
        for (level, rule) in sorted(self.items, key=lambda k: (k[0] != "error", k[1])):
            entries = self.items[(level, rule)]
            print(f"{level.upper()}: {rule} ({len(entries)})")
            if level == "error" or show_warnings:
                for entry in entries:
                    print(f"    {entry}")
        print(f"\n{self.count('error')} errors, {self.count('warning')} warnings")


def read(path):
    with open(path, encoding="utf-8") as file:
        return file.read()


def symbols_of(text):
    """Yield (name, body) of every top-level symbol of a symbol library."""
    for match in re.finditer(r'\n\t\(symbol "([^"]+)"(.*?)(?=\n\t\(symbol "|\n\)\s*$)', text, re.S):
        yield match.group(1), match.group(2)


def footprint_libraries(kicad_footprints):
    own = {os.path.basename(d)[:-len(".pretty")]: d for d in glob.glob(os.path.join(ROOT, "Footprints", "*.pretty"))}
    kicad = {}
    if kicad_footprints and os.path.isdir(kicad_footprints):
        kicad = {os.path.basename(d)[:-len(".pretty")]: d for d in glob.glob(os.path.join(kicad_footprints, "*.pretty"))}
    return own, kicad


def resolve_footprint(link, own, kicad):
    """Return (path, problem) of a footprint link 'Library:Footprint'. The own library wins, like in KiCad."""
    if ":" not in link:
        return None, "no library nickname"
    library, name = link.split(":", 1)
    directory = own.get(library) or kicad.get(library)
    if not directory:
        return None, f"library '{library}' not found"
    path = os.path.join(directory, name + ".kicad_mod")
    if not os.path.exists(path):
        return None, f"footprint not in library '{library}'"
    return path, None


def pad_numbers(path):
    return {n for n, kind in re.findall(r'\(pad "([^"]*)" (\w+)', read(path)) if n and kind != "np_thru_hole"}


def model_exists(model):
    if model.startswith("${KICAD_LIBRARY}/3D/"):
        return os.path.exists(os.path.join(ROOT, model[len("${KICAD_LIBRARY}/"):]))
    if model.startswith("${KICAD10_3DMODEL_DIR}/"):
        base = os.environ.get("KICAD10_3DMODEL_DIR", "/usr/share/kicad/3dmodels")
        if not os.path.isdir(base):
            return True
        return os.path.exists(os.path.join(base, model[len("${KICAD10_3DMODEL_DIR}/"):]))
    return False


def check_symbols(report, own, kicad):
    for path in sorted(glob.glob(os.path.join(ROOT, "Symbols", "*.kicad_sym"))):
        library = os.path.basename(path)[:-len(".kicad_sym")]
        text = read(path)
        version = re.search(r"\(version (\d+)\)", text)
        if not version or version.group(1) != SYMBOL_VERSION:
            report.error("Symbol library not in the KiCad 10 format (kicad-cli sym upgrade)", library)

        for name, body in symbols_of(text):
            ident = f"{library}:{name}"
            fields = dict(re.findall(r'\n\t\t\(property "([^"]+)" "([^"]*)"', body))
            derived = "(extends " in body

            for field, value in fields.items():
                if value != value.strip():
                    report.error("Field with leading or trailing spaces", f"{ident} {field}={value!r}")
            unknown = sorted(set(fields) - STANDARD_FIELDS - ORDER_FIELDS)
            if unknown:
                report.error("Field not part of the standard", f"{ident} {unknown}")

            reference = fields.get("Reference", "")
            if not re.fullmatch(r"[A-Z]+", reference):
                report.error("Reference must be letters only, without number or '?'", f'{ident} "{reference}"')
            elif reference == "U":
                report.error("Reference 'U' instead of 'IC'", ident)
            if not derived and not fields.get("Value", "").strip():
                report.error("Empty value", ident)
            if not fields.get("Datasheet", "").strip():
                report.warning("No datasheet", ident)
            if not fields.get("Description", "").strip():
                report.warning("No description", ident)

            pins = re.findall(r'\(pin \w+ \w+\s*\(at ([-\d.]+) ([-\d.]+)(?: [-\d.]+)?\)\s*\(length ([\d.]+)\)'
                              r'.*?\(number "([^"]*)"', body, re.S)
            lengths = sorted({float(p[2]) for p in pins} - PIN_LENGTHS)
            if lengths:
                report.warning("Pin length not 2.54, 3.81, 5.08 or 7.62 mm", f"{ident} {lengths}")
            off_grid = [p[3] for p in pins
                        if any(abs(round(float(v) / GRID) * GRID - float(v)) > 1e-3 for v in (p[0], p[1]))]
            if off_grid:
                report.error("Pin not on the 1.27 mm grid", f"{ident} pins {off_grid[:8]}")

            jumpers = "(duplicate_pin_numbers_are_jumpers yes)" in body
            for unit in re.finditer(r'\n\t\t\(symbol "[^"]+_(\d+)_(\d+)"(.*?)\n\t\t\)', body, re.S):
                unit_pins = re.findall(r'\(pin \w+ \w+\s*\(at ([-\d.]+) ([-\d.]+)[^)]*\)\s*\(length [^)]*\)'
                                       r'(\s*\(hide yes\))?.*?\(number "([^"]*)"', unit.group(3), re.S)
                by_number = collections.defaultdict(list)
                for x, y, hidden, number in unit_pins:
                    by_number[number].append(((x, y), bool(hidden)))
                # Stacked pins: same position, at most one of them visible
                duplicates = sorted(n for n, entries in by_number.items() if len(entries) > 1 and not (
                    len({e[0] for e in entries}) == 1 and sum(not e[1] for e in entries) <= 1))
                if duplicates and not jumpers:
                    report.warning("Pin number used more than once in a unit (check stacked pins)",
                                   f"{ident} unit {unit.group(1)}: {duplicates[:8]}")

            if derived:
                continue
            link = fields.get("Footprint", "")
            if not link:
                if pins:
                    report.warning("No footprint", ident)
                continue
            footprint, problem = resolve_footprint(link, own, kicad)
            if problem:
                report.error("Footprint link can not be resolved", f"{ident} -> {link} ({problem})")
                continue
            symbol_pins = {p[3] for p in pins}
            pads = pad_numbers(footprint)
            if symbol_pins - pads:
                report.error("Symbol pin without pad in the footprint",
                             f"{ident} -> {link}: {sorted(symbol_pins - pads)[:8]}")
            # Unconnected mechanical pads (MP1, MP2, ...) need no pin
            unused = {p for p in pads - symbol_pins if not re.fullmatch(r"MP\d*", p)}
            if symbol_pins and unused:
                report.warning("Pad without symbol pin (check exposed and mounting pads)",
                               f"{ident} -> {link}: {sorted(unused)[:8]}")


def check_footprints(report):
    for path in sorted(glob.glob(os.path.join(ROOT, "Footprints", "*.pretty", "*.kicad_mod"))):
        library = os.path.basename(os.path.dirname(path))[:-len(".pretty")]
        name = os.path.basename(path)[:-len(".kicad_mod")]
        ident = f"{library}:{name}"
        text = read(path)
        special = library in SPECIAL_LIBRARIES or name.endswith("-Dummy")

        header = re.search(r'\(footprint "([^"]+)"', text)
        if not header:
            report.error("Footprint not in the KiCad 10 format (kicad-cli fp upgrade)", ident)
            continue
        version = re.search(r"\(version (\d+)\)", text)
        if not version or version.group(1) != FOOTPRINT_VERSION:
            report.error("Footprint not in the KiCad 10 format (kicad-cli fp upgrade)", ident)
        if header.group(1) != name:
            report.error("Footprint name differs from the file name", f'{ident} "{header.group(1)}"')

        def field(field_name):
            match = re.search(rf'\(property "{field_name}" "([^"]*)"\s*\(at [^)]*\)(?:\s*\(unlocked yes\))?'
                              rf'\s*\(layer "([^"]+)"\)', text)
            return (match.group(1), match.group(2)) if match else (None, None)

        _, reference_layer = field("Reference")
        value, value_layer = field("Value")
        if reference_layer != "F.SilkS":
            report.error("Reference not on F.SilkS", f"{ident} ({reference_layer})")
        if value_layer != "F.Fab":
            report.error("Value not on F.Fab", f"{ident} ({value_layer})")
        if value != name:
            report.error("Value differs from the footprint name", f'{ident} "{value}"')
        if not special and not re.search(r'\(fp_text user "\$\{REFERENCE\}"\s*\(at [^)]*\)(?:\s*\(unlocked yes\))?'
                                         r'\s*\(layer "F\.Fab"\)', text):
            report.warning("No ${REFERENCE} text on F.Fab", ident)
        if not special:
            if not re.search(r'\(layer "F\.CrtYd"\)', text) and "allow_missing_courtyard" not in text:
                report.warning("No courtyard on F.CrtYd", ident)
            if not re.search(r'\(layer "F\.Fab"\)', text):
                report.warning("No outline on F.Fab", ident)

        models = re.findall(r'\(model "([^"]*)"', text)
        if not models and not special:
            report.warning("No 3D model", ident)
        for model in models:
            if not model.startswith(("${KICAD_LIBRARY}/3D/", "${KICAD10_3DMODEL_DIR}/")):
                report.error("3D model path not ${KICAD_LIBRARY}/3D/ or ${KICAD10_3DMODEL_DIR}/", f"{ident} {model}")
            elif not model_exists(model):
                report.error("3D model file missing", f"{ident} {model}")

        attributes = (re.search(r"\n\t\(attr ([^)]*)\)", text) or [None, ""])[1].split()
        # Board-only footprints (antennas, test points, sensor patterns) are no assembled parts
        board_only = {"exclude_from_bom", "exclude_from_pos_files"} <= set(attributes)
        component_type = attributes[0] if attributes and attributes[0] in ("smd", "through_hole") else None
        pads = re.findall(r'\(pad "([^"]*)" (\w+) \w+(.*?)\n\t\)', text, re.S)
        smd_numbers = {n for n, kind, _ in pads if kind == "smd"}
        # Plated holes with the number of an SMD pad are thermal vias of an exposed pad
        through_hole = any(kind == "thru_hole" and n not in smd_numbers for n, kind, _ in pads)
        # Press-fit parts (e.g. light pipes) only have non-plated holes and are inserted like leaded parts
        press_fit = bool(pads) and all(kind == "np_thru_hole" for _, kind, _ in pads)
        if not pads and not special:
            report.error("Footprint without pads", ident)
        if pads and not special and not board_only and component_type is None:
            report.error("No component type (smd or through_hole)", ident)
        elif component_type == "smd" and through_hole and not special:
            report.warning("Type smd with plated through-hole pads (check retention pegs and shield tabs)", ident)
        elif component_type == "through_hole" and not through_hole and not press_fit and not special:
            report.error("Type through_hole without plated through-hole pads", ident)

        for number, kind, body in pads:
            layers = re.search(r"\(layers ([^)]*)\)", body).group(1)
            if kind in ("smd", "thru_hole") and ".Cu" in layers and ".Mask" not in layers:
                report.warning("Copper pad without solder mask opening", f"{ident} pad {number}")

        for number, kind, body in pads:
            layers = re.search(r"\(layers ([^)]*)\)", body).group(1)
            if kind != "smd" or "Paste" not in layers:
                continue
            others = [b for n, k, b in pads if k == "smd" and n != number]
            # Several pads with the same number: the pad is already split (e.g. ground pads of modules)
            if not others or sum(1 for n, k, _ in pads if n == number) > 1:
                continue
            size = re.search(r"\(size ([\d.]+) ([\d.]+)\)", body)
            area = float(size.group(1)) * float(size.group(2))
            median = sorted(float(s.group(1)) * float(s.group(2))
                            for s in (re.search(r"\(size ([\d.]+) ([\d.]+)\)", b) for b in others))[len(others) // 2]
            position = re.search(r"\(at ([-\d.]+) ([-\d.]+)", body)
            central = abs(float(position.group(1))) < 0.5 and abs(float(position.group(2))) < 0.5
            if central and area >= 1.0 and area >= 3 * median and len(pads) >= 5:
                report.warning("Exposed pad with full solder paste (split it into windows)", f"{ident} pad {number}")


def check_names(report, own, kicad):
    for name in sorted(set(own) & set(kicad)):
        report.error("Footprint library hides a KiCad library with the same name", name)
    kicad_symbols = os.path.join(os.path.dirname(next(iter(kicad.values()), "/usr/share/kicad/footprints/x")),
                                 "..", "symbols")
    if os.path.isdir(kicad_symbols):
        for path in sorted(glob.glob(os.path.join(ROOT, "Symbols", "*.kicad_sym"))):
            if os.path.exists(os.path.join(kicad_symbols, os.path.basename(path))):
                report.error("Symbol library hides a KiCad library with the same name",
                             os.path.basename(path)[:-len(".kicad_sym")])


def main():
    parser = argparse.ArgumentParser(description="Check the library against 'Library Standard.md'.")
    parser.add_argument("--warnings", action="store_true", help="also list the warnings")
    parser.add_argument("--kicad-footprints",
                        default=os.environ.get("KICAD10_FOOTPRINT_DIR", "/usr/share/kicad/footprints"),
                        help="footprint directory of the KiCad installation")
    args = parser.parse_args()

    own, kicad = footprint_libraries(args.kicad_footprints)
    if not kicad:
        print(f"Note: KiCad footprints not found in '{args.kicad_footprints}', links into the KiCad libraries "
              "are reported as errors", file=sys.stderr)
    report = Report()
    check_names(report, own, kicad)
    check_symbols(report, own, kicad)
    check_footprints(report)
    report.print(args.warnings)
    return 1 if report.count("error") else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Generate the Health data catalog from the iOS SDK's HealthKit headers.

HealthKit has no API that lists its data types, so the catalog is generated from HKTypeIdentifiers.h, which
annotates every quantity type with its canonical unit and aggregation style. Re-run after updating Xcode to pick up
new types; the app hides types the running iOS version does not know.

    scripts/generate-health-catalog.py            # uses `xcrun --sdk iphoneos --show-sdk-path`
    scripts/generate-health-catalog.py PATH/TO/HKTypeIdentifiers.h

Writes Packages/PulseExporterKit/Sources/PulseExporterCore/Health/HealthCatalog+Generated.swift and
docs/HEALTH_DATA.md. Wire keys are derived from identifiers and must never change for an existing type.
"""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SWIFT_OUT = os.path.join(ROOT, "Packages/PulseExporterKit/Sources/PulseExporterCore/Health/HealthCatalog+Generated.swift")
DOC_OUT = os.path.join(ROOT, "docs/HEALTH_DATA.md")

# Header section comment -> catalog section.
SECTIONS = {
    "Fitness": "activity", "Heart": "heart", "Sleep": "sleep", "Respiratory": "respiratory",
    "Vital Signs": "vitalSigns", "Body Measurements": "body", "Mobility": "mobility", "Nutrition": "nutrition",
    "Hearing Health": "hearing", "Mindfulness": "mindfulness", "Reproductive Health": "reproductiveHealth",
    "Symptoms": "symptoms", "Other": "other",
}

# HealthKit unit string used for reading -> (unit used instead, key suffix). Per-second rates read per minute.
UNITS = {
    "count": ("count", ""), "%": ("%", "pct"), "kg": ("kg", "kg"), "g": ("g", "g"), "m": ("m", "m"),
    "cm": ("cm", "cm"), "ms": ("ms", "ms"), "min": ("min", "min"), "kcal": ("kcal", "kcal"), "mL": ("mL", "ml"),
    "L": ("L", "l"), "L/min": ("L/min", "l_min"), "W": ("W", "w"), "S": ("S", "siemens"), "m/s": ("m/s", "m_s"),
    "count/min": ("count/min", "per_min"), "count/s": ("count/min", "per_min"), "degC": ("degC", "c"),
    "dBASPL": ("dBASPL", "dba"), "mmHg": ("mmHg", "mmhg"), "mg/dL": ("mg/dL", "mg_dl"), "IU": ("IU", "iu"),
    "ml/(kg*min)": ("ml/(kg*min)", "ml_kg_min"), "kcal/(kg*hr)": ("kcal/(kg*hr)", "kcal_kg_hr"),
    "appleEffortScore": ("appleEffortScore", ""), "": ("count", ""),
}

# Titles that read badly when derived from the identifier.
TITLES = {
    "HeartRateVariabilitySDNN": "Heart rate variability (SDNN)", "VO2Max": "Cardio fitness (VO₂ max)",
    "AppleExerciseTime": "Exercise minutes", "AppleStandTime": "Stand minutes", "AppleMoveTime": "Move minutes",
    "AppleStandHour": "Stand hours", "BasalEnergyBurned": "Resting energy", "UVExposure": "UV exposure",
    "AppleSleepingWristTemperature": "Sleeping wrist temperature", "HeartRateRecoveryOneMinute": "Cardio recovery",
    "AppleSleepingBreathingDisturbances": "Breathing disturbances", "AppleWalkingSteadiness": "Walking steadiness",
    "AppleWalkingSteadinessEvent": "Walking steadiness notifications", "ForcedExpiratoryVolume1": "Forced expiratory volume (1 s)",
    "SleepAnalysis": "Sleep and sleep stages", "NikeFuel": "NikeFuel", "DistanceWalkingRunning": "Walking + running distance",
    "WalkingHeartRateAverage": "Walking heart rate average", "BodyMassIndex": "Body mass index",
    "StepCount": "Steps", "BodyMass": "Weight",
}

# Measured while asleep: read over the sleep window (18:00 the day before until 18:00) instead of the calendar day.
SLEEP_WINDOW = {"AppleSleepingWristTemperature", "AppleSleepingBreathingDisturbances", "SleepAnalysis"}

# Constants whose string value is not their name (renamed in the SDK; the value is what HealthKit and settings use).
# Found by resolving every constant in HealthKit; PulseExporterTests/HealthCatalogTests fails if one is missing here.
RAW_IDENTIFIERS = {
    "HKCategoryTypeIdentifierEnvironmentalAudioExposureEvent": "HKCategoryTypeIdentifierAudioExposureEvent",
}

# Readings that belong with sleep in the picker, whatever header section they are listed in.
SECTION_OVERRIDES = {"AppleSleepingWristTemperature": "sleep", "AppleSleepingBreathingDisturbances": "sleep"}

DEFAULTS = {
    "StepCount", "DistanceWalkingRunning", "DistanceCycling", "FlightsClimbed", "ActiveEnergyBurned",
    "AppleExerciseTime", "HeartRate", "RestingHeartRate", "WalkingHeartRateAverage", "HeartRateVariabilitySDNN",
    "SleepAnalysis",
}


def snake(name):
    s = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "_", name)
    s = re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", "_", s)
    return s.lower()


def title(name):
    if name in TITLES:
        return TITLES[name]
    spaced = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", " ", name)
    spaced = re.sub(r"(?<=[A-Z])(?=[A-Z][a-z])", " ", spaced)
    # Lowercase ordinary capitalized words; keep acronyms and tokens like "B12" as they are.
    words = [w.lower() if re.fullmatch(r"[A-Z][a-z]+", w) else w for w in spaced.split(" ")]
    text = " ".join(words)
    return text[:1].upper() + text[1:]


def main():
    header = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip(),
        "System/Library/Frameworks/HealthKit.framework/Headers/HKTypeIdentifiers.h")
    sdk = re.search(r"/([A-Za-z]+OS[0-9.]+)\.sdk/", header)
    lines = open(header).read().splitlines()

    section, block, entries = None, None, []
    for line in lines:
        m = re.match(r"/\*\s*(HK\w+) Identifiers\s*\*/", line.strip())
        if m:
            block = m.group(1)
            continue
        if re.match(r"/\*\s*Deprecated\s*\*/", line.strip()):
            block = None
            continue
        m = re.match(r"// ([A-Za-z ]+)$", line.strip())
        if m:
            section = SECTIONS.get(m.group(1).strip())
            continue
        if "DEPRECATED" in line:
            continue
        if block == "HKQuantityType":
            m = re.search(r"const HKQuantityTypeIdentifier(\w+) .*?// ([^,]*), (\w+)", line)
            if not m:
                continue
            name, unit, style = m.groups()
            if unit.strip() not in UNITS:
                sys.exit(f"unknown unit {unit!r} for {name}: add it to UNITS")
            read_unit, suffix = UNITS[unit.strip()]
            entries.append(dict(kind="quantity", id=RAW_IDENTIFIERS.get("HKQuantityTypeIdentifier" + name, "HKQuantityTypeIdentifier" + name), name=name, section=section,
                                unit=read_unit, suffix=suffix, cumulative=(style == "Cumulative"),
                                percent=(read_unit == "%")))
        elif block == "HKCategoryType":
            m = re.search(r"const HKCategoryTypeIdentifier(\w+) .*?// (\w+)", line)
            if not m:
                continue
            name, value_type = m.groups()
            kind = "sleep" if name == "SleepAnalysis" else "category"
            entries.append(dict(kind=kind, id=RAW_IDENTIFIERS.get("HKCategoryTypeIdentifier" + name, "HKCategoryTypeIdentifier" + name), name=name, section=section,
                                severity=(value_type == "HKCategoryValueSeverity")))

    for e in entries:
        e["section"] = SECTION_OVERRIDES.get(e["name"], e["section"])
    if not entries or any(e["section"] is None for e in entries):
        sys.exit("parse failed: no entries or an entry without a section")

    def keys(e):
        base = snake(e["name"])
        if e["kind"] == "quantity":
            suffix = ("_" + e["suffix"]) if e["suffix"] else ""
            if e["cumulative"]:
                return [base + suffix]
            return [f"{base}_avg{suffix}", f"{base}_min{suffix}", f"{base}_max{suffix}"]
        if e["kind"] == "sleep":
            return []  # SleepAggregator.keys
        return [f"{base}_count", f"{base}_duration_min"] + ([f"{base}_max_severity"] if e["severity"] else [])

    all_keys = [k for e in entries for k in keys(e)]
    dupes = {k for k in all_keys if all_keys.count(k) > 1}
    if dupes:
        sys.exit(f"duplicate wire keys: {sorted(dupes)}")

    def swift_string(s):
        return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'

    out = [
        "// Generated by scripts/generate-health-catalog.py from " + (sdk.group(1) if sdk else "the iOS SDK") + ". Do not edit.",
        "// swift-format-ignore-file",
        "",
        "extension HealthCatalog {",
        "    static let generated: [HealthDataType] = [",
    ]
    for e in entries:
        common = (f"{swift_string(e['id'])}, section: .{e['section']}, title: {swift_string(title(e['name']))}, "
                  f"key: {swift_string(snake(e['name']))}")
        flags = ", sleepWindow: true" if e["name"] in SLEEP_WINDOW else ""
        flags += ", isDefault: true" if e["name"] in DEFAULTS else ""
        if e["kind"] == "quantity":
            out.append(f"        .quantity({common}, unit: {swift_string(e['unit'])}, keyUnit: {swift_string(e['suffix'])}, "
                       f"cumulative: {str(e['cumulative']).lower()}{flags}),")
        elif e["kind"] == "sleep":
            out.append(f"        .sleep({common}{flags}),")
        else:
            out.append(f"        .category({common}, severity: {str(e['severity']).lower()}{flags}),")
    out += ["    ]", "}", ""]
    open(SWIFT_OUT, "w").write("\n".join(out))

    # Documentation table.
    order = list(dict.fromkeys(SECTIONS.values()))
    doc = ["# Health data catalog", "",
           f"Generated by `scripts/generate-health-catalog.py` from {sdk.group(1) if sdk else 'the iOS SDK'}. "
           "Each row is one selectable item in Settings → Sensors and events → Data to include. Keys appear in "
           "`health.daily_summary` `metrics` only when the day had data. "
           "See [EVENT_SCHEMA.md](EVENT_SCHEMA.md#health) for how values are computed.", ""]
    titles = {"activity": "Activity", "heart": "Heart", "sleep": "Sleep", "respiratory": "Respiratory",
              "vitalSigns": "Vital signs", "body": "Body measurements", "mobility": "Mobility", "nutrition": "Nutrition",
              "hearing": "Hearing", "mindfulness": "Mindfulness", "reproductiveHealth": "Reproductive health",
              "symptoms": "Symptoms", "other": "Other"}
    extra = {"activity": [("Workouts", "HKWorkoutTypeIdentifier", "`workouts_count`, `workouts_duration_min`, `workouts_active_energy_kcal`, `workouts_distance_m`")],
             "mindfulness": [("State of mind", "HKDataTypeIdentifierStateOfMind", "`state_of_mind_count`, `state_of_mind_valence_avg`, `state_of_mind_valence_min`, `state_of_mind_valence_max`")]}
    for sec in order:
        rows = [e for e in entries if e["section"] == sec]
        if not rows and sec not in extra:
            continue
        doc += [f"## {titles[sec]}", "", "| Data | Identifier | Keys |", "|---|---|---|"]
        for t, ident, k in extra.get(sec, []):
            doc.append(f"| {t} | `{ident}` | {k} |")
        for e in rows:
            ks = keys(e) if e["kind"] != "sleep" else ["sleep_asleep_min", "sleep_in_bed_min", "sleep_awake_min",
                                                       "sleep_core_min", "sleep_deep_min", "sleep_rem_min"]
            mark = " (default)" if e["name"] in DEFAULTS else ""
            doc.append(f"| {title(e['name'])}{mark} | `{e['id']}` | " + ", ".join(f"`{k}`" for k in ks) + " |")
        doc.append("")
    open(DOC_OUT, "w").write("\n".join(doc))
    print(f"{len(entries)} types, {len(all_keys)} keys -> {os.path.relpath(SWIFT_OUT, ROOT)}, {os.path.relpath(DOC_OUT, ROOT)}")


if __name__ == "__main__":
    main()

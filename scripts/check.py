#!/usr/bin/env python3
"""Static invariants for SideStoreCN (runs on any OS, no Xcode required).

Checks the contracts that C++/Swift compilation and CI symbol checks rely on,
so a change made on Windows can be validated before pushing to GitHub Actions.
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
fails = []


def check(name, cond, detail=""):
    if cond:
        print("OK   " + name)
    else:
        print("FAIL " + name + ((": " + detail) if detail else ""))
        fails.append(name)


def read(rel):
    with open(os.path.join(ROOT, rel), encoding="utf-8") as f:
        return f.read()


version = read("VERSION").strip()
check("VERSION format", re.match(r"^\d+\.\d+\.\d+$", version) is not None, version)

readme = read("README.md")
check("README badge version", ("version-%s-" % version) in readme, version)
check("README directory version", re.search(r"\| `VERSION` \|.*" + re.escape(version), readme) is not None, version)

zh = json.loads(read("Resources/zh-Hans.json")).get("translations", {})
zhm = json.loads(read("Resources/zh-Hans.min.json")).get("translations", {})
check("zh-Hans.json entries", len(zh) > 1000, str(len(zh)))
check("min.json == zh-Hans.json", zh == zhm, "%d vs %d" % (len(zh), len(zhm)))
check("entries are non-empty strings",
      all(isinstance(k, str) and isinstance(v, str) and k and v for k, v in zh.items()))

# Swift bridge: every @_silgen_name wrapper must be declared and rebound in SwiftUIImports.m.
swift = read("Sources/SwiftUITextBridge.swift")
imports = read("Sources/SwiftUIImports.m")
wrappers = re.findall(r'@_silgen_name\("([A-Za-z0-9_]+)"\)', swift)
expected = [
    "SCNSwiftUITextStringProtocol", "SCNSwiftUIKeyLiteral", "SCNSwiftUIKeyValue",
    "SCNSwiftFontSystem", "SCNSwiftFontSystemOptional", "SCNSwiftFontHeadline",
]
check("Swift wrappers present", sorted(wrappers) == sorted(expected), str(wrappers))
for w in expected:
    check("declared in SwiftUIImports.m: " + w, re.search(r"extern void %s\(" % w, imports) is not None)

# Every original SwiftUI symbol used for litehook rebinding must be present.
orig_symbols = [
    "_$s7SwiftUI4TextVyACxcSyRzlufC",
    "_$s7SwiftUI18LocalizedStringKeyV13stringLiteralACSS_tcfC",
    "_$s7SwiftUI18LocalizedStringKeyVyACSScfC",
    "_$s7SwiftUI4FontV6system4size6weight6designAC12CoreGraphics7CGFloatV_AC6WeightVAC6DesignOtFZ",
    "_$s7SwiftUI4FontV6system4size6weight6designAC12CoreGraphics7CGFloatV_AC6WeightVSgAC6DesignOSgtFZ",
    "_$s7SwiftUI4FontV8headlineACvgZ",
]
for sym in orig_symbols:
    check("rebind symbol: " + sym, sym in imports)

# C ABI between Swift and Objective-C++.
header = read("Sources/SCNSwiftUIBridge.h")
mm = read("Sources/SideStoreCN.mm")
for fn in ["SCNTranslateSwiftUIText", "SCNNotifySwiftUIFontBridge"]:
    check("header declares " + fn, fn in header)
    check("mm defines " + fn, re.search(r'extern "C"[^;{]*\b%s\s*\(' % fn, mm) is not None)

# Typography policy markers (account labels / credits rows / cached 17pt fonts).
for marker in ["SCNAccountFieldTexts", "SCNCreditsRoleTexts", "SCNCreditsValueTexts",
               "SCNMediumFontForSize", "SCNRegularFontForSize", "SCNFontMatchesTarget",
               "SCNHideOverlayWindowForLabel"]:
    check("font policy: " + marker, marker in mm)
check("font bridge version field", "swiftUIFontBridgeVersion" in mm and "swiftUIFontBridgeVersion" in readme)
# Weight comparison must not rely on UIFont -isEqual: (Regular == Medium there).
check("font weight uses descriptor trait", "UIFontWeightTrait" in mm and "SCNFontMatchesTarget" in mm)
# Candidate-text filtering must not gate settings-row detection (v1.2.5 first
# draft skipped rows such as "Change App Icon" / "Date" / "Send Feedback").
check("candidate filter decoupled from settings-row detection",
      "BOOL maybeSettingsRow = SCNIsBoldSystem17Font(font);" in mm and
      "!textCandidate && SCNIsBoldSystem17Font" not in mm)
# Titles must be translated before the original viewWillAppear: (iOS 26 bar layout).
m = re.search(r"static void SCNHookViewWillAppear\(.*?^\}", mm, re.S | re.M)
seg = m.group(0) if m else ""
check("viewWillAppear translates titles before original",
      0 <= seg.find("navTitle") < seg.find("SCNOriginalViewWillAppear"))
# Version watermark: only label is not enough, its alert-level window must be hidden.
check("overlay window hiding is class-guarded",
      "SCNHideOverlayWindowForLabel" in mm and "PassthroughWindow" in mm)
agents = read("AGENTS.md")
check("AGENTS.md mentions current version", ("v%s" % version) in agents)
check("AGENTS.md last-updated matches VERSION", ("最后更新：v%s" % version) in agents)
for field in ["uiFontPolicyVersion", "uiFontMediumHits", "uiFontRegularHits",
              "lateNavTitleFixes", "lateTabTitleFixes", "sideStoreDetectedAt"]:
    check("status field: " + field, field in mm and field in readme)

# Guard against duplicate colons in case labels (e.g. "case 0x8BB8: /* 许 */:"),
# which broke the v1.2.5 build and cannot be caught by clang on Windows.
bad_cases = []
for lineno, line in enumerate(mm.splitlines(), 1):
    stripped = re.sub(r"/\*.*?\*/", "", line).strip()
    if not stripped.startswith("case "):
        continue
    for seg in re.split(r"\bcase\b", stripped)[1:]:
        if seg.count(":") != 1:
            bad_cases.append(lineno)
            break
check("each case label has exactly one colon", not bad_cases, str(bad_cases))

# Removed legacy callback API must stay gone.
for name in ["SCNRegisterSwiftUICallback", "SCNTranslateSwiftUIKey", "SCNSwiftUIBridgeCallback"]:
    check("legacy symbol removed: " + name, name not in mm and name not in read("scripts/build.sh"))

# CI checks the exported symbols that actually exist in current sources.
for wf in [".github/workflows/build-macos-15-intel.yml", ".github/workflows/build-macos-26-intel.yml"]:
    text = read(wf)
    for sym in ["_SCNTranslateSwiftUIText", "_SCNNotifySwiftUIFontBridge", "_SCNSwiftFontSystem"]:
        check("%s checks %s" % (wf.split("/")[-1], sym), sym in text)
    check("%s runs scripts/check.py" % wf.split("/")[-1], "scripts/check.py" in text)

# Workflow YAML uses only LF and no tabs inside the build script.
for wf in [".github/workflows/build-macos-15-intel.yml", ".github/workflows/build-macos-26-intel.yml"]:
    raw = open(os.path.join(ROOT, wf), "rb").read()
    check(wf.split("/")[-1] + " LF only", b"\r\n" not in raw)

if fails:
    print("\n%d check(s) failed." % len(fails))
    sys.exit(1)
print("\nAll static checks passed.")

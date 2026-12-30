#!/usr/bin/env python3
"""Static invariants for SideStoreCN (runs locally and in CI before build)."""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(ROOT)

failures = []


def check(name, cond, detail=""):
    if not cond:
        failures.append(name + ((" -> " + str(detail)) if detail else ""))
    print(("OK   " if cond else "FAIL ") + name)


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


version = read("VERSION").strip()
readme = read("README.md")
agents = read("AGENTS.md")
mm = read("Sources/SideStoreCN.mm")
build_sh = read("scripts/build.sh")
wf15 = read(".github/workflows/build-macos-15-intel.yml")
wf26 = read(".github/workflows/build-macos-26-intel.yml")

check("VERSION format", re.fullmatch(r"\d+\.\d+\.\d+", version) is not None, version)
check("README badge matches VERSION", ("version-%s-2ea44f" % version) in readme)
check("README build log mentions VERSION", ("build=%s" % version) in readme)
check("AGENTS last-updated matches VERSION", ("最后更新：v%s" % version) in agents)
check("AGENTS build log mentions VERSION", ("build=%s" % version) in agents)
check("SCNBuildTag matches VERSION",
      re.search(r'SCNBuildTag\[\]\s*=\s*"%s"' % re.escape(version), mm) is not None)

full = json.load(open("Resources/zh-Hans.json", encoding="utf-8"))
mini = json.load(open("Resources/zh-Hans.min.json", encoding="utf-8"))
check("zh-Hans dictionaries identical", full.get("translations") == mini.get("translations"))
check("dictionary entry count is 2045", len(full["translations"]) == 2045,
      len(full["translations"]))

# --- runtime scope: v1.2.3 baseline, lean hot paths ---
for marker in ["SCNCreditsValueTexts", "SCNFontMatches", "SCNApplyLabelFont",
               "SCNApplyVersionOverlayTransparency", "SCNVersionOverlayTransparent",
               "SCNNoteVersionOverlayTransparent", "SCNStatusQueue",
               "SCNScheduleStatusRefresh", "SCNWritePreloadEntry",
               "SCNSchedulePreloadRearm", "SCNLaunchHomePath",
               "SCNTranslateSwiftUIText", "SCNNotifySwiftUIFontBridge"]:
    check("symbol present: " + marker, marker in mm)

# Credits: only the three right-column values are re-weighted, to Medium.
m = re.search(r"SCNCreditsValueTexts\(void\).*?return texts;", mm, re.S)
credits_block = m.group(0) if m else ""
for text in ["SideStore 团队", "SideStore Team", "Fabian (thdev)", "Chris (LitRitt)"]:
    check("credits value present: " + text, ('"%s"' % text) in credits_block)
for banned in ["开发者", "界面设计器", "资源设计器", "许可证", "Developers", "UI Designer",
               "Asset Designer", "Licenses", "名称", "电子邮箱", "类型", "Name", "Email", "Type"]:
    check("credits set excludes: " + banned, ('"%s"' % banned) not in credits_block)
check("credits target is Medium", "weight:UIFontWeightMedium" in mm)
check("font identity compares fontName", "[font.fontName isEqualToString:target.fontName]" in mm)
check("no UIFont isEqual on rewritten fonts", "[font isEqual:" not in mm)
check("attributed rewrite uses NSFontAttributeName", "NSFontAttributeName" in mm)

# Watermark: only the label's alpha is set to 0; text/frame/window untouched.
check("watermark transparency is alpha 0",
      "if (label.alpha != 0.0) label.alpha = 0.0;" in mm)
check("watermark text replacement removed",
      all(name not in mm for name in ("SCNBlankOverlayText", "SCNBlankOverlayAttributed",
                                      "SCNShouldBlankVersionOverlayText")))
check("no label/window hiding",
      "label.hidden" not in mm and "window.hidden" not in mm and "self.hidden" not in mm)
check("watermark log message", "Version overlay label set to alpha 0" in mm)

# Threading & hot-path hygiene.
check("status writes on one serial queue",
      'dispatch_queue_create("com.sidestorecn.status", DISPATCH_QUEUE_SERIAL)' in mm)
check("status refresh is coalesced", "__atomic_exchange_n(&pending, true" in mm)
init_block = mm.split("static void SCNInitializeDictionary(void)")[-1].split(
    "#pragma mark - Translation Lookup")[0]
check("constructor does not write status synchronously",
      "SCNWriteStatusJSON" not in init_block and "SCNScheduleStatusRefresh();" in init_block)
check("no global-queue status writes", "dispatch_async(dispatch_get_global_queue" not in mm)
check("empty labels skip process detection", "if (text.length == 0) return text;" in mm)
check("settings controller check avoids NSStringFromClass", "NSStringFromClass" not in mm)

# Preload re-arm after main.c consumes the list.
check("preload re-arm dispatched to main queue",
      "SCNSchedulePreloadRearm" in mm and "dispatch_async(dispatch_get_main_queue()" in mm)
check("preload captures launch HOME", "SCNLaunchHome" in mm and "getenv(\"HOME\")" in mm)
check("preload re-arm called from constructor",
      "SCNSchedulePreloadRearm();" in mm.split("SCNBootstrap(void)")[-1])

# Removed mechanisms must not come back (they were slow and/or never visibly worked).
for name in ["SCNShouldHideVersionOverlayLabel", "SCNIsCreditsBlockText",
             "SCNMatchCreditsRowFontIfNeeded", "SCNAccountFieldTexts", "SCNCreditsRoleTexts",
             "SCNDiagRecord", "SCNSetLabelFont", "SCNHookLabelSetFont", "SCNOriginalLabelSetFont",
             "SCNHookViewDidAppear", "SCNReassertTabBarLayout", "SCNSweepAllWindows",
             "SCNRegisterSwiftUICallback", "SCNTranslateSwiftUIKey", "SCNSwiftUIBridgeCallback",
             "SCNBlankOverlayText", "SCNBlankOverlayAttributed", "SCNShouldBlankVersionOverlayText",
             "SCNVersionOverlaySuppressed", "SCNNoteVersionOverlaySuppressed", "versionOverlaySuppressed",
             "uiFontMediumHits", "uiFontPolicyVersion", "lateNavTitleFixes"]:
    check("removed symbol absent: " + name, name not in mm)
for selector in ["@selector(setFont:)", "@selector(viewDidAppear:)", "@selector(didMoveToWindow)"]:
    check("removed hook absent: " + selector, selector not in mm)
check("no diag.json file write", '@"diag.json"' not in mm)

# Export symbols expected by build.sh and both workflows.
expected_syms = ["_SCNTranslateSwiftUIText", "_SCNNotifySwiftUIFontBridge", "_SCNSwiftFontSystem"]
legacy_syms = ["_SCNTranslateSwiftUIKey", "_SCNRegisterSwiftUICallback"]
for sym in expected_syms:
    check("build.sh checks " + sym, sym in build_sh)
    check("15-intel workflow checks " + sym, sym in wf15)
    check("26-intel workflow checks " + sym, sym in wf26)
for sym in legacy_syms:
    check("legacy symbol gone: " + sym,
          all(sym not in t for t in (mm, build_sh, wf15, wf26)))

# CI wiring.
for name, wf in (("15-intel", wf15), ("26-intel", wf26)):
    check("%s workflow runs check.py" % name, "python3 scripts/check.py" in wf)
    check("%s workflow has Static checks" % name, "name: Static checks" in wf)

# Status file fields.
for field in ["buildTag", "versionOverlayTransparent", "sideStoreProcess",
              "preloadedBeforeLC", "swiftUITextBridgeHit", "swiftUIFontBridgeHit"]:
    check("status field: " + field, field in mm and field in readme)

# Guard against duplicate colons in switch case labels (v1.2.5 build failure).
for stripped in [l.strip() for l in mm.splitlines() if l.strip().startswith("case ")]:
    body = re.split(r"\bcase\b", stripped)[1:]
    for seg in body:
        check("case label colon count: " + stripped[:40], seg.count(":") == 1, seg)

if failures:
    print("\n%d check(s) failed:" % len(failures))
    for f in failures:
        print(" - " + f)
    sys.exit(1)
print("\nAll static checks passed (v%s)." % version)

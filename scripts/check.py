#!/usr/bin/env python3
"""Static invariants for SideStoreCN (runs locally and in CI before build)."""
import json
import os
import re
import sys
import urllib.parse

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
swift = read("Sources/SwiftUITextBridge.swift")
imports = read("Sources/SwiftUIImports.m")
header = read("Sources/SCNSwiftUIBridge.h")
verify_py = read("scripts/verify_dylib.py")

check("VERSION format", re.fullmatch(r"\d+\.\d+\.\d+", version) is not None, version)
check("README badge matches VERSION", ("version-%s-2ea44f" % version) in readme)
check("README mentions build log tag", ("build=%s" % version) in readme)
check("AGENTS last-updated matches VERSION", ("最后更新：v%s" % version) in agents)
check("AGENTS mentions build log tag", ("build=%s" % version) in agents)
check("SCNBuildTag matches VERSION",
      re.search(r'SCNBuildTag\[\]\s*=\s*"%s"' % re.escape(version), mm) is not None)

with open("Resources/zh-Hans.json", encoding="utf-8") as f:
    full = json.load(f)
with open("Resources/zh-Hans.min.json", encoding="utf-8") as f:
    mini = json.load(f)
entry_count = len(full["translations"])
check("zh-Hans dictionaries identical", full.get("translations") == mini.get("translations"))
check("dictionary is non-empty", entry_count > 0, entry_count)
# Single source of truth for the count is the dictionary itself; the README badge
# and the feature table must both agree with it.
badge = re.search(r"-([0-9A-Za-z%]+)-8957e5", readme)
badge_digits = re.match(r"[\d,]+", urllib.parse.unquote(badge.group(1))) if badge else None
badge_count = int(badge_digits.group(0).replace(",", "")) if badge_digits else -1
check("README badge count matches dictionary", badge_count == entry_count,
      "badge=%s dict=%s" % (badge_count, entry_count))
check("README feature table count matches dictionary",
      ("内置 %s 条译文" % format(entry_count, ",")) in readme, entry_count)

# --- runtime scope: translation only + lean hot paths ---
for marker in ["SCNStatusQueue", "SCNScheduleStatusRefresh", "SCNWritePreloadEntry",
               "SCNSchedulePreloadRearm", "SCNLaunchHomePath", "SCNTranslate",
               "SCNMaybeTranslate", "SCNTranslateSwiftUIText", "SCNRecordSwiftUIBridgeHit",
               "SCNReplaceClassMethod", "SCNCheckGuestActiveSlow", "SCNGuestActive"]:
    check("symbol present: " + marker, marker in mm)

# Settings-only typography: UIKit 17pt rows + credits right column, and the
# SwiftUI font bridge gated to the Settings navigation stack.
for marker in ["SCNCreditsValueTexts", "SCNFontMatches", "SCNApplyLabelFont",
               "SCNNormalizeLabelFontIfNeeded", "SCNIsSettingsController",
               "SCNControllerInsideSettingsStack", "SCNWindowStackInSettings",
               "SCNShouldSoftenSwiftUIFont", "SCNNotifySwiftUIFontBridge"]:
    check("font symbol present: " + marker, marker in mm)
for text in ['@"SideStore 团队"', '@"SideStore Team"', '@"Fabian (thdev)"', '@"Chris (LitRitt)"']:
    check("credits value in set: " + text, text in mm)
check("credits target is Medium",
      "UIFont systemFontOfSize:17 weight:UIFontWeightMedium" in mm)
check("font compare uses fontName",
      "[font.fontName isEqualToString:target.fontName]" in mm and "[font isEqual:" not in mm)
check("settings gate matches SettingsViewController",
      'strstr(name, "SettingsViewController")' in mm)
check("swift font softening is gated",
      swift.count("SCNShouldSoftenSwiftUIFont()") >= 2 and "SCNSwiftFontSystem" in swift)
check("font gate in C ABI",
      "SCNShouldSoftenSwiftUIFont" in header and "SCNNotifySwiftUIFontBridge" in header)
check("font factories rebound only by imports bridge",
      all(x in imports for x in ("SCNOriginalFontSystem", "SCNOriginalFontSystemOptional",
                                 "SCNOriginalFontHeadline"))
      and "Font.body.weight(.medium)" in swift and "Font.headline" in swift)
check("font gate cached (50 ms)", "now - lastCheck < 0.05" in mm)
check("no setFont / viewDidAppear / didMoveToWindow hooks",
      all(sel not in mm for sel in ("@selector(setFont:)", "@selector(viewDidAppear:)",
                                    "@selector(didMoveToWindow)")))

# No watermark handling: LiveContainer's version label is left untouched.
for name in ["SCNIsLiveContainerVersionOverlayText", "SCNApplyVersionOverlayTransparency",
             "SCNNoteVersionOverlayTransparent", "SCNVersionOverlayTransparent",
             "versionOverlayTransparent", "SCNBlankOverlayText", "SCNBlankOverlayAttributed",
             "SCNShouldBlankVersionOverlayText", "SCNShouldHideVersionOverlayLabel"]:
    check("watermark code absent: " + name, name not in mm)
check("no watermark view/window changes",
      all(x not in mm for x in ("label.alpha", "label.hidden", "window.hidden",
                                "PassthroughWindow", "UIWindowLevelAlert")))

# Threading & hot-path hygiene.
check("status writes on one serial queue",
      'dispatch_queue_create("com.sidestorecn.status", DISPATCH_QUEUE_SERIAL)' in mm)
check("status refresh is coalesced", "__atomic_exchange_n(&pending, true" in mm)
init_block = mm.split("static void SCNInitializeDictionary(void)")[-1].split(
    "static NSString *SCNTranslate(NSString *input)")[0]
check("dictionary init does not write status synchronously",
      "SCNWriteStatusJSON" not in init_block and "SCNScheduleStatusRefresh();" in init_block)
check("no global-queue status writes", "dispatch_async(dispatch_get_global_queue" not in mm)
check("empty labels skip process detection", "if (text.length == 0) return text;" in mm)

# Preload re-arm after main.c consumes the list.
check("preload re-arm dispatched to main queue",
      "SCNSchedulePreloadRearm" in mm and "dispatch_async(dispatch_get_main_queue()" in mm)
check("preload captures launch HOME", "SCNLaunchHome" in mm and 'getenv("HOME")' in mm)
check("preload re-arm called from constructor",
      "SCNSchedulePreloadRearm();" in mm.split("SCNBootstrap(void)")[-1])

# Start-up and hot-path performance invariants.
check("guest fast-path flag", "static volatile BOOL SCNGuestActive = NO;" in mm)
check("hot process check reads flag first",
      "if (__builtin_expect(SCNGuestActive, 1)) return YES;" in mm)
check("slow process check caches bundle pointer and image count",
      "static BOOL SCNCheckGuestActiveSlow(void)" in mm and
      "mainPtr == lastMainBundle && count == lastImageCount" in mm)
iso_block = mm.split("static inline BOOL SCNIsSideStoreProcess(void)")[-1].split("\n}\n")[0]
check("hot process check never schedules status", "SCNScheduleStatusRefresh" not in iso_block)
ctor = mm.split("static void SCNBootstrap(void)")[-1]
check("constructor has no synchronous dictionary parse",
      re.search(r"\n    SCNInitializeDictionary\(\);", ctor) is None)
check("constructor has no synchronous file writes",
      all(x not in ctor for x in ("SCNWriteStatusJSON", "SCNWritePreloadEntry", "SCNEnsurePreload")))
check("dictionary prewarm runs on a background utility queue",
      "com.sidestorecn.preload" in mm and "QOS_CLASS_UTILITY" in mm and
      "dispatch_async(SCNPreloadQueue(), ^{\n            SCNInitializeDictionary();" in mm)
check("preload rearm does file I/O off the main queue",
      "dispatch_async(SCNPreloadQueue(), ^{\n            if (SCNEnabled) SCNWritePreloadEntry(launchHome);" in mm)
check("status refresh waits for dictionary init", "if (SCNDictionary == nil) return;" in mm)
check("translate rejects CJK before hashing", "if (first >= 128) {" in mm)
check("main bundle short-circuits bundle filter",
      "if (bundle == [NSBundle mainBundle]) return YES;" in mm)
check("main CFBundle short-circuits bundle filter",
      "if (bundle == CFBundleGetMainBundle()) return YES;" in mm)
check("maybe translate short-circuits without process walk",
      "if (!SCNIsSideStoreProcess()) return text;" in mm)
check("awake hook checks guest before reading label",
      "if (!SCNEnabled || !SCNIsSideStoreProcess()) return;" in mm)
check("view tree sweep is once per controller",
      "objc_getAssociatedObject(self, &SCNViewTreeSweptKey)" in mm and
      "objc_setAssociatedObject(self, &SCNViewTreeSweptKey, @YES," in mm)
check("swift wrapper pre-filters non-Latin text",
      "source.utf8.first" in swift and "first < 0x80 || first == 0xE2" in swift)
check("status schema bumped", '@"schemaVersion": @5,' in mm)

# Removed mechanisms must not come back (slow, invasive, or visually ineffective).
for name in ["SCNMatchCreditsRowFontIfNeeded", "SCNAccountFieldTexts", "SCNCreditsRoleTexts",
             "SCNDiagRecord", "SCNSetLabelFont", "SCNHookLabelSetFont", "SCNOriginalLabelSetFont",
             "SCNHookViewDidAppear", "SCNReassertTabBarLayout", "SCNSweepAllWindows",
             "SCNRegisterSwiftUICallback", "SCNTranslateSwiftUIKey", "SCNSwiftUIBridgeCallback",
             "SCNEnsurePreloadInLiveContainer", "SCNDetectPreloadedBeforeLC",
             "SCNVersionOverlaySuppressed", "SCNNoteVersionOverlaySuppressed",
             "versionOverlaySuppressed", "uiFontMediumHits", "uiFontPolicyVersion",
             "lateNavTitleFixes", "swiftUIFontBridgeVersion"]:
    check("removed symbol absent: " + name, name not in mm)
for selector in ["@selector(setFont:)", "@selector(viewDidAppear:)", "@selector(didMoveToWindow)"]:
    check("removed hook absent: " + selector, selector not in mm)
check("no diag.json file write", '@"diag.json"' not in mm)

# Export symbols expected by verify_dylib.py (called by build.sh and both workflows).
expected_syms = ["_SCNTranslateSwiftUIText", "_SCNNotifySwiftUIFontBridge", "_SCNSwiftFontSystem"]
banned_syms = ["_SCNTranslateSwiftUIKey", "_SCNRegisterSwiftUICallback", "_SCNDiagRecord"]
check("build.sh calls verify_dylib.py", "scripts/verify_dylib.py" in build_sh)
for sym in expected_syms:
    check("verify_dylib.py checks " + sym, sym in verify_py)
    check("15-intel workflow calls verify_dylib.py",
          "scripts/verify_dylib.py" in wf15 and "verify_dylib.py" in wf15.split("name: Verify")[-1])
    check("26-intel workflow calls verify_dylib.py",
          "scripts/verify_dylib.py" in wf26 and "verify_dylib.py" in wf26.split("name: Verify")[-1])
for sym in banned_syms:
    check("banned symbol gone from sources: " + sym,
          all(sym not in t for t in (mm, swift, imports, header, verify_py)))
check("release notes count is computed from dictionary",
      all('COUNT="$(python3 -c' in wf and "内置 2045 条" not in wf for wf in (wf15, wf26)))
check("26-intel is the push-triggered default runner",
      "push:" in wf26 and "workflow_dispatch:" in wf26 and "push:" not in wf15)
check("15-intel release title carries version and runner",
      'TITLE="SideStoreCN v${VERSION} · 15-intel build #${RUN_NUM}"' in wf15)
check("26-intel release title carries version and runner",
      'TITLE="SideStoreCN v${VERSION} · 26-intel build #${RUN_NUM}"' in wf26)
check("releases are explicitly marked latest",
      all("--latest" in wf for wf in (wf15, wf26)))
check("font gate checks main thread",
      "if (![NSThread isMainThread]) return NO;" in mm)

# CI wiring.
for name, wf in (("15-intel", wf15), ("26-intel", wf26)):
    check("%s workflow runs check.py" % name, "python3 scripts/check.py" in wf)
    check("%s workflow has Static checks" % name, "name: Static checks" in wf)

# Status file fields.
for field in ["buildTag", "sideStoreProcess", "preloadedBeforeLC", "swiftUITextBridgeHit",
              "swiftUIFontBridgeHit"]:
    check("status field: " + field, field in mm and field in readme)
check("status schema documented", "schemaVersion=5" in readme)

# Guard against duplicate colons in switch case labels.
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

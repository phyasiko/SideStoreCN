//
//  SideStoreCN.mm
//  SideStoreCN — Simplified Chinese localization tweak for SideStore
//  inside LiveContainer (including the LiveContainer + SideStore combined IPA).
//
//  Translation layers:
//    1. NSBundle -localizedStringForKey:value:table: (NSLocalizedString, String(localized:))
//    2. CFBundleCopyLocalizedString via __DATA,__interpose (Swift Bundle / CoreFoundation path)
//    3. UIKit text setters, placeholders, storyboard awakeFromNib, and view-tree traversal
//    4. SwiftUI Text / LocalizedStringKey initializer rebinding inside the
//       bundled SideStoreApp.framework (SwiftUITextBridge.swift + SwiftUIImports.m)
//
//  The full 2,045-entry dictionary is embedded in __TEXT,__scn_json at link time
//  and may be hot-updated via Documents/SideStoreCN/zh-Hans.json.
//
//  Design notes (self-audit v1.1.0):
//    - All method hooks use a safe swizzle that never mutates an inherited
//      Method owned by a superclass (e.g. -[NSObject awakeFromNib]).
//    - SideStore detection is based on the *current* main bundle, which
//      LiveContainer swaps when launching the built-in SideStore guest, plus a
//      cached dyld image scan as fallback. The host LiveContainer UI is never
//      translated.
//    - The external JSON dictionary is schema-validated; non-string entries
//      from a hand-edited file can never reach the lookup table.
//    - v1.2.7 rolled back the v1.2.4-v1.2.6 UIKit font re-weighting and
//      diagnostic machinery (per-label text matching, attributed rewrites,
//      setFont hook, viewDidAppear sweeps, diag.json) after on-device lag
//      reports. Only the v1.2.3 typography scope remains: settings list rows
//      -> Medium, credits values -> Regular, SwiftUI sub-page weights -> Medium.
//    - The LiveContainer version watermark label is blanked (text replaced by
//      a newline) instead of hiding the label or its overlay window, so the
//      window hierarchy is never mutated while SideStore lays out its bars.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>

#import "SCNSwiftUIBridge.h"

#pragma mark - State

static NSDictionary<NSString *, NSString *> *SCNDictionary = nil;
static BOOL SCNEnabled = YES;
static NSString *SCNLanguage = @"zh-Hans";
static NSString *SCNOrigin = @"embedded";
static BOOL SCNPreloadedBeforeLC = NO;
static BOOL SCNBuiltinSideStoreContext = NO;
static BOOL SCNClassicHookInstalled = NO;
static BOOL SCNSwiftUIBridgeHit = NO;
static NSString *SCNSwiftUIBridgeFirstKey = nil;
static BOOL SCNSwiftUIFontBridgeHit = NO;
static BOOL SCNVersionOverlaySuppressed = NO;
static NSUInteger SCNKeyCount = 0;
static NSUInteger SCNMaxKeyLength = 0;
static BOOL SCNExternalJSONFound = NO;

static const NSUInteger SCNSwiftUITextBridgeVersion = 3;
static const NSUInteger SCNSwiftUIFontBridgeVersion = 2;
static const NSUInteger SCNMaxExternalJSONBytes = 8 * 1024 * 1024;
/// Must match VERSION (checked by scripts/check.py); written to status.json so
/// diagnostics always identify the exact dylib build that produced them.
static const char SCNBuildTag[] = "1.2.7";

/// Per-thread recursion guards for the two localization layers.
static thread_local int SCNBundleHookDepth = 0;
static thread_local int SCNCFHookDepth = 0;

#pragma mark - Paths & Process Detection

/// True when a path component is a SideStore bundle (SideStore.app,
/// SideStoreApp.framework, SideStore*.appex/.bundle/.xpc). Container folders
/// such as .../Documents/SideStore are intentionally not matched.
static BOOL SCNPathLooksLikeSideStoreBundle(const char *path) {
    if (path == NULL || path[0] == '\0') return NO;
    static const char kName[] = "SideStore";
    const size_t nameLen = sizeof(kName) - 1;
    const char *p = path;
    while ((p = strstr(p, kName)) != NULL) {
        if (p == path || p[-1] == '/') {
            const char *q = p + nameLen;
            while (*q != '\0' && *q != '/') {
                if (*q == '.' &&
                    (strncmp(q, ".app", 4) == 0 ||
                     strncmp(q, ".framework", 10) == 0 ||
                     strncmp(q, ".appex", 6) == 0 ||
                     strncmp(q, ".bundle", 7) == 0 ||
                     strncmp(q, ".xpc", 4) == 0)) {
                    return YES;
                }
                q++;
            }
        }
        p += nameLen;
    }
    return NO;
}

static BOOL SCNIsSideStorePath(NSString *path) {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return NO;
    return SCNPathLooksLikeSideStoreBundle(path.UTF8String);
}

/// Cached C path of the *current* main bundle. LiveContainer swaps
/// +[NSBundle mainBundle] when it launches a guest app in-process, so the
/// cache is keyed by the main bundle instance pointer and recomputed on change.
static const char *SCNMainBundlePathCString(void) {
    static const void *cachedKey = NULL;
    static char cachedPath[PATH_MAX] = {0};
    NSBundle *main = [NSBundle mainBundle];
    const void *key = (__bridge const void *)main;
    if (key != NULL && key == cachedKey) return cachedPath;
    NSString *path = main.bundlePath;
    const char *utf8 = path.length > 0 ? path.UTF8String : NULL;
    if (utf8 != NULL && strlen(utf8) < sizeof(cachedPath)) {
        strlcpy(cachedPath, utf8, sizeof(cachedPath));
    } else {
        cachedPath[0] = '\0';
    }
    cachedKey = key;
    return cachedPath;
}

/// The running guest is SideStore when the current main bundle is a SideStore
/// bundle. The combined app keeps LiveContainer's identity until it swaps the
/// main bundle to SideStoreApp.framework, so the host UI never matches.
static BOOL SCNMainBundleIsSideStore(void) {
    return SCNPathLooksLikeSideStoreBundle(SCNMainBundlePathCString());
}

/// Fallback for environments where the main bundle was not swapped: scan the
/// loaded images for the built-in SideStore framework / guest executable.
/// Cached by image count so the scan only repeats after a dlopen.
static BOOL SCNScanDyldForSideStore(void) {
    static uint32_t cachedCount = 0;
    static BOOL cachedFound = NO;
    uint32_t count = _dyld_image_count();
    if (count == cachedCount) return cachedFound;
    BOOL found = NO;
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name != NULL &&
            (strstr(name, "SideStoreApp.framework") != NULL ||
             strstr(name, "/SideStore.app/") != NULL)) {
            found = YES;
            break;
        }
    }
    cachedCount = count;
    cachedFound = found;
    return found;
}

static BOOL SCNComputeSideStoreProcess(void) {
    return SCNMainBundleIsSideStore() || SCNScanDyldForSideStore();
}

/// Detect the LiveContainer + SideStore combined app (for diagnostics).
static BOOL SCNDetectBuiltinSideStore(void) {
    if (SCNMainBundleIsSideStore()) return YES;
    const char *home = getenv("LC_HOME_PATH");
    if (home != NULL && strstr(home, "SideStore") != NULL) return YES;
    NSBundle *main = [NSBundle mainBundle];
    NSString *fw = [main.bundlePath stringByAppendingPathComponent:@"Frameworks/SideStoreApp.framework"];
    if (fw.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:fw]) return YES;
    return NO;
}

/// LiveContainer sets LC_HOME_PATH to the active container root; fall back to NSHomeDirectory().
static NSString *SCNContainerHome(void) {
    const char *lcHome = getenv("LC_HOME_PATH");
    if (lcHome != NULL && lcHome[0] != '\0') return @(lcHome);
    return NSHomeDirectory();
}

static NSString *SCNDocumentsSubdir(void) {
    return [[SCNContainerHome() stringByAppendingPathComponent:@"Documents"]
            stringByAppendingPathComponent:@"SideStoreCN"];
}

#pragma mark - Status

static void SCNWriteStatusJSON(NSString *source, NSUInteger keyCount, BOOL externalFound) {
    NSString *dir = SCNDocumentsSubdir();
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    NSDictionary *status = @{
        @"schemaVersion": @2,
        @"buildTag": [NSString stringWithUTF8String:SCNBuildTag],
        @"status": SCNEnabled ? @"active" : @"disabled",
        @"language": SCNLanguage ?: @"zh-Hans",
        @"source": source ?: @"embedded",
        @"translationCount": @(keyCount),
        @"maxKeyLength": @(SCNMaxKeyLength),
        @"externalJSONFound": @(externalFound),
        @"preloadedBeforeLC": @(SCNPreloadedBeforeLC),
        @"classicLaunchHookInstalled": @(SCNClassicHookInstalled),
        @"sideStoreContext": @(SCNBuiltinSideStoreContext),
        @"sideStoreProcess": @(SCNComputeSideStoreProcess()),
        @"swiftUITextBridgeVersion": @(SCNSwiftUITextBridgeVersion),
        @"swiftUITextBridgeHit": @(SCNSwiftUIBridgeHit),
        @"swiftUITextBridgeFirstKey": SCNSwiftUIBridgeFirstKey ?: @"",
        @"swiftUIFontBridgeVersion": @(SCNSwiftUIFontBridgeVersion),
        @"swiftUIFontBridgeHit": @(SCNSwiftUIFontBridgeHit),
        @"versionOverlaySuppressed": @(SCNVersionOverlaySuppressed),
        @"checkedAt": @([[NSDate date] timeIntervalSince1970])
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:status options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:[dir stringByAppendingPathComponent:@"status.json"] atomically:YES];
}

/// The constructor runs while LiveContainer's host UI is still active; in the
/// combined app SideStore only becomes active after the main bundle swap. Rewrite
/// status.json once when the process turns out to be SideStore.
static void SCNScheduleStatusRefresh(void) {
    static bool scheduled = false;
    if (__atomic_exchange_n(&scheduled, true, __ATOMIC_RELAXED)) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        SCNWriteStatusJSON(SCNOrigin, SCNKeyCount, SCNExternalJSONFound);
    });
}

static BOOL SCNIsSideStoreProcess(void) {
    BOOL isSideStore = SCNComputeSideStoreProcess();
    if (isSideStore) SCNScheduleStatusRefresh();
    return isSideStore;
}

#pragma mark - Dictionary Loading

static NSDictionary<NSString *, NSString *> *SCNParseJSONData(NSData *data, BOOL *outEnabled, NSString *__strong *outLang) {
    if (data.length == 0 || data.length > SCNMaxExternalJSONBytes) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *root = (NSDictionary *)obj;
    NSDictionary *raw = root[@"translations"];
    if (![raw isKindOfClass:[NSDictionary class]] || raw.count == 0) return nil;

    // Validate every entry: a hand-edited external JSON containing NSNull or
    // numbers must not reach the lookup table (it would crash on -length).
    NSMutableDictionary<NSString *, NSString *> *clean = [NSMutableDictionary dictionaryWithCapacity:raw.count];
    for (id key in raw) {
        id value = raw[key];
        if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSString class]] &&
            [(NSString *)key length] > 0 && [(NSString *)value length] > 0) {
            clean[key] = value;
        }
    }
    if (clean.count == 0) return nil;

    if (outEnabled != NULL && root[@"enabled"] != nil && [root[@"enabled"] respondsToSelector:@selector(boolValue)]) {
        *outEnabled = [root[@"enabled"] boolValue];
    }
    if (outLang != NULL && [root[@"language"] isKindOfClass:[NSString class]]) {
        *outLang = root[@"language"];
    }
    return clean;
}

static NSData *SCNLoadEmbeddedJSONData(void) {
    Dl_info info;
    if (dladdr((const void *)&SCNLoadEmbeddedJSONData, &info) && info.dli_fbase != NULL) {
        unsigned long size = 0;
        const uint8_t *ptr = getsectiondata((const struct mach_header_64 *)info.dli_fbase,
                                            "__TEXT", "__scn_json", &size);
        if (ptr != NULL && size > 0) {
            // ld may pad the section with trailing zero bytes; JSON does not allow them.
            while (size > 0 && ptr[size - 1] == 0) size--;
            if (size > 0) {
                return [NSData dataWithBytesNoCopy:(void *)ptr length:size freeWhenDone:NO];
            }
        }
    }
    return nil;
}

static void SCNInitializeDictionary(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        SCNBuiltinSideStoreContext = SCNDetectBuiltinSideStore();

        NSString *dir = SCNDocumentsSubdir();
        NSString *externalPath = [dir stringByAppendingPathComponent:@"zh-Hans.json"];
        NSFileManager *fm = [NSFileManager defaultManager];
        BOOL externalFound = [fm fileExistsAtPath:externalPath];

        NSDictionary<NSString *, NSString *> *dict = nil;
        if (externalFound) {
            NSData *extData = [NSData dataWithContentsOfFile:externalPath];
            dict = SCNParseJSONData(extData, &SCNEnabled, &SCNLanguage);
            if (dict != nil) {
                SCNOrigin = @"external";
            } else {
                NSLog(@"[SideStoreCN] Invalid external JSON; using bundled translations.");
            }
        }

        if (dict == nil) {
            NSData *embeddedData = SCNLoadEmbeddedJSONData();
            dict = SCNParseJSONData(embeddedData, &SCNEnabled, &SCNLanguage);
            if (dict != nil) SCNOrigin = @"embedded";
        }

        if (dict == nil) {
            NSLog(@"[SideStoreCN] No valid translation dictionary.");
            dict = @{};
        }

        NSUInteger maxLen = 0;
        for (NSString *key in dict) {
            NSUInteger len = key.length;
            if (len > maxLen) maxLen = len;
        }
        SCNDictionary = dict;
        SCNKeyCount = dict.count;
        SCNMaxKeyLength = maxLen;
        SCNExternalJSONFound = externalFound;

        NSLog(@"[SideStoreCN] %@ lang=%@ keys=%lu enabled=%d builtinSideStore=%d",
              SCNOrigin, SCNLanguage, (unsigned long)SCNKeyCount, SCNEnabled,
              SCNBuiltinSideStoreContext);
        SCNWriteStatusJSON(SCNOrigin, SCNKeyCount, SCNExternalJSONFound);
    });
}

#pragma mark - Translation Lookup

static BOOL SCNIsWhitespace(unichar c) {
    return [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:c];
}

static NSString *SCNTranslate(NSString *input) {
    if (!SCNEnabled || input.length == 0) return input;
    if (SCNDictionary == nil) SCNInitializeDictionary();

    NSUInteger len = input.length;
    if (len <= SCNMaxKeyLength) {
        // Fast reject: every key is ASCII except three typographic-quote keys
        // starting with U+201C, so already-localized CJK text skips hashing.
        unichar first = [input characterAtIndex:0];
        if (first < 128 || first == 0x201C) {
            NSString *hit = SCNDictionary[input];
            if (hit.length > 0) return hit;
        }
    }

    // Bounded whitespace tolerance for storyboard / attributed strings.
    // Only allocate a trimmed copy when the string is actually padded.
    if (len > 2 && len <= SCNMaxKeyLength + 16) {
        unichar first = [input characterAtIndex:0];
        unichar last = [input characterAtIndex:len - 1];
        if (SCNIsWhitespace(first) || SCNIsWhitespace(last)) {
            NSString *trimmed = [input stringByTrimmingCharactersInSet:
                                 [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (trimmed.length > 0 && trimmed.length < len) {
                NSString *trimmedHit = SCNDictionary[trimmed];
                if (trimmedHit.length > 0) {
                    return [input stringByReplacingOccurrencesOfString:trimmed withString:trimmedHit];
                }
            }
        }
    }
    return input;
}

#pragma mark - SwiftUI Text Bridge

/// Records the first successfully translated SwiftUI key and refreshes
/// status.json so diagnostics can confirm the import rebinding actually ran.
static void SCNRecordSwiftUIBridgeHit(NSString *source) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        SCNSwiftUIBridgeHit = YES;
        SCNSwiftUIBridgeFirstKey = [source copy];
        NSLog(@"[SideStoreCN] SwiftUI text bridge hit: %@", source);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            SCNWriteStatusJSON(SCNOrigin, SCNKeyCount, SCNExternalJSONFound);
        });
    });
}

/// Called by the Swift wrappers in SwiftUITextBridge.swift after litehook
/// rebinds SwiftUI's initializers inside SideStoreApp.framework. Returns nil
/// when no translation applies so Swift keeps SwiftUI's stock behaviour.
extern "C" NSString *SCNTranslateSwiftUIText(NSString *source) {
    if (![source isKindOfClass:[NSString class]] || source.length == 0) return nil;
    if (!SCNEnabled || !SCNIsSideStoreProcess()) return nil;
    NSString *translated = SCNTranslate(source);
    if (translated == nil || translated == source || [translated isEqualToString:source]) return nil;
    SCNRecordSwiftUIBridgeHit(source);
    return translated;
}

/// Called by the Swift font wrappers in SwiftUITextBridge.swift only when a
/// font weight was actually softened. One-time flag + async status refresh,
/// so the font path stays allocation-free after the first rewrite.
extern "C" void SCNNotifySwiftUIFontBridge(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        SCNSwiftUIFontBridgeHit = YES;
        NSLog(@"[SideStoreCN] SwiftUI font bridge active (semibold/bold 15-18pt -> medium)");
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            SCNWriteStatusJSON(SCNOrigin, SCNKeyCount, SCNExternalJSONFound);
        });
    });
}

#pragma mark - Bundle Filter

/// Only translate while SideStore is the running guest, and only for the main
/// bundle, bundles living inside it, or bundles explicitly identified as
/// SideStore. LiveContainer's own UI and Apple frameworks are never touched.
static BOOL SCNBundleIsAllowed(NSBundle *bundle) {
    if (!SCNIsSideStoreProcess()) return NO;
    if (bundle == nil) return YES;

    NSString *path = bundle.bundlePath;
    const char *mainPath = SCNMainBundlePathCString();
    if (path.length > 0 && mainPath[0] != '\0') {
        const char *bundlePath = path.UTF8String;
        size_t mainLen = strlen(mainPath);
        if (strcmp(bundlePath, mainPath) == 0) return YES;
        if (strncmp(bundlePath, mainPath, mainLen) == 0 && bundlePath[mainLen] == '/') return YES;
    }
    NSString *bid = bundle.bundleIdentifier;
    if (bid.length > 0) {
        if ([bid hasPrefix:@"com.apple."]) return NO;
        if ([bid containsString:@"SideStore"]) return YES;
    }
    return path.length > 0 && SCNIsSideStorePath(path);
}

#pragma mark - Method Swizzling Helper

static IMP SCNOriginalLocalized = NULL;
static IMP SCNOriginalLabelSetText = NULL;
static IMP SCNOriginalLabelSetAttributedText = NULL;
static IMP SCNOriginalLabelAwake = NULL;
static IMP SCNOriginalCellAwake = NULL;
static IMP SCNOriginalButtonSetTitle = NULL;
static IMP SCNOriginalButtonSetAttributedTitle = NULL;
static IMP SCNOriginalBarItemSetTitle = NULL;
static IMP SCNOriginalTabItemSetTitle = NULL;
static IMP SCNOriginalNavItemSetTitle = NULL;
static IMP SCNOriginalNavItemSetBackTitle = NULL;
static IMP SCNOriginalNavItemSetPrompt = NULL;
static IMP SCNOriginalSegmentSetTitle = NULL;
static IMP SCNOriginalViewControllerSetTitle = NULL;
static IMP SCNOriginalAlertSetMessage = NULL;
static IMP SCNOriginalTextFieldSetPlaceholder = NULL;
static IMP SCNOriginalSearchBarSetPlaceholder = NULL;
static IMP SCNOriginalViewWillAppear = NULL;
static IMP SCNOriginalClassicLaunch = NULL;

/// Replace (or override) a method on `cls` itself. If the implementation is
/// inherited, class_addMethod creates a subclass-only override so the
/// superclass's Method (e.g. -[NSObject awakeFromNib]) is never mutated.
static void SCNReplaceMethod(Class cls, SEL sel, IMP replacement, IMP *outOriginal) {
    if (cls == Nil || sel == NULL || replacement == NULL) return;
    Method method = class_getInstanceMethod(cls, sel);
    if (method == NULL) return;
    IMP original = method_getImplementation(method);
    if (class_addMethod(cls, sel, replacement, method_getTypeEncoding(method))) {
        if (outOriginal != NULL) *outOriginal = original;
    } else {
        IMP previous = method_setImplementation(method, replacement);
        if (outOriginal != NULL) *outOriginal = previous;
    }
}

/// Same as SCNReplaceMethod, but for class methods (+selector). Class methods
/// live on the metaclass, so class_getInstanceMethod(cls, sel) never finds them.
static void SCNReplaceClassMethod(Class cls, SEL sel, IMP replacement, IMP *outOriginal) {
    if (cls == Nil || sel == NULL || replacement == NULL) return;
    Class meta = object_getClass(cls);
    if (meta == Nil) return;
    Method method = class_getInstanceMethod(meta, sel);
    if (method == NULL) return;
    IMP original = method_getImplementation(method);
    if (class_addMethod(meta, sel, replacement, method_getTypeEncoding(method))) {
        if (outOriginal != NULL) *outOriginal = original;
    } else {
        IMP previous = method_setImplementation(method, replacement);
        if (outOriginal != NULL) *outOriginal = previous;
    }
}

#pragma mark - NSBundle / CFBundle Hooks

static NSString *SCNHookLocalized(id self, SEL _cmd, NSString *key, NSString *value, NSString *tableName) {
    SCNBundleHookDepth++;
    NSString *orig = ((NSString *(*)(id, SEL, NSString *, NSString *, NSString *))SCNOriginalLocalized)
                     (self, _cmd, key, value, tableName);
    SCNBundleHookDepth--;
    if (!SCNEnabled || !SCNBundleIsAllowed(self)) return orig;
    if (orig.length > 0) {
        NSString *t = SCNTranslate(orig);
        if (t != orig && ![t isEqualToString:orig]) return t;
    }
    if (key.length > 0) {
        NSString *t = SCNTranslate(key);
        if (t != key && ![t isEqualToString:key]) return t;
    }
    return orig;
}

typedef CFStringRef (*SCNCFLocalizedFn)(CFBundleRef, CFStringRef, CFStringRef, CFStringRef);
static SCNCFLocalizedFn SCNCFBundleOriginal = NULL;

/// Resolve the real CoreFoundation implementation so the hook never depends on
/// dyld's self-interposition behaviour.
static CFStringRef SCNCallOriginalCFBundleLocalized(CFBundleRef bundle, CFStringRef key,
                                                   CFStringRef value, CFStringRef tableName) {
    if (SCNCFBundleOriginal == NULL) {
        void *sym = dlsym(RTLD_DEFAULT, "CFBundleCopyLocalizedString");
        SCNCFBundleOriginal = (sym != NULL)
            ? reinterpret_cast<SCNCFLocalizedFn>(sym)
            : &CFBundleCopyLocalizedString;
    }
    return SCNCFBundleOriginal(bundle, key, value, tableName);
}

static BOOL SCNCFBundleIsAllowed(CFBundleRef bundle) {
    if (!SCNIsSideStoreProcess()) return NO;
    if (bundle == NULL) return YES;
    char buf[PATH_MAX] = {0};
    CFURLRef url = CFBundleCopyBundleURL(bundle);
    if (url != NULL) {
        CFURLGetFileSystemRepresentation(url, true, (UInt8 *)buf, sizeof(buf));
        CFRelease(url);
    }
    const char *mainPath = SCNMainBundlePathCString();
    if (buf[0] != '\0' && mainPath[0] != '\0') {
        size_t mainLen = strlen(mainPath);
        if (strcmp(buf, mainPath) == 0) return YES;
        if (strncmp(buf, mainPath, mainLen) == 0 && buf[mainLen] == '/') return YES;
    }
    CFStringRef bid = CFBundleGetIdentifier(bundle);
    if (bid != NULL && CFStringFind(bid, CFSTR("SideStore"), 0).location != kCFNotFound) return YES;
    return SCNPathLooksLikeSideStoreBundle(buf);
}

static CFStringRef SCNHookCFBundleCopyLocalizedString(CFBundleRef bundle,
                                                     CFStringRef key,
                                                     CFStringRef value,
                                                     CFStringRef tableName) {
    if (SCNCFHookDepth > 0) {
        // True recursion (must never happen): fail safe without translating.
        CFStringRef fallback = value != NULL ? value : key;
        return (CFStringRef)(fallback != NULL ? CFRetain(fallback) : CFRetain(CFSTR("")));
    }

    SCNCFHookDepth++;
    CFStringRef orig = SCNCallOriginalCFBundleLocalized(bundle, key, value, tableName);
    SCNCFHookDepth--;
    if (orig == NULL) return NULL;
    // Called from inside -[NSBundle localizedStringForKey:value:table:]: that
    // outer hook performs the translation, so avoid doing it twice.
    if (SCNBundleHookDepth > 0 || !SCNEnabled) return orig;
    if (!SCNCFBundleIsAllowed(bundle)) return orig;

    NSString *result = (__bridge NSString *)orig;
    if (result.length > 0) {
        NSString *t = SCNTranslate(result);
        if (t != result && ![t isEqualToString:result]) return (CFStringRef)CFBridgingRetain(t);
    }
    if (key != NULL) {
        NSString *k = (__bridge NSString *)key;
        NSString *t = SCNTranslate(k);
        if (t != k && ![t isEqualToString:k]) return (CFStringRef)CFBridgingRetain(t);
    }
    return orig;
}

// Dyld interpose table: replaces CFBundleCopyLocalizedString process-wide.
static struct {
    const void *replacement;
    const void *replacee;
} SCNCFBundleInterpose __attribute__((used, section("__DATA,__interpose"))) = {
    (const void *)&SCNHookCFBundleCopyLocalizedString,
    (const void *)&CFBundleCopyLocalizedString
};

#pragma mark - UIKit Text Hooks

static void SCNLocalizeViewTree(UIView *view);

/// LiveContainer itself injects this text into the built-in SideStore process
/// through a transparent UIWindow: "LC <ver>, SS <ver>\niOS <ver> (<build>), <device>".
/// It overlaps SideStore's navigation bar / floating tab bar, so its text is
/// replaced with a blank line whenever it appears.
static BOOL SCNIsLiveContainerVersionOverlayText(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length < 16) return NO;
    if (![text hasPrefix:@"LC "]) return NO;
    if ([text rangeOfString:@", SS "].location == NSNotFound) return NO;
    if ([text rangeOfString:@"iOS "].location == NSNotFound) return NO;
    return [text rangeOfString:@"\niOS "].location != NSNotFound ||
           [text rangeOfString:@", iOS "].location != NSNotFound;
}

/// The watermark label is blanked by writing a single newline instead of
/// hiding the label or its alert-level PassthroughWindow. Hiding changed the
/// window hierarchy while SideStore was laying out its iOS 26 bars, which left
/// the navigation title / floating tab bar dropped until the next tap; blank
/// text keeps every frame and window state untouched and simply draws nothing.
static NSString *const SCNBlankOverlayText = @"\n";

static void SCNNoteVersionOverlaySuppressed(void) {
    if (SCNVersionOverlaySuppressed) return;
    SCNVersionOverlaySuppressed = YES;
    NSLog(@"[SideStoreCN] Version overlay text replaced with a blank line");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        SCNWriteStatusJSON(SCNOrigin, SCNKeyCount, SCNExternalJSONFound);
    });
}

/// Returns YES when `text` is the LiveContainer version watermark; the caller
/// must then store SCNBlankOverlayText instead of the watermark.
static BOOL SCNShouldBlankVersionOverlayText(NSString *text) {
    if (!SCNEnabled || !SCNIsLiveContainerVersionOverlayText(text)) return NO;
    SCNNoteVersionOverlaySuppressed();
    return YES;
}

static NSAttributedString *SCNBlankOverlayAttributed(NSAttributedString *source) {
    NSDictionary *attrs = (source.length > 0) ? [source attributesAtIndex:0 effectiveRange:NULL] : nil;
    return [[NSAttributedString alloc] initWithString:SCNBlankOverlayText attributes:attrs];
}

/// SideStore's Settings.storyboard credits section shows semibold 17pt values
/// (SideStore Team / Fabian (thdev) / Chris (LitRitt)) beside regular labels.
/// Keep only these three values in Regular so the whole credits block shares
/// one weight. The role labels on the left and the account fields are left
/// untouched (the v1.2.4-v1.2.6 re-weighting was removed in v1.2.7).
static NSSet<NSString *> *SCNCreditsValueTexts(void) {
    static NSSet<NSString *> *texts;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        texts = [NSSet setWithArray:@[@"SideStore 团队", @"SideStore Team",
                                      @"Fabian (thdev)", @"Chris (LitRitt)"]];
    });
    return texts;
}

/// Compares font identity by name. UIFont -isEqual: treats same-size system
/// fonts of different weights (Regular/Medium/Semibold) as equal, which made
/// the v1.2.3 credits rewrite a silent no-op.
static BOOL SCNFontMatches(UIFont *font, UIFont *target) {
    if (font == nil || target == nil) return NO;
    if (fabs(font.pointSize - target.pointSize) > 0.01) return NO;
    return [font.fontName isEqualToString:target.fontName];
}

/// True when `font` is the default bold system font at the settings-list row
/// size (17pt). Other bold sizes (navigation titles, headers) are left alone.
static BOOL SCNIsBoldSystem17Font(UIFont *font) {
    if (font == nil) return NO;
    CGFloat size = font.pointSize;
    if (size < 16.99 || size > 17.01) return NO;
    if ((font.fontDescriptor.symbolicTraits & UIFontDescriptorTraitBold) == 0) return NO;
    return SCNFontMatches(font, [UIFont boldSystemFontOfSize:size]);
}

static UIViewController *SCNOwningViewController(UIView *view) {
    UIResponder *responder = view;
    while (responder != nil) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            return (UIViewController *)responder;
        }
        responder = responder.nextResponder;
    }
    return nil;
}

static BOOL SCNIsSettingsController(UIViewController *vc) {
    if (vc == nil) return NO;
    return [NSStringFromClass([vc class]) containsString:@"SettingsViewController"];
}

/// UIKit typography policy (deliberately narrow; runs on every label text
/// write, so the cheap checks come first and the responder-chain walk happens
/// only for 17pt bold list rows):
///   - credits values (SideStore 团队 / Fabian (thdev) / Chris (LitRitt)) -> Regular
///   - top-level Settings list rows (boldSystem 17pt inside
///     SettingsViewController) -> Medium 17pt
/// Everything else keeps SideStore's original font.
static void SCNNormalizeLabelFontIfNeeded(UILabel *label) {
    if (!SCNEnabled || label == nil) return;
    UIFont *font = label.font;
    if (font == nil) return;

    NSString *text = label.text;
    BOOL creditsValue = text.length > 0 && [SCNCreditsValueTexts() containsObject:text];
    BOOL settingsRow = !creditsValue && SCNIsBoldSystem17Font(font);
    if (!creditsValue && !settingsRow) return;
    if (!SCNIsSideStoreProcess()) return;

    if (creditsValue) {
        UIFont *regular = [UIFont systemFontOfSize:font.pointSize];
        if (regular != nil && !SCNFontMatches(font, regular)) label.font = regular;
        return;
    }
    if (SCNIsSettingsController(SCNOwningViewController(label))) {
        UIFont *medium = [UIFont systemFontOfSize:font.pointSize weight:UIFontWeightMedium];
        if (medium != nil && !SCNFontMatches(font, medium)) label.font = medium;
    }
}

static NSAttributedString *SCNTranslatedAttributed(NSAttributedString *input) {
    if (!SCNEnabled || input.length == 0) return input;
    NSString *plain = input.string;
    NSString *t = SCNTranslate(plain);
    if (t == plain || [t isEqualToString:plain]) return input;
    NSDictionary *attrs = [input attributesAtIndex:0 effectiveRange:NULL] ?: @{};
    return [[NSAttributedString alloc] initWithString:t attributes:attrs];
}

static inline NSString *SCNMaybeTranslate(NSString *text) {
    return SCNBundleIsAllowed(nil) ? SCNTranslate(text) : text;
}

static inline NSAttributedString *SCNMaybeTranslateAttributed(NSAttributedString *text) {
    return SCNBundleIsAllowed(nil) ? SCNTranslatedAttributed(text) : text;
}

static void SCNHookLabelSetText(UILabel *self, SEL _cmd, NSString *text) {
    if (SCNShouldBlankVersionOverlayText(text)) {
        ((void (*)(id, SEL, NSString *))SCNOriginalLabelSetText)(self, _cmd, SCNBlankOverlayText);
        return;
    }
    ((void (*)(id, SEL, NSString *))SCNOriginalLabelSetText)(self, _cmd, SCNMaybeTranslate(text));
    SCNNormalizeLabelFontIfNeeded(self);
}

static void SCNHookLabelSetAttributedText(UILabel *self, SEL _cmd, NSAttributedString *text) {
    if (SCNShouldBlankVersionOverlayText(text.string)) {
        ((void (*)(id, SEL, NSAttributedString *))SCNOriginalLabelSetAttributedText)
            (self, _cmd, SCNBlankOverlayAttributed(text));
        return;
    }
    ((void (*)(id, SEL, NSAttributedString *))SCNOriginalLabelSetAttributedText)(self, _cmd, SCNMaybeTranslateAttributed(text));
    SCNNormalizeLabelFontIfNeeded(self);
}

static void SCNHookLabelAwake(UILabel *self, SEL _cmd) {
    ((void (*)(id, SEL))SCNOriginalLabelAwake)(self, _cmd);
    if (!SCNEnabled || !SCNBundleIsAllowed(nil)) return;
    if (self.text.length > 0) {
        if (SCNShouldBlankVersionOverlayText(self.text)) {
            self.text = SCNBlankOverlayText;
            return;
        }
        NSString *t = SCNTranslate(self.text);
        if (t != self.text && ![t isEqualToString:self.text]) self.text = t;
    }
    if (self.attributedText.length > 0) {
        if (SCNShouldBlankVersionOverlayText(self.attributedText.string)) {
            self.attributedText = SCNBlankOverlayAttributed(self.attributedText);
            return;
        }
        NSAttributedString *t = SCNTranslatedAttributed(self.attributedText);
        if (![t isEqualToAttributedString:self.attributedText]) self.attributedText = t;
    }
    SCNNormalizeLabelFontIfNeeded(self);
}

static void SCNHookCellAwake(UITableViewCell *self, SEL _cmd) {
    ((void (*)(id, SEL))SCNOriginalCellAwake)(self, _cmd);
    if (SCNEnabled && SCNBundleIsAllowed(nil)) {
        SCNLocalizeViewTree(self.contentView);
    }
}

static void SCNHookButtonSetTitle(UIButton *self, SEL _cmd, NSString *title, UIControlState state) {
    ((void (*)(id, SEL, NSString *, UIControlState))SCNOriginalButtonSetTitle)(self, _cmd, SCNMaybeTranslate(title), state);
}

static void SCNHookButtonSetAttributedTitle(UIButton *self, SEL _cmd, NSAttributedString *title, UIControlState state) {
    ((void (*)(id, SEL, NSAttributedString *, UIControlState))SCNOriginalButtonSetAttributedTitle)
        (self, _cmd, SCNMaybeTranslateAttributed(title), state);
}

static void SCNHookBarItemSetTitle(UIBarButtonItem *self, SEL _cmd, NSString *title) {
    ((void (*)(id, SEL, NSString *))SCNOriginalBarItemSetTitle)(self, _cmd, SCNMaybeTranslate(title));
}

static void SCNHookTabItemSetTitle(UITabBarItem *self, SEL _cmd, NSString *title) {
    ((void (*)(id, SEL, NSString *))SCNOriginalTabItemSetTitle)(self, _cmd, SCNMaybeTranslate(title));
}

static void SCNHookNavItemSetTitle(UINavigationItem *self, SEL _cmd, NSString *title) {
    ((void (*)(id, SEL, NSString *))SCNOriginalNavItemSetTitle)(self, _cmd, SCNMaybeTranslate(title));
}

static void SCNHookNavItemSetBackTitle(UINavigationItem *self, SEL _cmd, NSString *title) {
    ((void (*)(id, SEL, NSString *))SCNOriginalNavItemSetBackTitle)(self, _cmd, SCNMaybeTranslate(title));
}

static void SCNHookNavItemSetPrompt(UINavigationItem *self, SEL _cmd, NSString *prompt) {
    ((void (*)(id, SEL, NSString *))SCNOriginalNavItemSetPrompt)(self, _cmd, SCNMaybeTranslate(prompt));
}

static void SCNHookSegmentSetTitle(UISegmentedControl *self, SEL _cmd, NSString *title, NSUInteger segment) {
    ((void (*)(id, SEL, NSString *, NSUInteger))SCNOriginalSegmentSetTitle)(self, _cmd, SCNMaybeTranslate(title), segment);
}

static void SCNHookViewControllerSetTitle(UIViewController *self, SEL _cmd, NSString *title) {
    ((void (*)(id, SEL, NSString *))SCNOriginalViewControllerSetTitle)(self, _cmd, SCNMaybeTranslate(title));
}

static void SCNHookAlertSetMessage(UIAlertController *self, SEL _cmd, NSString *message) {
    ((void (*)(id, SEL, NSString *))SCNOriginalAlertSetMessage)(self, _cmd, SCNMaybeTranslate(message));
}

static void SCNHookTextFieldSetPlaceholder(UITextField *self, SEL _cmd, NSString *placeholder) {
    ((void (*)(id, SEL, NSString *))SCNOriginalTextFieldSetPlaceholder)(self, _cmd, SCNMaybeTranslate(placeholder));
}

static void SCNHookSearchBarSetPlaceholder(UISearchBar *self, SEL _cmd, NSString *placeholder) {
    ((void (*)(id, SEL, NSString *))SCNOriginalSearchBarSetPlaceholder)(self, _cmd, SCNMaybeTranslate(placeholder));
}

static void SCNLocalizeViewTree(UIView *view) {
    if (view == nil) return;
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *lbl = (UILabel *)view;
        NSString *lblText = lbl.attributedText.length > 0 ? lbl.attributedText.string : lbl.text;
        if (SCNShouldBlankVersionOverlayText(lblText)) {
            if (SCNOriginalLabelSetText != NULL) {
                ((void (*)(id, SEL, NSString *))SCNOriginalLabelSetText)(lbl, @selector(setText:), SCNBlankOverlayText);
            }
            return;
        }
        // Attributed labels are translated through attributes; assigning -text
        // would discard their colour and font attributes.
        if (lbl.attributedText.length > 0) {
            NSAttributedString *t = SCNTranslatedAttributed(lbl.attributedText);
            if (![t isEqualToAttributedString:lbl.attributedText]) lbl.attributedText = t;
        } else if (lbl.text.length > 0) {
            NSString *t = SCNTranslate(lbl.text);
            if (t != lbl.text && ![t isEqualToString:lbl.text]) lbl.text = t;
        }
        SCNNormalizeLabelFontIfNeeded(lbl);
    } else if ([view isKindOfClass:[UIButton class]]) {
        UIButton *btn = (UIButton *)view;
        NSString *cur = [btn titleForState:UIControlStateNormal];
        if (cur.length > 0) {
            NSString *t = SCNTranslate(cur);
            if (t != cur && ![t isEqualToString:cur]) [btn setTitle:t forState:UIControlStateNormal];
        }
        NSAttributedString *attr = [btn attributedTitleForState:UIControlStateNormal];
        if (attr.length > 0) {
            NSAttributedString *t = SCNTranslatedAttributed(attr);
            if (![t isEqualToAttributedString:attr]) [btn setAttributedTitle:t forState:UIControlStateNormal];
        }
    } else if ([view isKindOfClass:[UITextField class]]) {
        UITextField *field = (UITextField *)view;
        if (field.placeholder.length > 0) {
            NSString *t = SCNTranslate(field.placeholder);
            if (t != field.placeholder && ![t isEqualToString:field.placeholder]) field.placeholder = t;
        }
    } else if ([view isKindOfClass:[UISearchBar class]]) {
        UISearchBar *bar = (UISearchBar *)view;
        if (bar.placeholder.length > 0) {
            NSString *t = SCNTranslate(bar.placeholder);
            if (t != bar.placeholder && ![t isEqualToString:bar.placeholder]) bar.placeholder = t;
        }
    } else if ([view isKindOfClass:[UISegmentedControl class]]) {
        UISegmentedControl *seg = (UISegmentedControl *)view;
        NSInteger count = (NSInteger)seg.numberOfSegments;
        for (NSInteger i = 0; i < count; i++) {
            NSString *cur = [seg titleForSegmentAtIndex:(NSUInteger)i];
            if (cur.length > 0) {
                NSString *t = SCNTranslate(cur);
                if (t != cur && ![t isEqualToString:cur]) [seg setTitle:t forSegmentAtIndex:(NSUInteger)i];
            }
        }
    }
    for (UIView *sub in view.subviews) {
        SCNLocalizeViewTree(sub);
    }
}

static void SCNHookViewWillAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    // Translate late navigation / tab titles before the controller's own
    // viewWillAppear so SideStore's iOS 26 title-mode and floating-tab-bar
    // layout passes see the final text on their first pass.
    if (SCNEnabled && SCNBundleIsAllowed(nil)) {
        NSString *navTitle = self.navigationItem.title;
        if (navTitle.length > 0) {
            NSString *t = SCNTranslate(navTitle);
            if (t != navTitle && ![t isEqualToString:navTitle]) self.navigationItem.title = t;
        }
        NSString *tabTitle = self.tabBarItem.title;
        if (tabTitle.length > 0) {
            NSString *t = SCNTranslate(tabTitle);
            if (t != tabTitle && ![t isEqualToString:tabTitle]) self.tabBarItem.title = t;
        }
    }
    ((void (*)(id, SEL, BOOL))SCNOriginalViewWillAppear)(self, _cmd, animated);
    if (!SCNEnabled || !self.isViewLoaded || !SCNBundleIsAllowed(nil)) return;
    SCNLocalizeViewTree(self.view);
}

#pragma mark - LiveContainer Classic Mode Support

/// Absolute path of this dylib as loaded by the process. LiveContainer's
/// main.c feeds every line of Library/preloadLibraries.txt straight to
/// dlopen(), so the entry must be an absolute path; a bare file name would not
/// resolve against the current working directory.
static NSString *SCNSelfImagePath(void) {
    static dispatch_once_t onceToken;
    static NSString *path = nil;
    dispatch_once(&onceToken, ^{
        Dl_info info;
        if (dladdr((const void *)&SCNSelfImagePath, &info) && info.dli_fname != NULL) {
            path = [NSString stringWithUTF8String:info.dli_fname];
        }
    });
    return path;
}

/// True when this process was started by main.c's preload loop: at that point
/// neither LC_HOME_PATH (set in LiveContainerMain) nor LC_TWEAKS_FOLDER_ROOT
/// (set by LCBootstrap before TweakLoader) exists yet, while the combined app's
/// SideStoreApp.framework is already bundled next to the host executable.
static BOOL SCNDetectPreloadedBeforeLC(void) {
    if (getenv("LC_HOME_PATH") != NULL || getenv("LC_TWEAKS_FOLDER_ROOT") != NULL) return NO;
    return SCNDetectBuiltinSideStore();
}

/// LiveContainer's main.c reads $HOME/Library/preloadLibraries.txt before
/// LiveContainerMain(), dlopen()s every listed path and deletes the file.
/// The built-in SideStore guest is started by relaunching LiveContainer, so
/// queueing this dylib's absolute path here injects it into the SideStore
/// process before LCBootstrap. This bypasses TweakLoader, whose constructor
/// returns early ("Skip loading tweaks") whenever the guest's LCAppInfo.plist
/// sets dontInjectTweakLoader — which the combined app's bundled
/// SideStoreApp.framework/LCAppInfo.plist always does.
///
/// Only the LiveContainer host process (LC_HOME_PATH present) seeds the list;
/// the preloaded guest pass and standalone SideStore injections do not.
static void SCNEnsurePreloadInLiveContainer(void) {
    NSString *selfPath = SCNSelfImagePath();
    if (selfPath.length == 0) return;

    NSString *home = SCNContainerHome();
    if (home.length == 0) return;
    NSString *libDir = [home stringByAppendingPathComponent:@"Library"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:libDir]) {
        [fm createDirectoryAtPath:libDir withIntermediateDirectories:YES attributes:nil error:nil];
    }

    NSString *preloadFile = [libDir stringByAppendingPathComponent:@"preloadLibraries.txt"];
    NSString *existing = [NSString stringWithContentsOfFile:preloadFile encoding:NSUTF8StringEncoding error:nil] ?: @"";
    for (NSString *line in [existing componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if ([line isEqualToString:selfPath]) {
            return;
        }
    }

    NSMutableString *updated = [existing mutableCopy];
    if (updated.length > 0 && ![updated hasSuffix:@"\n"]) [updated appendString:@"\n"];
    [updated appendFormat:@"%@\n", selfPath];
    if ([updated writeToFile:preloadFile atomically:YES encoding:NSUTF8StringEncoding error:nil]) {
        NSLog(@"[SideStoreCN] Queued for next LiveContainer preload: %@", selfPath);
    } else {
        NSLog(@"[SideStoreCN] Failed to write %@", preloadFile);
    }
}

static BOOL SCNHookClassicLaunch(id self, SEL _cmd, NSUInteger classicMode) {
    SCNEnsurePreloadInLiveContainer();
    if (SCNOriginalClassicLaunch != NULL) {
        return ((BOOL (*)(id, SEL, NSUInteger))SCNOriginalClassicLaunch)(self, _cmd, classicMode);
    }
    return YES;
}

#pragma mark - Constructor

__attribute__((constructor))
static void SCNBootstrap(void) {
    if (SCNDetectPreloadedBeforeLC()) {
        SCNPreloadedBeforeLC = YES;
    }
    SCNInitializeDictionary();

    SCNReplaceMethod([NSBundle class],
                    @selector(localizedStringForKey:value:table:),
                    (IMP)&SCNHookLocalized,
                    &SCNOriginalLocalized);

    SCNReplaceMethod([UILabel class], @selector(setText:), (IMP)&SCNHookLabelSetText, &SCNOriginalLabelSetText);
    SCNReplaceMethod([UILabel class], @selector(setAttributedText:), (IMP)&SCNHookLabelSetAttributedText, &SCNOriginalLabelSetAttributedText);
    SCNReplaceMethod([UILabel class], @selector(awakeFromNib), (IMP)&SCNHookLabelAwake, &SCNOriginalLabelAwake);
    SCNReplaceMethod([UITableViewCell class], @selector(awakeFromNib), (IMP)&SCNHookCellAwake, &SCNOriginalCellAwake);

    SCNReplaceMethod([UIButton class], @selector(setTitle:forState:), (IMP)&SCNHookButtonSetTitle, &SCNOriginalButtonSetTitle);
    SCNReplaceMethod([UIButton class], @selector(setAttributedTitle:forState:), (IMP)&SCNHookButtonSetAttributedTitle, &SCNOriginalButtonSetAttributedTitle);
    SCNReplaceMethod([UIBarButtonItem class], @selector(setTitle:), (IMP)&SCNHookBarItemSetTitle, &SCNOriginalBarItemSetTitle);
    SCNReplaceMethod([UITabBarItem class], @selector(setTitle:), (IMP)&SCNHookTabItemSetTitle, &SCNOriginalTabItemSetTitle);
    SCNReplaceMethod([UINavigationItem class], @selector(setTitle:), (IMP)&SCNHookNavItemSetTitle, &SCNOriginalNavItemSetTitle);
    SCNReplaceMethod([UINavigationItem class], @selector(setBackButtonTitle:), (IMP)&SCNHookNavItemSetBackTitle, &SCNOriginalNavItemSetBackTitle);
    SCNReplaceMethod([UINavigationItem class], @selector(setPrompt:), (IMP)&SCNHookNavItemSetPrompt, &SCNOriginalNavItemSetPrompt);
    SCNReplaceMethod([UISegmentedControl class], @selector(setTitle:forSegmentAtIndex:), (IMP)&SCNHookSegmentSetTitle, &SCNOriginalSegmentSetTitle);
    SCNReplaceMethod([UIViewController class], @selector(setTitle:), (IMP)&SCNHookViewControllerSetTitle, &SCNOriginalViewControllerSetTitle);
    SCNReplaceMethod([UIAlertController class], @selector(setMessage:), (IMP)&SCNHookAlertSetMessage, &SCNOriginalAlertSetMessage);
    SCNReplaceMethod([UITextField class], @selector(setPlaceholder:), (IMP)&SCNHookTextFieldSetPlaceholder, &SCNOriginalTextFieldSetPlaceholder);
    SCNReplaceMethod([UISearchBar class], @selector(setPlaceholder:), (IMP)&SCNHookSearchBarSetPlaceholder, &SCNOriginalSearchBarSetPlaceholder);
    SCNReplaceMethod([UIViewController class], @selector(viewWillAppear:), (IMP)&SCNHookViewWillAppear, &SCNOriginalViewWillAppear);

    Class lcUtils = NSClassFromString(@"LCSharedUtils");
    if (lcUtils != Nil) {
        SCNReplaceClassMethod(lcUtils,
                              NSSelectorFromString(@"launchToGuestAppWithClassicMode:"),
                              (IMP)&SCNHookClassicLaunch,
                              &SCNOriginalClassicLaunch);
        if (SCNOriginalClassicLaunch != NULL) {
            SCNClassicHookInstalled = YES;
            NSLog(@"[SideStoreCN] LC classic launch hook ready.");
        } else {
            NSLog(@"[SideStoreCN] LC classic launch hook not installed; relying on host preload seeding.");
        }
    }

    if (getenv("LC_HOME_PATH") != NULL && SCNBuiltinSideStoreContext && !SCNMainBundleIsSideStore()) {
        // Running inside the LiveContainer host process (TweakLoader add-on
        // context). Queue ourselves so the next classic-mode relaunch that opens
        // the built-in SideStore starts with this dylib preloaded.
        SCNEnsurePreloadInLiveContainer();
    }

    NSLog(@"[SideStoreCN] Hooks armed (build=%s); preloaded=%d builtinSideStore=%d",
          SCNBuildTag, SCNPreloadedBeforeLC, SCNBuiltinSideStoreContext);
}

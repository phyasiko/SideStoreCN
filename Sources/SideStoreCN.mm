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
static unsigned long SCNUIFontMediumHits = 0;
static unsigned long SCNUIFontRegularHits = 0;
static unsigned long SCNLateNavTitleFixes = 0;
static unsigned long SCNLateTabTitleFixes = 0;
static double SCNSideStoreDetectedAt = 0;
static NSUInteger SCNKeyCount = 0;
static NSUInteger SCNMaxKeyLength = 0;
static BOOL SCNExternalJSONFound = NO;

static const NSUInteger SCNSwiftUITextBridgeVersion = 3;
static const NSUInteger SCNSwiftUIFontBridgeVersion = 2;
static const NSUInteger SCNUIFontPolicyVersion = 4;
static const NSUInteger SCNMaxExternalJSONBytes = 8 * 1024 * 1024;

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
        @"schemaVersion": @1,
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
        @"uiFontPolicyVersion": @(SCNUIFontPolicyVersion),
        @"uiFontMediumHits": @(__atomic_load_n(&SCNUIFontMediumHits, __ATOMIC_RELAXED)),
        @"uiFontRegularHits": @(__atomic_load_n(&SCNUIFontRegularHits, __ATOMIC_RELAXED)),
        @"lateNavTitleFixes": @(__atomic_load_n(&SCNLateNavTitleFixes, __ATOMIC_RELAXED)),
        @"lateTabTitleFixes": @(__atomic_load_n(&SCNLateTabTitleFixes, __ATOMIC_RELAXED)),
        @"sideStoreDetectedAt": @(SCNSideStoreDetectedAt),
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

/// Debounced status rewrite for counters that change after launch (UIKit font
/// hits, late title fixes). At most one write is pending at any time.
static void SCNScheduleDebouncedStatusRefresh(void) {
    static bool pending = false;
    bool expected = false;
    if (!__atomic_compare_exchange_n(&pending, &expected, true, false,
                                     __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        __atomic_store_n(&pending, false, __ATOMIC_RELAXED);
        SCNWriteStatusJSON(SCNOrigin, SCNKeyCount, SCNExternalJSONFound);
    });
}

static BOOL SCNIsSideStoreProcess(void) {
    BOOL isSideStore = SCNComputeSideStoreProcess();
    if (isSideStore) {
        if (SCNSideStoreDetectedAt == 0) {
            SCNSideStoreDetectedAt = [[NSDate date] timeIntervalSince1970];
            NSLog(@"[SideStoreCN] SideStore process detected (preloaded=%d)", SCNPreloadedBeforeLC);
        }
        SCNScheduleStatusRefresh();
    }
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
static IMP SCNOriginalLabelDidMoveToWindow = NULL;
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
/// It overlaps SideStore's custom tab bar, so hide the label whenever it appears.
static BOOL SCNIsLiveContainerVersionOverlayText(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length < 16) return NO;
    if (![text hasPrefix:@"LC "]) return NO;
    if ([text rangeOfString:@", SS "].location == NSNotFound) return NO;
    if ([text rangeOfString:@"iOS "].location == NSNotFound) return NO;
    return [text rangeOfString:@"\niOS "].location != NSNotFound ||
           [text rangeOfString:@", iOS "].location != NSNotFound;
}

/// LiveContainer hosts the watermark in a transparent PassthroughWindow at
/// UIWindowLevelAlert. Hiding only the label left that alert-level window in the
/// scene; hide the whole overlay window once the label is attached (class check
/// guarantees a SideStore window can never be touched).
static void SCNHideOverlayWindowForLabel(UILabel *label) {
    UIWindow *window = label.window;
    if (window == nil || window.hidden) return;
    if (![NSStringFromClass([window class]) containsString:@"PassthroughWindow"]) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        window.hidden = YES;
    });
}

static BOOL SCNShouldHideVersionOverlayLabel(UILabel *label, NSString *text) {
    if (!SCNEnabled || !SCNIsLiveContainerVersionOverlayText(text)) return NO;
    if (!label.hidden) {
        label.hidden = YES;
        NSLog(@"[SideStoreCN] Hid LiveContainer version overlay label");
    }
    SCNHideOverlayWindowForLabel(label);
    return YES;
}

/// Settings typography policy (SideStore storyboard uses 17 pt labels):
///   - account field labels (Name / Email / Type)         -> Medium (same as list rows)
///   - credits role labels (Developers / UI Designer /
///     Asset Designer / Licenses)                         -> Medium (same as list rows)
///   - credits value labels (SideStore Team / Fabian /
///     Chris)                                             -> Regular
///   - top-level list rows inside SettingsViewController
///     (boldSystem 17pt)                                  -> Medium
///
/// Labels are matched by final (translated) text and the target weight is
/// applied at the label's current point size. UIFont -isEqual: considers the
/// system Regular and Medium fonts of the same size equal (same symbolic
/// traits), which made v1.2.4 skip the Regular -> Medium rewrite; the
/// descriptor weight trait is compared instead.
static NSSet<NSString *> *SCNAccountFieldTexts(void) {
    static NSSet<NSString *> *texts;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        texts = [NSSet setWithArray:@[@"名称", @"电子邮箱", @"类型",
                                      @"Name", @"Email", @"Type"]];
    });
    return texts;
}

static NSSet<NSString *> *SCNCreditsRoleTexts(void) {
    static NSSet<NSString *> *texts;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        texts = [NSSet setWithArray:@[@"开发者", @"界面设计器", @"资源设计器", @"许可证",
                                      @"Developers", @"UI Designer", @"Asset Designer", @"Licenses"]];
    });
    return texts;
}

static NSSet<NSString *> *SCNCreditsValueTexts(void) {
    static NSSet<NSString *> *texts;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        texts = [NSSet setWithArray:@[@"SideStore 团队", @"SideStore Team",
                                      @"Fabian (thdev)", @"Chris (LitRitt)"]];
    });
    return texts;
}

/// Cached target fonts. Only the common 17pt size is cached; any other point
/// size creates a one-off font (only reached by matched labels).
static UIFont *SCNMediumFontForSize(CGFloat size) {
    if (fabs(size - 17.0) < 0.01) {
        static UIFont *font;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
        });
        return font;
    }
    return [UIFont systemFontOfSize:size weight:UIFontWeightMedium];
}

static UIFont *SCNRegularFontForSize(CGFloat size) {
    if (fabs(size - 17.0) < 0.01) {
        static UIFont *font;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            font = [UIFont systemFontOfSize:17];
        });
        return font;
    }
    return [UIFont systemFontOfSize:size];
}

static BOOL SCNFontIsSize17(UIFont *font) {
    if (font == nil) return NO;
    CGFloat size = font.pointSize;
    return size >= 16.99 && size <= 17.01;
}

/// Compare the descriptor weight trait rather than -isEqual: so weight-only
/// differences (Regular 0.0 vs Medium 0.23) are detected reliably.
static BOOL SCNFontMatchesTarget(UIFont *font, UIFont *target) {
    if (font == nil || target == nil) return NO;
    if (fabs(font.pointSize - target.pointSize) > 0.01) return NO;
    NSDictionary *ft = [font.fontDescriptor objectForKey:UIFontDescriptorTraitsAttribute];
    NSDictionary *tt = [target.fontDescriptor objectForKey:UIFontDescriptorTraitsAttribute];
    NSNumber *fw = [ft objectForKey:UIFontWeightTrait];
    NSNumber *tw = [tt objectForKey:UIFontWeightTrait];
    if (fw != nil && tw != nil) return fabs(fw.doubleValue - tw.doubleValue) <= 0.02;
    return [font.fontName isEqualToString:target.fontName];
}

/// True when `font` is the default bold system font at the settings-list row
/// size (17pt). Other bold sizes (navigation titles, headers) are left alone.
static BOOL SCNIsBoldSystem17Font(UIFont *font) {
    if (!SCNFontIsSize17(font)) return NO;
    if ((font.fontDescriptor.symbolicTraits & UIFontDescriptorTraitBold) == 0) return NO;
    static UIFont *systemBold;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        systemBold = [UIFont boldSystemFontOfSize:17];
    });
    return [font isEqual:systemBold] || [font.fontName isEqualToString:systemBold.fontName];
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

/// Cheap first-character filter covering every candidate text (ASCII names
/// and the CJK labels) so unrelated labels leave before any hashing.
static BOOL SCNIsCandidateText(NSString *text) {
    NSUInteger len = text.length;
    if (len < 2 || len > 16) return NO;
    unichar first = [text characterAtIndex:0];
    switch (first) {
        case 'N': case 'E': case 'T': case 'D': case 'U': case 'A': case 'L':
        case 'S': case 'F': case 'C':
        case 0x540D: /* 名 */ case 0x7535: /* 电 */ case 0x7C7B: /* 类 */
        case 0x5F00: /* 开 */ case 0x754C: /* 界 */ case 0x8D44: /* 资 */
        case 0x8BB8: /* 许 */:
            return YES;
        default:
            return NO;
    }
}

static void SCNNormalizeLabelFontIfNeeded(UILabel *label) {
    UIFont *font = label.font;
    if (font == nil) return;

    NSString *text = label.text;
    if (text.length == 0) text = label.attributedText.string;
    BOOL textCandidate = SCNIsCandidateText(text);
    // Candidate-text filtering and settings-row detection must stay
    // independent: some Settings list rows ("Change App Icon", "Date",
    // "Send Feedback", ...) also start with a candidate letter, and v1.2.5's
    // first draft skipped them because maybeSettingsRow was tied to
    // !textCandidate. Non-17pt labels leave here without touching process
    // detection.
    BOOL maybeSettingsRow = SCNIsBoldSystem17Font(font);
    if (!textCandidate && !maybeSettingsRow) return;
    if (!SCNEnabled || !SCNIsSideStoreProcess()) return;

    if (textCandidate) {
        UIFont *target = nil;
        BOOL isMedium = NO;
        if ([SCNCreditsValueTexts() containsObject:text]) {
            target = SCNRegularFontForSize(font.pointSize);
        } else if ([SCNAccountFieldTexts() containsObject:text] ||
                   [SCNCreditsRoleTexts() containsObject:text]) {
            target = SCNMediumFontForSize(font.pointSize);
            isMedium = YES;
        }
        if (target != nil) {
            if (!SCNFontMatchesTarget(font, target)) {
                label.font = target;
                unsigned long hits = __atomic_add_fetch(isMedium ? &SCNUIFontMediumHits : &SCNUIFontRegularHits,
                                                         1, __ATOMIC_RELAXED);
                if (isMedium && hits == 1) {
                    NSLog(@"[SideStoreCN] UIKit font policy active (policy=%lu)", (unsigned long)SCNUIFontPolicyVersion);
                }
                SCNScheduleDebouncedStatusRefresh();
            }
            return;
        }
    }

    if (maybeSettingsRow && SCNIsSettingsController(SCNOwningViewController(label))) {
        UIFont *medium = SCNMediumFontForSize(17);
        if (!SCNFontMatchesTarget(font, medium)) {
            label.font = medium;
            __atomic_fetch_add(&SCNUIFontMediumHits, 1, __ATOMIC_RELAXED);
            SCNScheduleDebouncedStatusRefresh();
        }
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
    if (SCNShouldHideVersionOverlayLabel(self, text)) {
        ((void (*)(id, SEL, NSString *))SCNOriginalLabelSetText)(self, _cmd, text);
        return;
    }
    ((void (*)(id, SEL, NSString *))SCNOriginalLabelSetText)(self, _cmd, SCNMaybeTranslate(text));
    SCNNormalizeLabelFontIfNeeded(self);
}

static void SCNHookLabelSetAttributedText(UILabel *self, SEL _cmd, NSAttributedString *text) {
    if (SCNShouldHideVersionOverlayLabel(self, text.string)) {
        ((void (*)(id, SEL, NSAttributedString *))SCNOriginalLabelSetAttributedText)(self, _cmd, text);
        return;
    }
    ((void (*)(id, SEL, NSAttributedString *))SCNOriginalLabelSetAttributedText)(self, _cmd, SCNMaybeTranslateAttributed(text));
    SCNNormalizeLabelFontIfNeeded(self);
}

static void SCNHookLabelAwake(UILabel *self, SEL _cmd) {
    ((void (*)(id, SEL))SCNOriginalLabelAwake)(self, _cmd);
    if (!SCNEnabled || !SCNBundleIsAllowed(nil)) return;
    if (self.text.length > 0) {
        if (SCNShouldHideVersionOverlayLabel(self, self.text)) return;
        NSString *t = SCNTranslate(self.text);
        if (t != self.text && ![t isEqualToString:self.text]) self.text = t;
    }
    if (self.attributedText.length > 0) {
        NSAttributedString *t = SCNTranslatedAttributed(self.attributedText);
        if (![t isEqualToAttributedString:self.attributedText]) self.attributedText = t;
    }
    SCNNormalizeLabelFontIfNeeded(self);
}

/// Once the label is in a window the responder chain reaches its view
/// controller, so SettingsViewController rows decoded from a storyboard cell
/// prototype are normalized even when awakeFromNib ran before attachment.
static void SCNHookLabelDidMoveToWindow(UILabel *self, SEL _cmd) {
    ((void (*)(id, SEL))SCNOriginalLabelDidMoveToWindow)(self, _cmd);
    if (self.window == nil) return;
    if (SCNIsLiveContainerVersionOverlayText(self.text)) {
        SCNShouldHideVersionOverlayLabel(self, self.text);
        return;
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
        if (SCNShouldHideVersionOverlayLabel(lbl, lbl.text)) return;
        if (lbl.text.length > 0) {
            NSString *t = SCNTranslate(lbl.text);
            if (t != lbl.text && ![t isEqualToString:lbl.text]) lbl.text = t;
        }
        if (lbl.attributedText.length > 0) {
            NSAttributedString *t = SCNTranslatedAttributed(lbl.attributedText);
            if (![t isEqualToAttributedString:lbl.attributedText]) lbl.attributedText = t;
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
    // Late titles (not translated at setter time) are translated BEFORE the
    // controller's own viewWillAppear so UIKit and SideStore's iOS 26 title /
    // floating-tab-bar layout passes see the final text on the first pass.
    // Previously this ran afterwards and could leave bar labels mid-transition
    // until the next tap re-asserted the layout.
    if (SCNEnabled && SCNBundleIsAllowed(nil)) {
        NSString *navTitle = self.navigationItem.title;
        if (navTitle.length > 0) {
            NSString *t = SCNTranslate(navTitle);
            if (t != navTitle && ![t isEqualToString:navTitle]) {
                self.navigationItem.title = t;
                __atomic_fetch_add(&SCNLateNavTitleFixes, 1, __ATOMIC_RELAXED);
                SCNScheduleDebouncedStatusRefresh();
            }
        }
        NSString *tabTitle = self.tabBarItem.title;
        if (tabTitle.length > 0) {
            NSString *t = SCNTranslate(tabTitle);
            if (t != tabTitle && ![t isEqualToString:tabTitle]) {
                self.tabBarItem.title = t;
                __atomic_fetch_add(&SCNLateTabTitleFixes, 1, __ATOMIC_RELAXED);
                SCNScheduleDebouncedStatusRefresh();
            }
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
    SCNReplaceMethod([UILabel class], @selector(didMoveToWindow), (IMP)&SCNHookLabelDidMoveToWindow, &SCNOriginalLabelDidMoveToWindow);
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

    NSLog(@"[SideStoreCN] Hooks armed; preloaded=%d builtinSideStore=%d",
          SCNPreloadedBeforeLC, SCNBuiltinSideStoreContext);
}

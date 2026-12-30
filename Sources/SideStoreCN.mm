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
//    - v1.3.3 translates every screen and applies typography only inside
//      Settings: the UIKit settings rows and credits values use 17pt Medium,
//      and SwiftUI settings sub-pages soften 15-18pt semibold/bold and
//      .headline to Medium through a gate that checks the topmost controller
//      belongs to the settings navigation stack (including children embedded under LaunchViewController). No watermark manipulation.
//      The constructor performs no disk I/O and no JSON parsing (dictionary
//      loads lazily, pre-warmed in the background), hooks exit on a single
//      volatile flag in the SideStore guest, already-localized CJK text is
//      rejected before hashing, the view-tree sweep runs once per view
//      controller, and the SwiftUI text wrapper filters non-Latin strings
//      before bridging to Objective-C.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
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
/// Set once the running guest is SideStore; hot hooks then just read it.
static volatile BOOL SCNGuestActive = NO;
static NSString *SCNLaunchHome = nil;
static NSUInteger SCNKeyCount = 0;
static NSUInteger SCNMaxKeyLength = 0;
static BOOL SCNExternalJSONFound = NO;

static const NSUInteger SCNSwiftUITextBridgeVersion = 3;
static const NSUInteger SCNMaxExternalJSONBytes = 8 * 1024 * 1024;
/// Must match VERSION; written to status.json so diagnostics identify the build.
static const char SCNBuildTag[] = "1.3.3";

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

/// Single serial queue for every status.json rewrite; never runs on the main
/// thread or a caller thread.
static dispatch_queue_t SCNStatusQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.sidestorecn.status", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static void SCNWriteStatusJSON(NSString *source, NSUInteger keyCount, BOOL externalFound) {
    NSString *dir = SCNDocumentsSubdir();
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    NSDictionary *status = @{
        @"schemaVersion": @5,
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
        @"swiftUIFontBridgeHit": @(SCNSwiftUIFontBridgeHit),
        @"checkedAt": @([[NSDate date] timeIntervalSince1970])
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:status options:NSJSONWritingPrettyPrinted error:nil];
    [data writeToFile:[dir stringByAppendingPathComponent:@"status.json"] atomically:YES];
}

/// Requests an asynchronous status.json rewrite. Coalesced: at most one block
/// is queued at a time, so callers only flip one atomic flag.
static void SCNScheduleStatusRefresh(void) {
    // Dictionary not loaded yet: SCNInitializeDictionary schedules the first
    // real write itself once it has real values to report.
    if (SCNDictionary == nil) return;
    static bool pending = false;
    if (__atomic_exchange_n(&pending, true, __ATOMIC_ACQ_REL)) return;
    dispatch_async(SCNStatusQueue(), ^{
        __atomic_store_n(&pending, false, __ATOMIC_RELEASE);
        SCNWriteStatusJSON(SCNOrigin, SCNKeyCount, SCNExternalJSONFound);
    });
}

/// Slow path, only used until SCNGuestActive flips. It re-evaluates only when
/// the main-bundle instance or the dyld image count changed (the two events
/// that mark the switch from the LiveContainer host to the built-in SideStore
/// guest), so hooks running in the host UI stay nearly free too.
static BOOL SCNCheckGuestActiveSlow(void) {
    static const void *lastMainBundle = NULL;
    static uint32_t lastImageCount = 0;
    NSBundle *main = [NSBundle mainBundle];
    const void *mainPtr = (__bridge const void *)main;
    uint32_t count = _dyld_image_count();
    if (mainPtr == lastMainBundle && count == lastImageCount) return NO;
    lastMainBundle = mainPtr;
    lastImageCount = count;
    if (SCNComputeSideStoreProcess()) {
        SCNGuestActive = YES;
        return YES;
    }
    return NO;
}

/// Hot-path process check: a single volatile load once active.
static inline BOOL SCNIsSideStoreProcess(void) {
    if (__builtin_expect(SCNGuestActive, 1)) return YES;
    return SCNCheckGuestActiveSlow();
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
        NSString *externalPath = [SCNDocumentsSubdir() stringByAppendingPathComponent:@"zh-Hans.json"];
        NSData *extData = [NSData dataWithContentsOfFile:externalPath];
        BOOL externalFound = (extData != nil);

        NSDictionary<NSString *, NSString *> *dict = nil;
        if (externalFound) {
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
        // Status is written asynchronously on a background serial queue.
        SCNScheduleStatusRefresh();
    });
}

#pragma mark - Translation Lookup

static NSCharacterSet *SCNWhitespaceSet(void) {
    static NSCharacterSet *set;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ set = [NSCharacterSet whitespaceAndNewlineCharacterSet]; });
    return set;
}

/// Inline, allocation-free approximation of the whitespace set used for
/// storyboard padding (ASCII control/space, NBSP and ideographic space).
static inline BOOL SCNIsEdgeWhitespace(unichar c) {
    return c <= 0x20 || c == 0xA0 || c == 0x3000;
}

static NSString *SCNTranslate(NSString *input) {
    if (!SCNEnabled || input.length == 0) return input;
    if (SCNDictionary == nil) SCNInitializeDictionary();

    NSUInteger len = input.length;
    if (len > SCNMaxKeyLength + 16) return input;

    // Fast reject: every key is ASCII except three typographic-quote keys
    // starting with U+201C, so already-localized CJK text returns before any
    // dictionary lookup or whitespace scan.
    unichar first = [input characterAtIndex:0];
    if (first >= 128) {
        if (first == 0x201C && len <= SCNMaxKeyLength) {
            NSString *hit = SCNDictionary[input];
            if (hit.length > 0) return hit;
        } else if (!SCNIsEdgeWhitespace(first)) {
            return input;
        }
    } else if (len <= SCNMaxKeyLength) {
        NSString *hit = SCNDictionary[input];
        if (hit.length > 0) return hit;
    }

    // Bounded whitespace tolerance for storyboard / attributed strings.
    // Only allocate a trimmed copy when the string is actually padded.
    if (len > 2) {
        BOOL edge = SCNIsEdgeWhitespace(first);
        if (!edge) edge = SCNIsEdgeWhitespace([input characterAtIndex:len - 1]);
        if (edge) {
            NSString *trimmed = [input stringByTrimmingCharactersInSet:SCNWhitespaceSet()];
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
        SCNScheduleStatusRefresh();
    });
}

/// Called by the Swift wrappers in SwiftUITextBridge.swift after litehook
/// rebinds SwiftUI's initializers inside SideStoreApp.framework. Returns nil
/// when no translation applies so Swift keeps SwiftUI's stock behaviour.
extern "C" NSString *SCNTranslateSwiftUIText(NSString *source) {
    if (!SCNEnabled) return nil;
    if (![source isKindOfClass:[NSString class]] || source.length == 0) return nil;
    if (!SCNIsSideStoreProcess()) return nil;
    NSString *translated = SCNTranslate(source);
    if (translated == nil || translated == source || [translated isEqualToString:source]) return nil;
    SCNRecordSwiftUIBridgeHit(source);
    return translated;
}

/// Called by the SwiftUI font wrappers only after the settings gate allowed a
/// weight to be softened; records the hit once (no hot path).
extern "C" void SCNNotifySwiftUIFontBridge(void) {
    if (__builtin_expect(SCNSwiftUIFontBridgeHit, 1)) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        SCNSwiftUIFontBridgeHit = YES;
        SCNScheduleStatusRefresh();
    });
}

#pragma mark - Bundle Filter

/// Only translate while SideStore is the running guest, and only for the main
/// bundle, bundles living inside it, or bundles explicitly identified as
/// SideStore. LiveContainer's own UI and Apple frameworks are never touched.
static BOOL SCNBundleIsAllowed(NSBundle *bundle) {
    if (!SCNIsSideStoreProcess()) return NO;
    if (bundle == nil) return YES;
    // Main bundle is the common case (NSLocalizedString / Bundle.main) and is
    // always allowed while the SideStore guest is active: skip bundlePath,
    // UTF-8 conversion and strcmp.
    if (bundle == [NSBundle mainBundle]) return YES;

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
    if (bundle == CFBundleGetMainBundle()) return YES;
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

#pragma mark - Settings Typography

/// Right-hand values on the credits page (Settings.storyboard). Left-hand role
/// labels (Developers / UI Designer / Asset Designer) and account fields are
/// intentionally untouched.
static NSSet<NSString *> *SCNCreditsValueTexts(void) {
    static NSSet<NSString *> *texts;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        texts = [NSSet setWithArray:@[@"SideStore 团队", @"SideStore Team",
                                      @"Fabian (thdev)", @"Chris (LitRitt)"]];
    });
    return texts;
}

/// Compares font identity by name: UIFont -isEqual: treats same-size system
/// fonts of different weights (Regular / Medium / Semibold) as equal.
static BOOL SCNFontMatches(UIFont *font, UIFont *target) {
    if (font == nil || target == nil) return NO;
    if (font.pointSize < target.pointSize - 0.01 || font.pointSize > target.pointSize + 0.01) return NO;
    return [font.fontName isEqualToString:target.fontName];
}

static UIFont *SCNBold17Font(void) {
    static UIFont *font;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ font = [UIFont boldSystemFontOfSize:17]; });
    return font;
}

static UIFont *SCNMedium17Font(void) {
    static UIFont *font;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    });
    return font;
}

/// True when `font` is the default bold system font at the settings-list row
/// size (17pt). Other bold sizes (navigation titles, headers) are left alone.
static BOOL SCNIsBoldSystem17Font(UIFont *font) {
    if (font == nil) return NO;
    CGFloat size = font.pointSize;
    if (size < 16.99 || size > 17.01) return NO;
    return SCNFontMatches(font, SCNBold17Font());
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
    const char *name = object_getClassName(vc);
    return name != NULL && strstr(name, "SettingsViewController") != NULL;
}

/// True when the label already displays `target` (plain font or the font
/// attribute of its attributed text).
static BOOL SCNLabelMatchesFont(UILabel *label, UIFont *target) {
    if (target == nil) return NO;
    NSAttributedString *attr = label.attributedText;
    if (attr.length > 0) {
        id attrFont = [attr attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
        if ([attrFont isKindOfClass:[UIFont class]]) return SCNFontMatches((UIFont *)attrFont, target);
    }
    return SCNFontMatches(label.font, target);
}

/// Applies a font to a label. Storyboard labels may carry attributed text, for
/// which -[UILabel setFont:] has no visible effect; those get a full-range
/// NSFontAttributeName rewrite through the original setter (no re-entry).
static void SCNApplyLabelFont(UILabel *label, UIFont *font) {
    if (label.attributedText.length > 0) {
        NSMutableAttributedString *attr = [label.attributedText mutableCopy];
        [attr addAttribute:NSFontAttributeName value:font range:NSMakeRange(0, attr.length)];
        if (SCNOriginalLabelSetAttributedText != NULL) {
            ((void (*)(id, SEL, NSAttributedString *))SCNOriginalLabelSetAttributedText)
                (label, @selector(setAttributedText:), attr);
        } else {
            label.font = font;
        }
    } else {
        label.font = font;
    }
}

/// UIKit typography policy (both targets are 17pt):
///   - credits values (right column, three names) -> Medium 17pt
///   - top-level Settings list rows (boldSystem 17pt inside
///     SettingsViewController) -> Medium 17pt
/// Everything else keeps SideStore's original font. A point-size check exits
/// first, then one set lookup / one fontName compare, so ordinary labels never
/// reach process detection or the responder-chain walk.
static void SCNNormalizeLabelFontIfNeeded(UILabel *label) {
    if (!SCNEnabled || label == nil) return;
    UIFont *font = label.font;
    if (font == nil) return;
    CGFloat size = font.pointSize;
    if (size < 16.99 || size > 17.01) return;

    NSString *text = label.text;
    if (text.length == 0) text = label.attributedText.string;
    if (text.length == 0) return;
    BOOL creditsValue = [SCNCreditsValueTexts() containsObject:text];
    if (!creditsValue && !SCNFontMatches(font, SCNBold17Font())) return;
    if (!SCNIsSideStoreProcess()) return;

    if (creditsValue || SCNIsSettingsController(SCNOwningViewController(label))) {
        UIFont *medium = SCNMedium17Font();
        if (medium != nil && !SCNLabelMatchesFont(label, medium)) SCNApplyLabelFont(label, medium);
    }
}

/// True when the view controller belongs to the Settings navigation stack:
/// SettingsViewController itself, a page pushed onto it (including SwiftUI
/// sub-pages hosted in UIHostingController), or anything presented from it.
static BOOL SCNControllerInsideSettingsStack(UIViewController *vc, int depth) {
    if (vc == nil || depth > 12) return NO;
    if (SCNIsSettingsController(vc)) return YES;
    if ([vc isKindOfClass:[UINavigationController class]]) {
        for (UIViewController *item in ((UINavigationController *)vc).viewControllers) {
            if (SCNControllerInsideSettingsStack(item, depth + 1)) return YES;
        }
        return NO;
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UIViewController *selected = ((UITabBarController *)vc).selectedViewController;
        return SCNControllerInsideSettingsStack(selected, depth + 1);
    }
    UINavigationController *nav = vc.navigationController;
    if (nav != nil && nav != vc) {
        for (UIViewController *item in nav.viewControllers) {
            if (SCNIsSettingsController(item)) return YES;
        }
    }
    UIViewController *presenter = vc.presentingViewController;
    if (presenter != nil && presenter != vc &&
        SCNControllerInsideSettingsStack(presenter, depth + 1)) return YES;
    UIViewController *parent = vc.parentViewController;
    if (parent != nil && parent != vc && parent != nav &&
        SCNControllerInsideSettingsStack(parent, depth + 1)) return YES;
    // SideStore keeps LaunchViewController as the window's root and embeds the
    // TabBarController as a child instead of replacing rootViewController.
    // Walk embedded children so the Settings stack is still reachable.
    for (UIViewController *child in vc.childViewControllers) {
        if (child != vc && SCNControllerInsideSettingsStack(child, depth + 1)) return YES;
    }
    return NO;
}

static BOOL SCNWindowStackInSettings(UIWindow *window) {
    UIViewController *vc = window.rootViewController;
    for (int i = 0; i < 8 && vc != nil; i++) {
        for (int j = 0; j < 8 && vc.presentedViewController != nil; j++) {
            vc = vc.presentedViewController;
        }
        UIViewController *next = nil;
        if ([vc isKindOfClass:[UINavigationController class]]) {
            next = ((UINavigationController *)vc).topViewController;
        } else if ([vc isKindOfClass:[UITabBarController class]]) {
            next = ((UITabBarController *)vc).selectedViewController;
        }
        if (next == nil || next == vc) break;
        vc = next;
    }
    return vc != nil && SCNControllerInsideSettingsStack(vc, 0);
}

/// Gate called by the SwiftUI font wrappers. YES only while the key window
/// shows the Settings stack, so 15-18pt semibold/bold and .headline become
/// Medium in Settings (sub-pages, pushed pages and sheets) and stay untouched
/// everywhere else. Result is cached for 50 ms so repeated body evaluations
/// stay cheap.
extern "C" BOOL SCNShouldSoftenSwiftUIFont(void) {
    if (!SCNEnabled || !SCNIsSideStoreProcess()) return NO;
    static CFAbsoluteTime lastCheck = 0;
    static BOOL lastAnswer = NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now >= lastCheck && now - lastCheck < 0.05) return lastAnswer;
    lastCheck = now;
    lastAnswer = NO;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        if (windowScene.activationState == UISceneActivationStateBackground) continue;
        UIWindow *keyWindow = nil;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow) { keyWindow = window; break; }
        }
        if (keyWindow == nil) continue;
        if (SCNWindowStackInSettings(keyWindow)) { lastAnswer = YES; break; }
    }
    return lastAnswer;
}

#pragma mark - UIKit Text Hooks

static void SCNLocalizeViewTree(UIView *view);

static NSAttributedString *SCNTranslatedAttributed(NSAttributedString *input) {
    if (!SCNEnabled || input.length == 0) return input;
    NSString *plain = input.string;
    NSString *t = SCNTranslate(plain);
    if (t == plain || [t isEqualToString:plain]) return input;
    NSDictionary *attrs = [input attributesAtIndex:0 effectiveRange:NULL] ?: @{};
    return [[NSAttributedString alloc] initWithString:t attributes:attrs];
}

static inline NSString *SCNMaybeTranslate(NSString *text) {
    if (text.length == 0) return text;
    if (!SCNIsSideStoreProcess()) return text;
    return SCNTranslate(text);
}

static inline NSAttributedString *SCNMaybeTranslateAttributed(NSAttributedString *text) {
    if (text.length == 0) return text;
    if (!SCNIsSideStoreProcess()) return text;
    return SCNTranslatedAttributed(text);
}

static void SCNHookLabelSetText(UILabel *self, SEL _cmd, NSString *text) {
    ((void (*)(id, SEL, NSString *))SCNOriginalLabelSetText)(self, _cmd, SCNMaybeTranslate(text));
    SCNNormalizeLabelFontIfNeeded(self);
}

static void SCNHookLabelSetAttributedText(UILabel *self, SEL _cmd, NSAttributedString *text) {
    ((void (*)(id, SEL, NSAttributedString *))SCNOriginalLabelSetAttributedText)(self, _cmd, SCNMaybeTranslateAttributed(text));
    SCNNormalizeLabelFontIfNeeded(self);
}

static void SCNHookLabelAwake(UILabel *self, SEL _cmd) {
    ((void (*)(id, SEL))SCNOriginalLabelAwake)(self, _cmd);
    if (!SCNEnabled || !SCNIsSideStoreProcess()) return;

    NSAttributedString *attr = self.attributedText;
    if (attr.length > 0) {
        NSAttributedString *t = SCNTranslatedAttributed(attr);
        if (![t isEqualToAttributedString:attr]) self.attributedText = t;
    } else {
        NSString *text = self.text;
        if (text.length > 0) {
            NSString *t = SCNTranslate(text);
            if (t != text && ![t isEqualToString:text]) self.text = t;
        }
    }
    SCNNormalizeLabelFontIfNeeded(self);
}

static void SCNHookCellAwake(UITableViewCell *self, SEL _cmd) {
    ((void (*)(id, SEL))SCNOriginalCellAwake)(self, _cmd);
    if (SCNEnabled && SCNIsSideStoreProcess()) {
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
        NSAttributedString *attr = lbl.attributedText;
        if (attr.length > 0) {
            NSAttributedString *t = SCNTranslatedAttributed(attr);
            if (![t isEqualToAttributedString:attr]) lbl.attributedText = t;
        } else {
            NSString *text = lbl.text;
            if (text.length > 0) {
                NSString *t = SCNTranslate(text);
                if (t != text && ![t isEqualToString:text]) lbl.text = t;
            }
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
    ((void (*)(id, SEL, BOOL))SCNOriginalViewWillAppear)(self, _cmd, animated);
    if (!SCNEnabled || !SCNIsSideStoreProcess()) return;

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

    // Sweep the view tree once per controller: every later text change goes
    // through the hooked setters, so repeated appearances stay cheap.
    static char SCNViewTreeSweptKey;
    if (objc_getAssociatedObject(self, &SCNViewTreeSweptKey) != nil) return;
    if (!self.isViewLoaded) return;
    objc_setAssociatedObject(self, &SCNViewTreeSweptKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SCNLocalizeViewTree(self.view);
}

#pragma mark - LiveContainer Classic Mode Support

/// Absolute path of this dylib as loaded by the process. LiveContainer's
/// main.c feeds every line of Library/preloadLibraries.txt straight to
/// dlopen(), so entries must be absolute paths.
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

/// HOME captured when this image is loaded. main.c looks for
/// $HOME/Library/preloadLibraries.txt before LiveContainerMain runs and
/// removes it afterwards; later LiveContainer rewrites HOME/LC_HOME_PATH to
/// the guest container, so the original value must be kept for re-arming.
static NSString *SCNLaunchHomePath(void) {
    if (SCNLaunchHome == nil) {
        const char *home = getenv("HOME");
        SCNLaunchHome = (home != NULL && home[0] != '\0') ? @(home) : (NSHomeDirectory() ?: @"");
    }
    return SCNLaunchHome;
}

/// Adds this dylib's absolute path to `<home>/Library/preloadLibraries.txt`
/// unless it is already listed. Only the built-in SideStore context uses it.
static void SCNWritePreloadEntry(NSString *home) {
    NSString *selfPath = SCNSelfImagePath();
    if (selfPath.length == 0 || home.length == 0) return;

    NSString *libDir = [home stringByAppendingPathComponent:@"Library"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:libDir]) {
        [fm createDirectoryAtPath:libDir withIntermediateDirectories:YES attributes:nil error:nil];
    }

    NSString *preloadFile = [libDir stringByAppendingPathComponent:@"preloadLibraries.txt"];
    NSString *existing = [NSString stringWithContentsOfFile:preloadFile encoding:NSUTF8StringEncoding error:nil] ?: @"";
    for (NSString *line in [existing componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if ([line isEqualToString:selfPath]) return;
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

/// Background serial queue for preloadLibraries.txt bookkeeping, so neither
/// the host launch nor the guest launch blocks its main thread on disk I/O.
static dispatch_queue_t SCNPreloadQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_queue_attr_t attr =
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        queue = dispatch_queue_create("com.sidestorecn.preload", attr);
    });
    return queue;
}

/// Re-arms the preload entry once main.c has finished and removed the file.
/// When this dylib is started from preloadLibraries.txt its constructor runs
/// inside main.c's dlopen loop, so a synchronous write would be deleted right
/// after; hopping through the main queue lets main.c finish first, then the
/// read/write runs on SCNPreloadQueue. This keeps the module queued for every
/// subsequent launch (host or built-in SideStore), so the first entry into the
/// built-in SideStore is localized instead of needing a second entry.
static void SCNSchedulePreloadRearm(void) {
    if (!SCNBuiltinSideStoreContext) return;
    NSString *launchHome = SCNLaunchHomePath();
    dispatch_async(dispatch_get_main_queue(), ^{
        dispatch_async(SCNPreloadQueue(), ^{
            if (SCNEnabled) SCNWritePreloadEntry(launchHome);
        });
    });
}

/// LiveContainer's classic launch path restarts itself; make sure the preload
/// entry exists right before that happens (covers first launch and any
/// external removal of the file). When the entry is already present this is a
/// single small read that returns without writing.
static BOOL SCNHookClassicLaunch(id self, SEL _cmd, NSUInteger classicMode) {
    if (SCNBuiltinSideStoreContext) SCNWritePreloadEntry(SCNLaunchHomePath());
    if (SCNOriginalClassicLaunch != NULL) {
        return ((BOOL (*)(id, SEL, NSUInteger))SCNOriginalClassicLaunch)(self, _cmd, classicMode);
    }
    return YES;
}

#pragma mark - Constructor

__attribute__((constructor))
static void SCNBootstrap(void) {
    // Capture the launch HOME before LiveContainer rewrites it for a guest.
    SCNLaunchHomePath();
    SCNBuiltinSideStoreContext = SCNDetectBuiltinSideStore();
    if (getenv("LC_HOME_PATH") == NULL && getenv("LC_TWEAKS_FOLDER_ROOT") == NULL &&
        SCNBuiltinSideStoreContext) {
        SCNPreloadedBeforeLC = YES;
    }
    if (SCNComputeSideStoreProcess()) SCNGuestActive = YES;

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

    // Everything that touches disk or parses JSON is deferred: the constructor
    // only captures state, installs hooks and kicks off background work.
    // SCNSchedulePreloadRearm keeps the preload entry alive across launches (it
    // seeds the host and re-arms after main.c consumed/deleted the file).
    SCNSchedulePreloadRearm();
    if (SCNGuestActive || SCNBuiltinSideStoreContext) {
        dispatch_async(SCNPreloadQueue(), ^{
            SCNInitializeDictionary();
        });
    }

    NSLog(@"[SideStoreCN] Hooks armed (build=%s); preloaded=%d builtinSideStore=%d",
          SCNBuildTag, SCNPreloadedBeforeLC, SCNBuiltinSideStoreContext);
}

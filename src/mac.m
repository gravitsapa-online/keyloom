#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#include <stdatomic.h>
#import "field.h"
#ifdef KEYLOOM_SPARKLE
#import <Sparkle/Sparkle.h>
#endif

extern int suggest(const char *, bool, char *, size_t);
static id monitor;
static _Atomic NSUInteger generation;
static dispatch_queue_t edits;
static pid_t chromiumPID;
static NSString *layoutError;
static NSDictionary<NSNumber *, id> *availableLayouts;
static const int64_t ownEvent = 0x4b65796c6f6f6d;

@interface Correction : NSObject
@property NSUInteger ticket;
@property NSTimeInterval deadline;
@property pid_t pid;
@property pid_t chromium;
@property FieldPlan plan;
@property(strong) id field;
@property(copy) NSString *source;
@property(strong) id target;
@property(copy) NSDictionary<NSNumber *, id> *layouts;
@property(copy) NSString *original;
@property(copy) NSString *corrected;
@property CFRange range;
@property(copy) NSString *restoreText;
@property BOOL idleSearch;
@end
@implementation Correction
@end

// Main queue only. Keep one verified edit, never a keystroke history.
static Correction *undoEdit;
static EventHotKeyRef undoKey;
static EventHotKeyID undoID = {'Klym', 1};

static BOOL live(Correction *op) {
    return generation == op.ticket && NSProcessInfo.processInfo.systemUptime < op.deadline &&
        !IsSecureEventInputEnabled() && AXIsProcessTrusted();
}

static id readAttribute(AXUIElementRef e, CFStringRef name, AXError *status) {
    CFTypeRef value = NULL;
    AXError error = AXUIElementCopyAttributeValue(e, name, &value);
    if (status) *status = error;
    if (error) return nil;
    return CFBridgingRelease(value);
}

static id attr(AXUIElementRef e, CFStringRef name) {
    return readAttribute(e, name, NULL);
}

// Optional attributes can be absent, but a timeout must not be interpreted
// as permission to read text from an unknown field.
static BOOL safeField(AXUIElementRef e, NSString *role, NSString **subrole) {
    if (![role isKindOfClass:NSString.class] || [role isEqual:@"AXSecureTextField"]) return NO;
    AXError status;
    *subrole = readAttribute(e, kAXSubroleAttribute, &status);
    if (status && status != kAXErrorAttributeUnsupported && status != kAXErrorNoValue) return NO;
    if ([*subrole isEqual:@"AXSecureTextField"]) return NO;
    id protected = readAttribute(e, CFSTR("AXProtectedContent"), &status);
    if (status && status != kAXErrorAttributeUnsupported && status != kAXErrorNoValue) return NO;
    if (protected && ![protected isEqual:@NO]) return NO;
    return textField(role, *subrole, [attr(e, CFSTR("AXEditable")) boolValue]);
}

// Chromium creates the renderer accessibility tree lazily. Request it when
// the app becomes active, before the first space, rather than walking the UI.
static void prepareEditor(void) {
    ++generation;
    undoEdit = nil;
    chromiumPID = 0;
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (!monitor || !front) return;
    NSString *bundle = front.bundleIdentifier;
    BOOL chrome = [@[@"com.google.Chrome", @"org.chromium.Chromium", @"com.microsoft.edgemac",
                     @"com.brave.Browser", @"com.operasoftware.Opera", @"com.vivaldi.Vivaldi",
                     @"company.thebrowser.Browser", @"ru.yandex.desktop.yandex-browser"] containsObject:bundle] ||
                  [bundle hasPrefix:@"com.google.Chrome."];
    NSURL *framework = [front.bundleURL URLByAppendingPathComponent:@"Contents/Frameworks/Electron Framework.framework"];
    if (!chrome && ![framework checkResourceIsReachableAndReturnError:nil]) return;
    pid_t pid = front.processIdentifier;
    chromiumPID = pid;
    dispatch_async(edits, ^{
        AXUIElementRef app = AXUIElementCreateApplication(pid);
        AXUIElementSetMessagingTimeout(app, 0.08);
        // Chrome observes this request even when AppKit returns kAXErrorNotImplemented.
        // Only a subsequent system-wide focus lookup authorizes an edit.
        CFStringRef attribute = chrome ? CFSTR("AXEnhancedUserInterface") : CFSTR("AXManualAccessibility");
        AXUIElementSetAttributeValue(app, attribute, kCFBooleanTrue);
        CFRelease(app);
    });
}

static NSString *normalized(NSString *text) {
    if (![text isKindOfClass:NSString.class]) return nil;
    // contenteditable may add a placeholder or turn a trailing space into NBSP.
    // Keep UTF-16 offsets identical to AX's offsets.
    for (NSString *c in @[@"\u200B", @"\uFEFF", @"\u00A0"]) {
        text = [text stringByReplacingOccurrencesOfString:c withString:@" "];
    }
    return text;
}

static BOOL caret(AXUIElementRef e, CFIndex *pos) {
    id v = attr(e, kAXSelectedTextRangeAttribute);
    CFRange range;
    if (!v || CFGetTypeID((__bridge CFTypeRef)v) != AXValueGetTypeID() ||
        !AXValueGetValue((__bridge AXValueRef)v, kAXValueCFRangeType, &range) || range.length) return NO;
    *pos = range.location;
    return YES;
}

static id rangeValue(CFRange range) {
    return CFBridgingRelease(AXValueCreate(kAXValueCFRangeType, &range));
}

static BOOL writable(AXUIElementRef e, CFStringRef name) {
    Boolean result = false;
    return AXUIElementIsAttributeSettable(e, name, &result) == kAXErrorSuccess && result;
}

static BOOL shortField(AXUIElementRef e) {
    id count = attr(e, kAXNumberOfCharactersAttribute);
    return [count isKindOfClass:NSNumber.class] && [count unsignedIntegerValue] <= 40;
}

static FieldPlan inspectField(Correction *op) {
    AXUIElementRef e = (__bridge AXUIElementRef)op.field;
    id role = attr(e, kAXRoleAttribute);
    NSString *subrole = nil;
    if (!safeField(e, role, &subrole) ||
        [attr(e, CFSTR("AXReadOnly")) boolValue] || [attr(e, kAXEnabledAttribute) isEqual:@NO])
        return (FieldPlan){0};
    CFArrayRef names = NULL;
    AXError error = AXUIElementCopyParameterizedAttributeNames(e, &names);
    NSArray *parameters = CFBridgingRelease(names);
    if (error != kAXErrorSuccess && error != kAXErrorNotImplemented) return (FieldPlan){0};
    BOOL terminal = [role isEqual:@"AXTextArea"] &&
        [[NSRunningApplication runningApplicationWithProcessIdentifier:op.pid].bundleIdentifier isEqual:@"com.apple.Terminal"];
    // Catalyst advertises range replacement on WhatsApp's tokenized search
    // view but ignores it. Use the verified selection path from the outset.
    if ([role isEqual:@"AXStaticText"] && [subrole isEqual:@"AXSearchField"] &&
        [attr(e, kAXIdentifierAttribute) isEqual:@"TokenizedSearchBar_TextView"] &&
        [parameters containsObject:@"AXStringForRange"] && writable(e, kAXSelectedTextRangeAttribute))
        return (FieldPlan){ReadRange, EditUnicode};
    BOOL selection = !terminal && op.pid != op.chromium &&
        ![parameters containsObject:@"AXReplaceRangeWithText"];
    BOOL needsValue = ![parameters containsObject:@"AXStringForRange"] &&
                      ![parameters containsObject:@"AXAttributedStringForRange"];
    return fieldPlan(parameters, needsValue && !terminal && ![role isEqual:@"AXTextArea"] && shortField(e),
                     terminal, op.pid == op.chromium,
                     selection && writable(e, kAXSelectedTextRangeAttribute),
                     selection && writable(e, kAXSelectedTextAttribute));
}

static NSString *readRange(Correction *op, CFRange range) {
    AXUIElementRef e = (__bridge AXUIElementRef)op.field;
    if (op.plan.read == ReadShortValue) {
        if (!shortField(e)) return nil;
        id value = attr(e, kAXValueAttribute);
        if (![value isKindOfClass:NSString.class] || [value length] > 40 ||
            [value length] < (NSUInteger)(range.location + range.length)) return nil;
        return [value substringWithRange:NSMakeRange(range.location, range.length)];
    }
    CFStringRef attribute = op.plan.read == ReadAttributedRange ?
        kAXAttributedStringForRangeParameterizedAttribute : kAXStringForRangeParameterizedAttribute;
    CFTypeRef val = NULL;
    if (AXUIElementCopyParameterizedAttributeValue(e, attribute,
            (__bridge CFTypeRef)rangeValue(range), &val)) return nil;
    id result = CFBridgingRelease(val);
    if ([result isKindOfClass:NSAttributedString.class]) return [result string];
    return [result isKindOfClass:NSString.class] ? result : nil;
}

static NSString *currentLayout(void) {
    id current = CFBridgingRelease(TISCopyCurrentKeyboardInputSource());
    if (!current) return nil;
    return (__bridge NSString *)TISGetInputSourceProperty((__bridge TISInputSourceRef)current,
                                                           kTISPropertyInputSourceID);
}

// TIS enumeration belongs on the main thread, outside the edit deadline.
static void refreshLayouts(void) {
    NSArray *ids = @[@[@"com.apple.keylayout.ABC", @"com.apple.keylayout.US"],
                     @[@"com.apple.keylayout.Russian"], @[@"com.apple.keylayout.Ukrainian", @"com.apple.keylayout.Ukrainian-PC"]];
    NSDictionary *filter = @{(__bridge NSString *)kTISPropertyInputSourceType:
                             (__bridge NSString *)kTISTypeKeyboardLayout};
    NSArray *sources = CFBridgingRelease(TISCreateInputSourceList((__bridge CFDictionaryRef)filter, false));
    NSMutableDictionary *layouts = [NSMutableDictionary dictionary];
    for (id item in sources) {
        TISInputSourceRef src = (__bridge TISInputSourceRef)item;
        NSString *key = (__bridge NSString *)TISGetInputSourceProperty(src, kTISPropertyInputSourceID);
        for (NSUInteger lang = 0; lang < ids.count; lang++) {
            if ([ids[lang] containsObject:key] && !layouts[@(lang)]) layouts[@(lang)] = item;
        }
    }
    availableLayouts = [layouts copy];
    layoutError = nil;
}

// Spotlight and other floating panels can own the keyboard while the app
// underneath still reports its editor as focused.
static id keyboardField(pid_t *pid) {
    id system = CFBridgingRelease(AXUIElementCreateSystemWide());
    AXUIElementRef root = (__bridge AXUIElementRef)system;
    AXUIElementSetMessagingTimeout(root, 0.04);
    id field = attr(root, kAXFocusedUIElementAttribute);
    if (field && AXUIElementGetPid((__bridge AXUIElementRef)field, pid) == kAXErrorSuccess) return field;
    return nil;
}

static BOOL focused(Correction *op) {
    if (!live(op)) return NO;
    pid_t owner = 0;
    id current = keyboardField(&owner);
    return owner == op.pid && [op.field isEqual:current] && live(op);
}

static BOOL sendKey(pid_t pid, CGKeyCode code, NSString *text) {
    UniChar chars[80];
    if (text.length > 80) return NO;
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, code, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, code, false);
    BOOL ready = down && up;
    if (ready) {
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, ownEvent);
        CGEventSetIntegerValueField(up, kCGEventSourceUserData, ownEvent);
        CGEventSetFlags(down, 0);
        CGEventSetFlags(up, 0);
        if (text) {
            [text getCharacters:chars range:NSMakeRange(0, text.length)];
            CGEventKeyboardSetUnicodeString(down, text.length, chars);
            CGEventKeyboardSetUnicodeString(up, text.length, chars);
        }
        CGEventPostToPid(pid, down);
        CGEventPostToPid(pid, up);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return ready;
}

static BOOL matches(Correction *op, CFRange range, NSString *text) {
    AXUIElementRef e = (__bridge AXUIElementRef)op.field;
    CFIndex pos;
    return live(op) && caret(e, &pos) && pos == range.location + range.length &&
        [text isEqual:normalized(readRange(op, range))] && focused(op);
}

// Terminal selects scrollback rather than editable text. Verify the caret
// and remaining input after each deletion before sending another.
static BOOL replaceTerminal(Correction *op, CFRange range, NSString *original, NSString *replacement) {
    AXUIElementRef e = (__bridge AXUIElementRef)op.field;
    while (range.length > 0) {
        if (!matches(op, range, [original substringToIndex:range.length]) ||
            !sendKey(op.pid, kVK_Delete, nil)) return NO;
        range.length--;
        CFIndex now;
        do {
            if (!live(op) || !caret(e, &now)) return NO;
            if (now == range.location + range.length) break;
            if (now != range.location + range.length + 1) return NO;
            [NSThread sleepForTimeInterval:0.002];
        } while (live(op));
    }
    return focused(op) && sendKey(op.pid, 0, replacement);
}

static BOOL ownsSelection(Correction *op, CFRange range, NSString *original) {
    AXUIElementRef e = (__bridge AXUIElementRef)op.field;
    id value = attr(e, kAXSelectedTextRangeAttribute);
    CFRange selected;
    return value && CFGetTypeID((__bridge CFTypeRef)value) == AXValueGetTypeID() &&
        AXValueGetValue((__bridge AXValueRef)value, kAXValueCFRangeType, &selected) &&
        selected.location == range.location && selected.length == range.length &&
        [original isEqual:normalized(attr(e, kAXSelectedTextAttribute))] &&
        focused(op);
}

static void collapseSelection(Correction *op, CFRange range, NSString *original) {
    if (!ownsSelection(op, range, original)) return;
    id end = rangeValue(CFRangeMake(range.location + range.length, 0));
    AXUIElementSetAttributeValue((__bridge AXUIElementRef)op.field, kAXSelectedTextRangeAttribute,
                                 (__bridge CFTypeRef)end);
}

static BOOL replaceRange(Correction *op, CFRange range, NSString *original, NSString *replacement) {
    if (op.plan.edit == EditSkip) return NO;
    if (op.plan.edit == EditTerminal) return replaceTerminal(op, range, original, replacement);
    AXUIElementRef e = (__bridge AXUIElementRef)op.field;
    id selection = rangeValue(range);
    if (op.plan.edit == EditRange) {
        NSDictionary *params = @{@"AXReplacementRange":selection, @"AXReplacementText":replacement,
                                 @"AXReplacementString":replacement};
        if (!matches(op, range, original)) return NO;
        CFTypeRef response = NULL;
        AXError error = AXUIElementCopyParameterizedAttributeValue(e, CFSTR("AXReplaceRangeWithText"),
                                                                    (__bridge CFDictionaryRef)params, &response);
        if (response) CFRelease(response);
        return error == kAXErrorSuccess;
    }
    BOOL direct = op.plan.edit == EditSelectedText;
    if (!matches(op, range, original)) return NO;
    if (AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute, (__bridge CFTypeRef)selection)) return NO;
    if (ownsSelection(op, range, original)) {
        if (direct ? AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute,
                        (__bridge CFTypeRef)replacement) == kAXErrorSuccess : sendKey(op.pid, 0, replacement)) {
            return YES;
        }
    }
    collapseSelection(op, range, original);
    return NO;
}

static BOOL finish(Correction *op, CFRange range, NSString *expected) {
    if (!matches(op, range, expected)) return NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!live(op) || ![op.source isEqual:currentLayout()]) return;
        id previous = op.original ? CFBridgingRelease(TISCopyCurrentKeyboardInputSource()) : nil;
        OSStatus result = TISSelectInputSource((__bridge TISInputSourceRef)op.target);
        layoutError = result == noErr ? nil : @"Could not switch keyboard layout";
        if (previous && undoKey) {
            Correction *undo = [Correction new];
            undo.field = op.field;
            undo.pid = op.pid;
            undo.chromium = op.chromium;
            undo.source = currentLayout();
            undo.target = previous;
            undo.range = range;
            undo.corrected = expected;
            undo.restoreText = op.original;
            undo.deadline = NSProcessInfo.processInfo.systemUptime + 30;
            undoEdit = undo;
            __weak Correction *saved = undo;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if (undoEdit == saved) undoEdit = nil;
            });
        }
    });
    return YES;
}

static void applyEdit(Correction *op, CFRange range, NSString *original, NSString *replacement) {
    if (!replaceRange(op, range, original, replacement)) return;
    // Retry verification only, never the edit.
    if (finish(op, range, replacement) || !live(op)) return;
    int delay = op.plan.edit == EditUnicode ? 85 : 20;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_MSEC), edits, ^{
        if (!focused(op)) return;
        if (op.plan.edit == EditSelectedText || op.plan.edit == EditUnicode)
            collapseSelection(op, range, original);
        finish(op, range, replacement);
    });
}

static OSStatus undoHotKey(__unused EventHandlerCallRef handler, EventRef event, __unused void *context) {
    EventHotKeyID key;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof key, NULL, &key)
        || key.signature != undoID.signature || key.id != undoID.id) return eventNotHandledErr;
    Correction *undo = undoEdit;
    undoEdit = nil;
    undo.ticket = ++generation;
    if (!undo || !live(undo) || ![undo.source isEqual:currentLayout()]) return noErr;
    undo.deadline = NSProcessInfo.processInfo.systemUptime + 0.25;
    dispatch_async(edits, ^{
        if (!focused(undo)) return;
        undo.plan = inspectField(undo);
        applyEdit(undo, undo.range, undo.corrected, undo.restoreText);
    });
    return noErr;
}

static BOOL searchField(AXUIElementRef e) {
    if ([attr(e, kAXSubroleAttribute) isEqual:@"AXSearchField"]) return YES;
    id role = attr(e, kAXRoleAttribute);
    if ([role isEqual:@"AXSearchField"]) return YES;
    if ([role isEqual:@"AXComboBox"]) {
        id parent = attr(e, kAXParentAttribute);
        id wrapper = parent ? attr((__bridge AXUIElementRef)parent, kAXParentAttribute) : nil;
        id classes = wrapper ? attr((__bridge AXUIElementRef)wrapper, CFSTR("AXDOMClassList")) : nil;
        return [classes isKindOfClass:NSArray.class] && [classes containsObject:@"c-search__input_box__texty_wrapper"];
    }
    if (![role isEqual:@"AXTextField"]) return NO;
    // Qt may expose only the accessible label, without a search subrole.
    id label = attr(e, kAXDescriptionAttribute);
    return [label isKindOfClass:NSString.class] &&
        [@[@"search", @"поиск", @"пошук"] containsObject:
            [[label lowercaseString] stringByTrimmingCharactersInSet:
                [NSCharacterSet characterSetWithCharactersInString:@" .…"]]];
}

static void correct(Correction *op, BOOL retry) {
    if (!live(op)) return;
    AXUIElementRef e = (__bridge AXUIElementRef)op.field;
    op.plan = inspectField(op);
    if (op.plan.edit == EditSkip || !focused(op)) return;
    CFIndex pos;
    if (!caret(e, &pos) || pos < 1 || !live(op)) return;
    CFRange r = CFRangeMake(MAX(0, pos - 40), MIN(40, pos));
    NSString *sample = normalized(readRange(op, r));
    if (sample.length != (NSUInteger)r.length) return;
    if (op.idleSearch) {
        NSNumber *count = attr(e, kAXNumberOfCharactersAttribute);
        if (!searchField(e) || ![count isKindOfClass:NSNumber.class] || count.integerValue != pos ||
            [sample hasSuffix:@" "]) return;
        sample = [sample stringByAppendingString:@" "]; // engine delimiter only
    } else if (![sample hasSuffix:@" "]) {
        // A web renderer can publish the caret before the space reaches AX.
        // Retry only that read, never a write, and only for the same operation.
        if (!retry && live(op)) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_MSEC), edits, ^{
                correct(op, YES);
            });
        }
        return;
    }
    NSString *word = [[[sample substringToIndex:sample.length - 1]
        componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lastObject];
    char out[256];
    if (op.idleSearch && (word.length < 4 ||
        [word rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet.invertedSet].location != NSNotFound)) return;
    if (!word.length || !sample.UTF8String ||
        strlen(sample.UTF8String) != [sample lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) return;
    bool terminal = op.plan.edit == EditTerminal;
    int lang = suggest(sample.UTF8String, terminal, out, sizeof out);
    if (lang < 0 || !live(op) || (op.idleSearch && !out[0])) return;
    op.target = op.layouts[@(lang)];
    if (!op.target) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (live(op)) layoutError = @"Keyboard layout not installed";
        });
        return;
    }
    __block BOOL sameLayout = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{ sameLayout = [op.source isEqual:currentLayout()]; });
    if (!sameLayout || !live(op)) return;
    if (!out[0]) {
        if ((lang == 2 && [op.source isEqual:@"com.apple.keylayout.Russian"]) ||
            (lang == 1 && [op.source hasPrefix:@"com.apple.keylayout.Ukrainian"])) finish(op, r, sample);
        return;
    }

    NSString *suffix = op.idleSearch ? @"" : @" ";
    NSString *replacement = [[NSString stringWithUTF8String:out] stringByAppendingString:suffix];
    if (replacement.length != word.length + suffix.length) return;
    CFRange range = CFRangeMake(pos - replacement.length, replacement.length);
    op.original = [word stringByAppendingString:suffix];
    applyEdit(op, range, op.original, replacement);
}

static void startMonitor(void) {
    NSEventMask mask = NSEventMaskKeyDown | NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
    monitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(NSEvent *ev) {
        if (ev.CGEvent && CGEventGetIntegerValueField(ev.CGEvent, kCGEventSourceUserData) == ownEvent) return;
        NSUInteger ticket = ++generation;
        undoEdit = nil;
        if (ev.type != NSEventTypeKeyDown || ev.isARepeat ||
            ev.modifierFlags & (NSEventModifierFlagOption | NSEventModifierFlagCommand | NSEventModifierFlagControl) ||
            IsSecureEventInputEnabled() || !AXIsProcessTrusted()) return;
        Correction *op = [Correction new];
        op.idleSearch = ev.keyCode != kVK_Space;
        if (op.idleSearch && ![ev.charactersIgnoringModifiers rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].length) return;
        op.ticket = ticket;
        op.deadline = NSProcessInfo.processInfo.systemUptime + (op.idleSearch ? 0.85 : 0.25);
        op.source = currentLayout();
        op.layouts = availableLayouts;
        op.chromium = chromiumPID;
        // Bind to the field before waiting. A programmatic focus change
        // during the pause need not produce a mouse or keyboard event.
        dispatch_async(edits, ^{
            if (!live(op)) return;
            pid_t pid = 0;
            op.field = keyboardField(&pid);
            if (!op.field || pid <= 0 || !live(op)) return;
            op.pid = pid;
            AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)op.field, 0.04);
            if (!op.idleSearch) correct(op, NO);
            else {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 550 * NSEC_PER_MSEC), edits, ^{
                    if (focused(op) && searchField((__bridge AXUIElementRef)op.field)) correct(op, NO);
                });
            }
        });
    }];
    prepareEditor();
    if (monitor) RegisterEventHotKey(kVK_ANSI_Z, controlKey | optionKey, undoID,
                                     GetApplicationEventTarget(), 0, &undoKey);
}

@interface KeyloomMenu : NSObject <NSMenuDelegate>
@property(strong) NSStatusItem *item;
#ifdef KEYLOOM_SPARKLE
@property(strong) SPUStandardUpdaterController *updates;
@property BOOL updateAvailable;
#endif
@end

#ifdef KEYLOOM_SPARKLE
@interface KeyloomMenu () <SPUStandardUserDriverDelegate>
@end
#endif

@implementation KeyloomMenu
#ifdef KEYLOOM_SPARKLE
- (BOOL)supportsGentleScheduledUpdateReminders { return YES; }
- (BOOL)standardUserDriverShouldHandleShowingScheduledUpdate:(SUAppcastItem *)update
                                       andInImmediateFocus:(BOOL)immediateFocus {
    if (!immediateFocus) {
        self.updateAvailable = YES;
        self.item.length = NSVariableStatusItemLength;
        self.item.button.imagePosition = NSImageLeft;
        self.item.button.title = @"•";
    }
    return immediateFocus;
}
- (void)standardUserDriverWillFinishUpdateSession {
    self.updateAvailable = NO;
    self.item.button.title = @"";
    self.item.button.imagePosition = NSImageOnly;
    self.item.length = NSSquareStatusItemLength;
}
- (void)toggleChecks:(id)sender {
    SPUUpdater *updater = self.updates.updater;
    updater.automaticallyChecksForUpdates = !updater.automaticallyChecksForUpdates;
}
#endif
- (void)refresh {
    BOOL trusted = AXIsProcessTrusted();
    if (IsSecureEventInputEnabled()) undoEdit = nil;
    BOOL paused = [NSUserDefaults.standardUserDefaults boolForKey:@"paused"];
    if ((paused || !trusted) && monitor) {
        ++generation;
        [NSEvent removeMonitor:monitor];
        undoEdit = nil;
        if (undoKey) UnregisterEventHotKey(undoKey);
        undoKey = NULL;
        monitor = nil;
    }
    if (trusted && !paused && !monitor) startMonitor();
    NSString *status = !trusted ? @"Accessibility access required" : paused ? @"Paused" :
        !monitor ? @"Could not start" : IsSecureEventInputEnabled() ? @"Secure Input active" :
        @"Auto-correction on";
    NSString *name = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"] ?: @"Keyloom";
    self.item.button.toolTip = [NSString stringWithFormat:@"%@ — %@", name, status];
    self.item.button.appearsDisabled = !monitor;
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [self refresh];
    [menu removeAllItems];
    [menu addItemWithTitle:self.item.button.toolTip action:NULL keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    if (AXIsProcessTrusted()) {
        [menu addItemWithTitle:monitor ? @"Pause Auto-Correction" : @"Enable Auto-Correction"
                        action:@selector(toggle:) keyEquivalent:@""].target = self;
        if (layoutError) [menu addItemWithTitle:layoutError action:NULL keyEquivalent:@""];
    } else {
        [menu addItemWithTitle:@"Open Accessibility Settings…" action:@selector(permissions:) keyEquivalent:@""].target = self;
        [menu addItemWithTitle:@"Show App in Finder" action:@selector(reveal:) keyEquivalent:@""].target = self;
        [menu addItemWithTitle:@"Restart Keyloom" action:@selector(restart:) keyEquivalent:@""].target = self;
    }
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Undo Last Correction    ⌃⌥Z" action:NULL keyEquivalent:@""];
    if (monitor && !undoKey) [menu addItemWithTitle:@"Shortcut unavailable" action:NULL keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
#ifdef KEYLOOM_SPARKLE
    NSString *title = self.updateAvailable ? @"Update Available…" : @"Check for Updates…";
    [menu addItemWithTitle:title action:@selector(checkForUpdates:) keyEquivalent:@""].target = self.updates;
    NSMenuItem *checks = [menu addItemWithTitle:@"Automatically Check for Updates"
                                        action:@selector(toggleChecks:) keyEquivalent:@""];
    checks.target = self;
    checks.state = self.updates.updater.automaticallyChecksForUpdates ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:NSMenuItem.separatorItem];
#endif
    [menu addItemWithTitle:@"Quit Keyloom" action:@selector(terminate:) keyEquivalent:@"q"].target = NSApp;
}
- (void)reveal:(id)sender {
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[NSBundle.mainBundle.bundleURL]];
}
- (void)restart:(id)sender {
    NSWorkspaceOpenConfiguration *config = NSWorkspaceOpenConfiguration.configuration;
    config.createsNewApplicationInstance = YES;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:NSBundle.mainBundle.bundleURL configuration:config
        completionHandler:^(NSRunningApplication *app, NSError *error) {
            if (app && !error) [NSApp terminate:nil];
        }];
}
- (void)toggle:(id)sender {
    [NSUserDefaults.standardUserDefaults setBool:monitor != nil forKey:@"paused"];
    [self refresh];
}
- (void)permissions:(id)sender {
    NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES};
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
        @"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}
@end

void run_menu(void) {
    @autoreleasepool {
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyAccessory];
        edits = dispatch_queue_create("keyloom.accessibility", DISPATCH_QUEUE_SERIAL);
        refreshLayouts();
        EventTypeSpec hotKeyEvent = {kEventClassKeyboard, kEventHotKeyPressed};
        InstallApplicationEventHandler(undoHotKey, 1, &hotKeyEvent, NULL, NULL);
        [NSDistributedNotificationCenter.defaultCenter addObserverForName:(__bridge NSString *)kTISNotifyEnabledKeyboardInputSourcesChanged
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                ++generation;
                undoEdit = nil;
                refreshLayouts();
            }];
        [NSDistributedNotificationCenter.defaultCenter addObserverForName:(__bridge NSString *)kTISNotifySelectedKeyboardInputSourceChanged
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                ++generation;
            }];
        KeyloomMenu *controller = [KeyloomMenu new];
        controller.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
        NSImage *icon = [NSImage imageNamed:@"menu"].copy;
        icon.size = NSMakeSize(16, 14.4);
        controller.item.button.image = icon;
        NSMenu *menu = [NSMenu new];
        menu.delegate = controller;
        controller.item.menu = menu;
#ifdef KEYLOOM_SPARKLE
        controller.updates = [[SPUStandardUpdaterController alloc] initWithUpdaterDelegate:nil
                                                                        userDriverDelegate:controller];
#endif
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidActivateApplicationNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                if (monitor) prepareEditor();
            }];
        [controller refresh];
        [NSTimer scheduledTimerWithTimeInterval:3 repeats:YES block:^(__unused NSTimer *timer) {
            [controller refresh];
        }];
        [NSApp run];
    }
}

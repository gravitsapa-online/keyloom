// Exercise the real edit and verification paths with an in-memory AX field.
// No permissions, user input, or live keyboard layouts are involved.
#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#include <assert.h>

static id focus;
static NSString *contents, *source;
static BOOL secure, ignoreEdit;
static AXError editError;
static AXError protectionError = kAXErrorAttributeUnsupported;
static NSString *mockSubrole;
static int writes, selections, switches, valueReads;
static OSStatus switchResult;

static AXError attribute(AXUIElementRef e, CFStringRef name, CFTypeRef *out) {
    if (CFEqual(name, CFSTR("AXProtectedContent"))) {
        if (protectionError) return protectionError;
        *out = CFBridgingRetain(@YES);
    } else if (CFEqual(name, kAXSubroleAttribute) && mockSubrole) {
        *out = CFBridgingRetain(mockSubrole);
    } else if (CFEqual(name, kAXFocusedUIElementAttribute)) {
        if (!focus) return kAXErrorCannotComplete;
        *out = CFBridgingRetain(focus);
    } else if (CFEqual(name, kAXSelectedTextRangeAttribute)) {
        CFRange cursor = CFRangeMake(contents.length, 0);
        *out = AXValueCreate(kAXValueCFRangeType, &cursor);
    } else if (CFEqual(name, kAXNumberOfCharactersAttribute)) {
        *out = CFBridgingRetain(@(contents.length));
    } else if (CFEqual(name, kAXValueAttribute)) {
        valueReads++;
        *out = CFBridgingRetain(contents);
    } else return kAXErrorAttributeUnsupported;
    return kAXErrorSuccess;
}

static AXError parameter(AXUIElementRef e, CFStringRef name, CFTypeRef arg, CFTypeRef *out) {
    if (CFEqual(name, kAXAttributedStringForRangeParameterizedAttribute)) {
        *out = CFBridgingRetain([[NSAttributedString alloc] initWithString:contents]);
        return kAXErrorSuccess;
    }
    if (CFEqual(name, kAXStringForRangeParameterizedAttribute)) {
        *out = CFBridgingRetain(contents);
        return kAXErrorSuccess;
    }
    assert(CFEqual(name, CFSTR("AXReplaceRangeWithText")));
    NSDictionary *params = (__bridge NSDictionary *)arg;
    CFRange range;
    assert(AXValueGetValue((__bridge AXValueRef)params[@"AXReplacementRange"], kAXValueCFRangeType, &range));
    assert(range.location == 0 && range.length == contents.length);
    writes++;
    if (!editError && !ignoreEdit) contents = params[@"AXReplacementText"];
    return editError;
}

#define AXUIElementCopyAttributeValue attribute
#define AXUIElementCopyParameterizedAttributeValue parameter
#define AXUIElementSetAttributeValue(e, name, value) ((void)(e), (void)(name), (void)(value), ++selections, kAXErrorFailure)
#define AXUIElementGetPid(e,p) (*(p) = 42, kAXErrorSuccess)
#define CGEventPostToPid(...) abort()
#define IsSecureEventInputEnabled() secure
#define AXIsProcessTrusted() true
#define TISCopyCurrentKeyboardInputSource() ((TISInputSourceRef)CFBridgingRetain(source))
#define TISGetInputSourceProperty(s,k) ((void *)(s))
#define TISSelectInputSource(s) (++switches, switchResult)
#import "../src/mac.m"

int suggest(const char *s, bool terminal, char *out, size_t n) { abort(); }

static void drainMainQueue(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ CFRunLoopStop(CFRunLoopGetMain()); });
    CFRunLoopRun();
}

int main(void) {
    @autoreleasepool {
        NSString *subrole = nil;
        assert(safeField(NULL, @"AXTextField", &subrole));
        mockSubrole = @"AXSecureTextField";
        assert(!safeField(NULL, @"AXTextField", &subrole));
        mockSubrole = nil;
        protectionError = kAXErrorCannotComplete;
        assert(!safeField(NULL, @"AXTextField", &subrole));
        protectionError = kAXErrorSuccess;
        assert(!safeField(NULL, @"AXTextArea", &subrole));
        protectionError = kAXErrorAttributeUnsupported;
        assert(!textField(@"AXStaticText", nil, NO));
        assert(textField(@"AXGroup", @"AXSearchField", NO));
        NSArray *plain = @[@"AXStringForRange"];
        assert(fieldPlan(plain, NO, NO, YES, YES, YES).edit == EditSkip);
        assert(fieldPlan(plain, NO, NO, NO, YES, YES).edit == EditSelectedText);
        assert(fieldPlan(plain, NO, NO, NO, YES, NO).edit == EditUnicode);
        assert(fieldPlan(plain, NO, YES, NO, YES, NO).edit == EditTerminal);
        assert(fieldPlan(@[], NO, NO, NO, YES, YES).edit == EditSkip);
        assert(fieldPlan(@[], YES, NO, NO, YES, YES).read == ReadShortValue);
        assert(fieldPlan(@[@"AXAttributedStringForRange"], NO, NO, NO, YES, YES).read == ReadAttributedRange);
        Correction *op = [Correction new];
        op.ticket = ++generation;
        op.deadline = NSProcessInfo.processInfo.systemUptime + 5;
        op.pid = op.chromium = 42;
        op.field = focus = [NSObject new];
        op.source = source = @"ABC";
        NSString *original = @"ghbdtn ", *expected = @"привет ";
        CFRange range = CFRangeMake(0, original.length);
        op.plan = fieldPlan(@[], YES, NO, NO, YES, YES);
        contents = @"prefix ghbdtn ";
        assert([readRange(op, CFRangeMake(7, 7)) isEqual:original]);
        contents = [@"x" stringByPaddingToLength:41 withString:@"x" startingAtIndex:0];
        assert(!readRange(op, range) && valueReads == 1);
        contents = original;
        op.plan = fieldPlan(@[@"AXAttributedStringForRange"], NO, NO, NO, YES, YES);
        assert(matches(op, range, original));
        op.plan = fieldPlan(@[@"AXStringForRange", @"AXReplaceRangeWithText"], NO, NO, YES, YES, YES);
        assert(op.plan.edit == EditRange);
        assert(matches(op, range, original));
        focus = nil;
        assert(!focused(op));
        focus = [NSObject new]; // different field, same PID
        assert(!focused(op));
        assert(!replaceRange(op, range, original, expected) && !writes);
        focus = op.field;
        // The user edited the word but the caret offset stayed the same.
        contents = @"другое ";
        assert(!replaceRange(op, range, original, expected) && !writes);
        contents = original;
        secure = YES;
        assert(!matches(op, range, original));
        assert(!replaceRange(op, range, original, expected) && !writes);
        secure = NO;
        editError = kAXErrorParameterizedAttributeUnsupported;
        assert(!replaceRange(op, range, original, expected));
        assert(writes == 1 && selections == 0);
        editError = kAXErrorSuccess;
        ignoreEdit = YES;
        assert(replaceRange(op, range, original, expected));
        finish(op, range, expected);
        drainMainQueue();
        assert(!switches);
        ignoreEdit = NO;
        assert(replaceRange(op, range, original, expected));
        assert([contents isEqual:expected] && !selections);
        finish(op, range, expected);
        ++generation; // another key or pause before layout commit
        drainMainQueue();
        assert(!switches);
        op.ticket = generation;
        finish(op, range, expected);
        source = @"US";
        drainMainQueue();
        assert(!switches);
        source = op.source;
        switchResult = paramErr;
        finish(op, range, expected);
        drainMainQueue();
        assert(switches == 1 && layoutError);
        switchResult = noErr;
        finish(op, range, expected);
        drainMainQueue();
        assert(switches == 2 && !layoutError);
        undoKey = (EventHotKeyRef)1;
        op.original = original;
        assert(finish(op, range, expected));
        drainMainQueue();
        Correction *undo = undoEdit;
        assert(undo && [undo.restoreText isEqual:original] && [undo.corrected isEqual:expected]);
        assert([undo.target isEqual:source] && !undo.original);
        undo.ticket = generation;
        undo.plan = op.plan;
        undoEdit = nil;
        contents = @"другое ";
        assert(!replaceRange(undo, undo.range, undo.corrected, undo.restoreText));
        contents = expected;
        applyEdit(undo, undo.range, undo.corrected, undo.restoreText);
        drainMainQueue();
        assert([contents isEqual:original] && switches == 4 && !undoEdit);
        op.deadline = 0;
        assert(!focused(op));
        puts("Native correction checks passed");
    }
}

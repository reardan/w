// NSAccessibility adapter for custom-rendered W controls. Build with ARC.
#import <AppKit/AppKit.h>
#include <stdint.h>
#include <string.h>

@class WAccessBridge;
@interface WAccessNode : NSAccessibilityElement
@property(nonatomic, weak) WAccessBridge *bridge;
@property(nonatomic) NSInteger nodeID;
@property(nonatomic) NSInteger states;
@property(nonatomic) NSInteger actions;
@property(nonatomic) NSInteger roleCode;
@property(nonatomic) NSInteger heading;
@property(nonatomic) NSRect logicalFrame;
@property(nonatomic, copy) NSString *nodeValue;
@property(nonatomic) BOOL focused;
@property(nonatomic) NSInteger live;
// Caret and selection as the snapshot has them: characters (code points)
// of nodeValue, -1 for none. codePoints is nodeValue's character count.
@property(nonatomic) NSInteger caret;
@property(nonatomic) NSInteger selectionStart;
@property(nonatomic) NSInteger selectionEnd;
@property(nonatomic) NSInteger codePoints;
// One float[4] (x, y, width, height) per character, or nil.
@property(nonatomic, strong) NSData *boxes;
@end

@interface WAccessBridge : NSObject
@property(nonatomic, strong) NSView *view;
@property(nonatomic, strong) NSArray *savedChildren;
@property(nonatomic) BOOL savedElement;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, WAccessNode *> *nodes;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, WAccessNode *> *staging;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *events;
@property(nonatomic, strong) WAccessNode *root;
@property(nonatomic, strong) WAccessNode *stagingRoot;
@property(nonatomic) NSInteger maxBytes;
@property(nonatomic) NSInteger focusedID;
@property(nonatomic) BOOL building;
@property(nonatomic) BOOL failed;
@end
@implementation WAccessBridge
@end

static BOOL enqueue(WAccessNode *node, NSInteger action, NSString *value) {
    WAccessBridge *bridge = node.bridge;
    if (!bridge || (node.states & (1 | 32)) || !(node.actions & action)) return NO;
    if (action == 4 && (node.states & 16)) return NO;
    if (bridge.events.count >= 64) return NO;
    NSData *bytes = [(value ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    if (!bytes || bytes.length > (NSUInteger)bridge.maxBytes) return NO;
    [bridge.events addObject:@{@"id": @(node.nodeID), @"action": @(action), @"data": bytes}];
    return YES;
}

// Offsets: snapshots count code points, AppKit counts UTF-16 units. They
// only differ in text with characters outside the BMP.
static NSUInteger utf16Offset(NSString *s, NSInteger codePoints, NSInteger k) {
    if (k <= 0) return 0;
    if (k >= codePoints) return s.length;
    if ((NSUInteger)codePoints == s.length) return (NSUInteger)k;
    NSUInteger at = 0;
    while (k > 0 && at < s.length) {
        BOOL pair = CFStringIsSurrogateHighCharacter([s characterAtIndex:at]) && at + 1 < s.length;
        at += pair ? 2 : 1;
        k--;
    }
    return at;
}
static NSInteger codePointOffset(NSString *s, NSInteger codePoints, NSUInteger at) {
    if (at >= s.length) return codePoints;
    if ((NSUInteger)codePoints == s.length) return (NSInteger)at;
    NSInteger k = 0;
    for (NSUInteger i = 0; i < at; ++i)
        if (!CFStringIsSurrogateLowCharacter([s characterAtIndex:i])) k++;
    return k;
}
static BOOL isText(WAccessNode *n) { return n.roleCode == 8; }
static BOOL validRange(NSString *s, NSRange r) { return r.location <= s.length && r.length <= s.length - r.location; }

@implementation WAccessNode
- (NSString *)text { return self.nodeValue ?: @""; }
// Take over a staged node's state: the object a client holds (VoiceOver's
// cursor, a focused text area) keeps standing for the same application ID.
- (void)adopt:(WAccessNode *)n {
    self.states = n.states;
    self.actions = n.actions;
    self.heading = n.heading;
    self.logicalFrame = n.logicalFrame;
    self.nodeValue = n.nodeValue;
    self.codePoints = n.codePoints;
    self.live = n.live;
    self.caret = n.caret;
    self.selectionStart = n.selectionStart;
    self.selectionEnd = n.selectionEnd;
    self.boxes = n.boxes;
    self.accessibilityRole = n.accessibilityRole;
    self.accessibilityLabel = n.accessibilityLabel;
    self.accessibilityHelp = n.accessibilityHelp;
}
- (NSRange)selection {
    NSString *s = [self text];
    NSInteger from = self.selectionStart, to = self.selectionEnd;
    if (from < 0 || to < from) from = to = MAX((NSInteger)0, self.caret);
    NSUInteger start = utf16Offset(s, self.codePoints, from);
    return NSMakeRange(start, utf16Offset(s, self.codePoints, to) - start);
}
- (NSInteger)accessibilityNumberOfCharacters { return (NSInteger)[self text].length; }
- (NSRange)accessibilitySelectedTextRange { return [self selection]; }
- (NSString *)accessibilitySelectedText { return [[self text] substringWithRange:[self selection]]; }
- (NSArray<NSValue *> *)accessibilitySelectedTextRanges { return @[[NSValue valueWithRange:[self selection]]]; }
- (void)setAccessibilitySelectedTextRange:(NSRange)range {
    NSString *s = [self text];
    if (!validRange(s, range)) return;
    NSInteger from = codePointOffset(s, self.codePoints, range.location);
    NSInteger to = codePointOffset(s, self.codePoints, NSMaxRange(range));
    enqueue(self, 16, [NSString stringWithFormat:@"%ld %ld", (long)from, (long)to]);
}
- (NSString *)accessibilityStringForRange:(NSRange)range {
    NSString *s = [self text];
    return validRange(s, range) ? [s substringWithRange:range] : nil;
}
- (NSAttributedString *)accessibilityAttributedStringForRange:(NSRange)range {
    NSString *part = [self accessibilityStringForRange:range];
    return part ? [[NSAttributedString alloc] initWithString:part] : nil;
}
// Lines are separated by \n; a wrapped line counts as one.
- (NSInteger)accessibilityLineForIndex:(NSInteger)index {
    NSString *s = [self text];
    NSUInteger end = MIN((NSUInteger)MAX((NSInteger)0, index), s.length);
    NSInteger line = 0;
    NSRange rest = NSMakeRange(0, end);
    while (rest.length) {
        NSRange hit = [s rangeOfString:@"\n" options:NSLiteralSearch range:rest];
        if (hit.location == NSNotFound) break;
        line++;
        rest = NSMakeRange(NSMaxRange(hit), end - NSMaxRange(hit));
    }
    return line;
}
- (NSRange)accessibilityRangeForLine:(NSInteger)line {
    NSString *s = [self text];
    NSUInteger at = 0;
    if (line < 0) return NSMakeRange(NSNotFound, 0);
    for (;;) {
        NSRange hit = [s rangeOfString:@"\n" options:NSLiteralSearch range:NSMakeRange(at, s.length - at)];
        NSUInteger end = hit.location == NSNotFound ? s.length : NSMaxRange(hit);
        if (line == 0) return NSMakeRange(at, end - at);
        if (hit.location == NSNotFound) return NSMakeRange(NSNotFound, 0);
        line--;
        at = end;
    }
}
- (NSInteger)accessibilityInsertionPointLineNumber {
    return [self accessibilityLineForIndex:(NSInteger)utf16Offset([self text], self.codePoints, self.caret)];
}
- (NSRange)accessibilityRangeForIndex:(NSInteger)index {
    NSString *s = [self text];
    if (index < 0 || (NSUInteger)index >= s.length) return NSMakeRange(NSNotFound, 0);
    return [s rangeOfComposedCharacterSequenceAtIndex:(NSUInteger)index];
}
- (NSRange)accessibilityStyleRangeForIndex:(NSInteger)index {
    (void)index;
    return NSMakeRange(0, [self text].length);
}
- (NSRect)box:(NSInteger)k {
    const float *f = (const float *)self.boxes.bytes + k * 4;
    return NSMakeRect(f[0], f[1], f[2], f[3]);
}
- (NSRect)screenRect:(NSRect)r {
    NSView *view = self.bridge.view;
    if (!view) return NSZeroRect;
    if (!view.isFlipped) r.origin.y = NSHeight(view.bounds) - NSMaxY(r);
    return NSAccessibilityFrameInView(view, r);
}
// The box around a valid range, in view coordinates: the whole element's
// without glyph geometry.
- (NSRect)logicalFrameForRange:(NSRange)range {
    NSString *s = [self text];
    NSInteger count = self.codePoints;
    if (!self.boxes || !count) return self.logicalFrame;
    NSInteger from = codePointOffset(s, count, range.location);
    NSInteger to = codePointOffset(s, count, NSMaxRange(range));
    NSRect r = [self box:MIN(from, count - 1)];
    if (from == to) {
        if (from == count) r.origin.x = NSMaxX(r);
        r.size.width = 0;
    }
    for (NSInteger k = from + 1; k < to; ++k) r = NSUnionRect(r, [self box:k]);
    return r;
}
- (NSRect)accessibilityFrameForRange:(NSRange)range {
    if (!validRange([self text], range)) return NSZeroRect;
    return [self screenRect:[self logicalFrameForRange:range]];
}
- (NSRange)accessibilityRangeForPosition:(NSPoint)point {
    NSString *s = [self text];
    if (!self.boxes) return NSMakeRange(NSNotFound, 0);
    for (NSInteger k = 0; k < self.codePoints; ++k)
        if (NSPointInRect(point, [self screenRect:[self box:k]]))
            return [self accessibilityRangeForIndex:(NSInteger)utf16Offset(s, self.codePoints, k)];
    return NSMakeRange(NSNotFound, 0);
}
// The characters whose glyphs show inside the element's frame.
- (NSRange)accessibilityVisibleCharacterRange {
    NSString *s = [self text];
    if (!self.boxes) return NSMakeRange(0, s.length);
    NSInteger first = -1, last = -1;
    for (NSInteger k = 0; k < self.codePoints; ++k)
        if (NSIntersectsRect([self box:k], self.logicalFrame)) {
            if (first < 0) first = k;
            last = k;
        }
    if (first < 0) return NSMakeRange(0, 0);
    NSUInteger start = utf16Offset(s, self.codePoints, first);
    return NSMakeRange(start, utf16Offset(s, self.codePoints, last + 1) - start);
}
- (BOOL)isAccessibilityElement { return self.bridge != nil && !(self.states & 32); }
- (BOOL)isAccessibilityEnabled { return self.bridge != nil && !(self.states & 1); }
- (BOOL)isAccessibilityFocused { return self.focused; }
- (void)setAccessibilityFocused:(BOOL)focused { if (focused) enqueue(self, 2, nil); }
- (BOOL)isAccessibilitySelected { return (self.states & 4) != 0; }
- (BOOL)isAccessibilityExpanded { return (self.states & 8) != 0; }
- (NSInteger)accessibilityHeadingLevel { return self.heading; }
- (id)accessibilityValue {
    // Checkbox, radio and switch report their checked state as 0/1.
    if (self.roleCode == 7 || self.roleCode == 15 || self.roleCode == 16) return @((self.states & 2) != 0);
    // A tab is an AppKit radio button whose value is its selection.
    if (self.roleCode == 19) return @((self.states & 4) != 0);
    return self.nodeValue ?: @"";
}
- (void)setAccessibilityValue:(id)value {
    if ([value isKindOfClass:[NSString class]]) enqueue(self, 4, value);
}
- (BOOL)accessibilityPerformPress {
    return enqueue(self, (self.actions & 8) ? 8 : 1, nil);
}
- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (selector == @selector(accessibilityPerformPress)) return (self.actions & (1 | 8)) && !(self.states & (1 | 32));
    if (selector == @selector(setAccessibilityValue:)) return (self.actions & 4) && !(self.states & (1 | 16 | 32));
    if (selector == @selector(setAccessibilityFocused:)) return (self.actions & 2) && !(self.states & (1 | 32));
    if (selector == @selector(setAccessibilitySelectedTextRange:)) return isText(self) && (self.actions & 16) && !(self.states & (1 | 32));
    // Only text areas and fields answer the text attributes.
    if (selector == @selector(accessibilityNumberOfCharacters) || selector == @selector(accessibilitySelectedTextRange) ||
        selector == @selector(accessibilitySelectedTextRanges) || selector == @selector(accessibilitySelectedText) ||
        selector == @selector(accessibilityInsertionPointLineNumber) || selector == @selector(accessibilityVisibleCharacterRange) ||
        selector == @selector(accessibilityStringForRange:) || selector == @selector(accessibilityAttributedStringForRange:) ||
        selector == @selector(accessibilityLineForIndex:) || selector == @selector(accessibilityRangeForLine:) ||
        selector == @selector(accessibilityRangeForIndex:) || selector == @selector(accessibilityStyleRangeForIndex:) ||
        selector == @selector(accessibilityFrameForRange:) || selector == @selector(accessibilityRangeForPosition:)) return isText(self);
    return [super isAccessibilitySelectorAllowed:selector];
}
- (NSRect)accessibilityFrame { return [self screenRect:self.logicalFrame]; }
@end

static NSString *role(NSInteger code) {
    switch (code) {
    case 1: return NSAccessibilityGroupRole; // document container; children hold content
    case 2: return NSAccessibilityGroupRole;
    case 3: return NSAccessibilityStaticTextRole;
    case 4: return @"AXHeading";
    case 5: return NSAccessibilityLinkRole;
    case 6: return NSAccessibilityButtonRole;
    case 7: return NSAccessibilityCheckBoxRole;
    case 8: return NSAccessibilityTextFieldRole;
    case 9: return NSAccessibilityImageRole;
    case 10: return NSAccessibilityListRole;
    case 11: return NSAccessibilityGroupRole;
    case 12: return NSAccessibilityTableRole;
    case 13: return NSAccessibilityRowRole;
    case 14: return NSAccessibilityCellRole;
    case 15: return NSAccessibilityRadioButtonRole;
    case 16: return NSAccessibilityCheckBoxRole; // AppKit has no switch role
    case 17: return NSAccessibilityPopUpButtonRole;
    case 18: return NSAccessibilityTabGroupRole;
    case 19: return NSAccessibilityRadioButtonRole; // AppKit tabs are radio buttons
    case 20: return NSAccessibilityProgressIndicatorRole;
    case 21: return NSAccessibilityGroupRole; // dialog subrole set in w_access_add
    case 22: return NSAccessibilitySliderRole;
    default: return NSAccessibilityUnknownRole;
    }
}

static void invalidate(NSDictionary<NSNumber *, WAccessNode *> *nodes) {
    for (WAccessNode *n in nodes.allValues) {
        n.bridge = nil;
        n.accessibilityParent = nil;
        n.accessibilityChildren = @[];
    }
}

// All entry points must run on the AppKit main thread. The handle owns its
// view; close it before closing the window. No C-to-W callbacks are used.
void *w_access_open(void *viewPointer, intptr_t maxBytes) {
    if (!viewPointer || maxBytes < 0 || ![NSThread isMainThread]) return NULL;
    WAccessBridge *b = [WAccessBridge new];
    b.view = (__bridge NSView *)viewPointer;
    b.savedChildren = b.view.accessibilityChildren;
    b.savedElement = b.view.isAccessibilityElement;
    b.nodes = [NSMutableDictionary new];
    b.events = [NSMutableArray new];
    b.maxBytes = maxBytes;
    return (__bridge_retained void *)b;
}
void w_access_begin(void *handle) {
    WAccessBridge *b = (__bridge WAccessBridge *)handle;
    invalidate(b.staging);
    b.staging = [NSMutableDictionary new];
    b.stagingRoot = nil;
    b.building = YES;
    b.failed = NO;
}
intptr_t w_access_add(void *handle, intptr_t nodeID, intptr_t parentID, intptr_t roleCode, intptr_t states, intptr_t actions) {
    WAccessBridge *b = (__bridge WAccessBridge *)handle;
    WAccessNode *parent = b.staging[@(parentID)];
    if (!b.building || nodeID <= 0 || b.staging[@(nodeID)] || (parentID && !parent) || (!parentID && b.stagingRoot)) {
        b.failed = YES;
        return 0;
    }
    WAccessNode *n = [WAccessNode new];
    n.nodeID = nodeID;
    n.bridge = b;
    n.roleCode = roleCode;
    n.states = states | (parent.states & (1 | 32));
    n.actions = actions;
    n.caret = n.selectionStart = n.selectionEnd = -1;
    n.accessibilityRole = role(roleCode);
    if (roleCode == 8 && (states & 512)) n.accessibilityRole = NSAccessibilityTextAreaRole;
    if (roleCode == 21) n.accessibilitySubrole = NSAccessibilityDialogSubrole;
    n.accessibilityIdentifier = [NSString stringWithFormat:@"w-%ld", (long)nodeID];
    n.accessibilityParent = (id)parent ?: b.view;
    n.accessibilityChildren = @[];
    if (parent) parent.accessibilityChildren = [parent.accessibilityChildren arrayByAddingObject:n];
    else b.stagingRoot = n;
    b.staging[@(nodeID)] = n;
    return 1;
}
void w_access_bounds(void *handle, intptr_t nodeID, double x, double y, double width, double height) {
    WAccessBridge *b = (__bridge WAccessBridge *)handle;
    b.staging[@(nodeID)].logicalFrame = NSMakeRect(x, y, width, height);
}
void w_access_heading(void *handle, intptr_t nodeID, intptr_t level) {
    WAccessBridge *b = (__bridge WAccessBridge *)handle;
    b.staging[@(nodeID)].heading = level;
}
intptr_t w_access_text(void *handle, intptr_t nodeID, intptr_t field, const char *data, intptr_t length) {
    WAccessBridge *b = (__bridge WAccessBridge *)handle;
    WAccessNode *n = b.staging[@(nodeID)];
    if (!n || length < 0 || length > b.maxBytes || (!data && length)) { b.failed = YES; return 0; }
    NSString *s = [[NSString alloc] initWithBytes:data length:(NSUInteger)length encoding:NSUTF8StringEncoding];
    if (!s) { b.failed = YES; return 0; }
    if (field == 1) n.accessibilityLabel = s;
    else if (field == 2) {
        n.nodeValue = s;
        NSInteger count = 0;
        for (intptr_t i = 0; i < length; ++i)
            if ((data[i] & 0xc0) != 0x80) count++;
        n.codePoints = count;
    }
    else if (field == 3) n.accessibilityHelp = s;
    else { b.failed = YES; return 0; }
    return 1;
}
// Live-region politeness and the caret and selection of a text node, in
// characters of its value (-1: none).
void w_access_state(void *handle, intptr_t nodeID, intptr_t live, intptr_t caret, intptr_t selectionStart, intptr_t selectionEnd) {
    WAccessBridge *b = (__bridge WAccessBridge *)handle;
    WAccessNode *n = b.staging[@(nodeID)];
    n.live = live;
    n.caret = caret;
    n.selectionStart = selectionStart;
    n.selectionEnd = selectionEnd;
}
// Glyph boxes: count float[4] rectangles, one per character of the value
// (set the value first). Any other count publishes no geometry.
void w_access_boxes(void *handle, intptr_t nodeID, const float *boxes, intptr_t count) {
    WAccessBridge *b = (__bridge WAccessBridge *)handle;
    WAccessNode *n = b.staging[@(nodeID)];
    if (!n || !boxes || count <= 0 || count != n.codePoints) return;
    n.boxes = [NSData dataWithBytes:boxes length:(NSUInteger)count * 4 * sizeof(float)];
}
static void announce(WAccessBridge *b, NSString *text, NSInteger live) {
    if (!text.length) return;
    id target = b.view.window ?: (id)b.view;
    NSAccessibilityPriorityLevel priority = live == 2 ? NSAccessibilityPriorityHigh : NSAccessibilityPriorityMedium;
    NSAccessibilityPostNotificationWithUserInfo(target, NSAccessibilityAnnouncementRequestedNotification,
        @{NSAccessibilityAnnouncementKey: text, NSAccessibilityPriorityKey: @(priority)});
}
// Speak data once at politeness live (1 polite, 2 assertive).
void w_access_announce(void *handle, const char *data, intptr_t length, intptr_t live) {
    if (!handle || !data || length <= 0) return;
    NSString *s = [[NSString alloc] initWithBytes:data length:(NSUInteger)length encoding:NSUTF8StringEncoding];
    announce((__bridge WAccessBridge *)handle, s, live);
}
static BOOL same(NSString *a, NSString *b) { return a == b || [a ?: @"" isEqualToString:b ?: @""]; }

// Publish the staged tree. A node keeps its object while its id keeps its
// role, so clients stay where they are; notifications report what changed.
intptr_t w_access_commit(void *handle, intptr_t focusedID) {
    WAccessBridge *b = (__bridge WAccessBridge *)handle;
    if (!b.building || b.failed || !b.stagingRoot) { invalidate(b.staging); b.staging = nil; b.stagingRoot = nil; b.building = NO; return 0; }
    [b.events removeAllObjects];
    NSDictionary<NSNumber *, WAccessNode *> *old = b.nodes;
    NSMutableDictionary<NSNumber *, WAccessNode *> *kept = [NSMutableDictionary new];
    NSMutableArray<void (^)(void)> *changes = [NSMutableArray new];
    BOOL layout = old.count != b.staging.count;
    for (NSNumber *key in b.staging) {
        WAccessNode *n = b.staging[key];
        WAccessNode *was = old[key];
        if (!was || was.roleCode != n.roleCode) {
            kept[key] = n;
            layout = YES;
            continue;
        }
        BOOL value = !same(was.nodeValue, n.nodeValue) || ((was.states ^ n.states) & (2 | 4));
        BOOL label = !same(was.accessibilityLabel, n.accessibilityLabel);
        BOOL caret = was.caret != n.caret || was.selectionStart != n.selectionStart || was.selectionEnd != n.selectionEnd;
        if (!NSEqualRects(was.logicalFrame, n.logicalFrame)) layout = YES;
        NSString *spoken = nil;
        if (n.live && !same(was.nodeValue, n.nodeValue)) spoken = n.nodeValue;
        else if (n.live && label) spoken = n.accessibilityLabel;
        NSInteger live = n.live;
        [was adopt:n];
        kept[key] = was;
        if (value) [changes addObject:^{ NSAccessibilityPostNotification(was, NSAccessibilityValueChangedNotification); }];
        if (label) [changes addObject:^{ NSAccessibilityPostNotification(was, NSAccessibilityTitleChangedNotification); }];
        if ((caret || value) && isText(was)) [changes addObject:^{ NSAccessibilityPostNotification(was, NSAccessibilitySelectedTextChangedNotification); }];
        if (spoken) [changes addObject:^{ announce(b, spoken, live); }];
    }
    // Relink to the kept objects: staged links still name staged nodes.
    for (NSNumber *key in b.staging) {
        WAccessNode *n = b.staging[key];
        WAccessNode *object = kept[key];
        NSMutableArray *children = [NSMutableArray new];
        for (WAccessNode *child in n.accessibilityChildren) [children addObject:kept[@(child.nodeID)]];
        if (object != n && ![object.accessibilityChildren isEqualToArray:children]) layout = YES;
        object.accessibilityChildren = children;
        for (WAccessNode *child in children) child.accessibilityParent = object;
    }
    WAccessNode *root = kept[@(b.stagingRoot.nodeID)];
    root.accessibilityParent = b.view;
    // Objects a client might have retained but whose node is gone (or
    // changed role) go dead, so stale actions cannot reach a reused ID.
    NSMutableDictionary<NSNumber *, WAccessNode *> *gone = [NSMutableDictionary new];
    for (NSNumber *key in old)
        if (kept[key] != old[key]) gone[key] = old[key];
    invalidate(gone);
    for (NSNumber *key in b.staging)
        if (kept[key] != b.staging[key]) b.staging[key].bridge = nil;
    WAccessNode *before = b.focusedID ? old[@(b.focusedID)] : nil;
    b.nodes = kept;
    b.root = root;
    b.staging = nil;
    b.stagingRoot = nil;
    b.building = NO;
    b.view.accessibilityElement = NO;
    b.view.accessibilityChildren = @[b.root];
    WAccessNode *focused = b.nodes[@(focusedID)];
    if (focused.states & (1 | 32)) focused = nil;
    BOOL moved = focused != before || !focused.focused;
    if (before != focused) before.focused = NO;
    focused.focused = YES;
    if (layout) NSAccessibilityPostNotification(b.view, NSAccessibilityLayoutChangedNotification);
    for (void (^post)(void) in changes) post();
    if (focused && moved) NSAccessibilityPostNotification(focused, NSAccessibilityFocusedUIElementChangedNotification);
    b.focusedID = focusedID;
    return 1;
}
// metadata = [id, action, byte count]. Insufficient buffers do not consume the
// queued action. A zero buffer is permitted for an empty value.
intptr_t w_access_next(void *handle, intptr_t *metadata, char *buffer, intptr_t capacity) {
    WAccessBridge *b = (__bridge WAccessBridge *)handle;
    if (!b.events.count || !metadata || capacity < 0) return 0;
    NSDictionary *e = b.events[0];
    NSData *data = e[@"data"];
    metadata[0] = [e[@"id"] integerValue];
    metadata[1] = [e[@"action"] integerValue];
    metadata[2] = (intptr_t)data.length;
    if (data.length > (NSUInteger)capacity || (!buffer && data.length)) return -1;
    if (data.length) memcpy(buffer, data.bytes, data.length);
    [b.events removeObjectAtIndex:0];
    return 1;
}
void w_access_close(void *handle) {
    if (!handle) return;
    WAccessBridge *b = (__bridge_transfer WAccessBridge *)handle;
    invalidate(b.nodes);
    invalidate(b.staging);
    b.view.accessibilityChildren = b.savedChildren;
    b.view.accessibilityElement = b.savedElement;
}

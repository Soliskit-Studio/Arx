#import "ExactReader.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include "gates.h"
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#if !defined(ARX_SECTION_READER_FIXTURES)
#import <EventKit/EventKit.h>
#endif

// -Wobjc-messaging-id: an unqualified id is never messaged. NSObject protocol
// checks go through id<NSObject>; anything else narrows to a class verified
// first. A static type never changes which selector runs or on which object.
static BOOL isKind(id value, Class type) {
    return [(id<NSObject>)value isKindOfClass:type];
}
static BOOL equal(id a, id b) {
    return [(id<NSObject>)a isEqual:b];
}
// -Wcast-function-type-strict: objc_msgSend is declared as void (void), so a
// direct cast to the call's signature casts one function type to another. The
// (void *) intermediate is the POSIX dlsym route and never casts between
// function types; the call itself is unchanged.
typedef id (*ARXMessage0)(id, SEL);
typedef id (*ARXMessage2)(id, SEL, id, id);
typedef id (*ARXMessageError)(id, SEL, id, NSError * __autoreleasing *);

// Same fixed-marker discipline as Worker.m: raw complete lines, in program
// order, before the result; reached-only semantics; lost writes are ignored.
static void marker(NSString *operation, BOOL after) {
    NSString *line = [NSString stringWithFormat:@"stage=%@.%@\n", operation, after ? @"after" : @"before"];
    const char *p = line.UTF8String;
    size_t remaining = strlen(p);
    while (remaining) {
        ssize_t count = write(STDOUT_FILENO, p, remaining);
        if (count <= 0) return;
        remaining -= (size_t)count;
        p += count;
    }
}
// Structured error detail: allowlisted domain/exception names or the fixed
// token "other". Never a raw domain, name or any free text.
static NSString *domainToken(NSString *domain) {
    return [@[@"EKErrorDomain", @"NSCocoaErrorDomain"] containsObject:domain] ? domain : @"other";
}
static NSString *exceptionToken(NSString *name) {
    return [@[@"NSInvalidArgumentException", @"NSInternalInconsistencyException",
              @"NSRangeException", @"NSGenericException"] containsObject:name] ? name : @"other";
}

static NSDictionary *unknown(NSString *reason) {
    return @{ @"state": @"unknown", @"reason": reason };
}
static NSString *text(id value) {
    NSString *string;
    if (!isKind(value, NSString.class)) return nil;
    string = (NSString *)value;
    return [string length] > 0 && [string length] <= 256 ? string : nil;
}
// A section name is shown by the parent, which bounds it in UTF-8 bytes.
// Measure it the same way here so the helper never accepts a name the parent
// would reject.
static NSString *nameText(id value) {
    NSString *name = text(value);
    return name && [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 256 ? name : nil;
}
static BOOL objectMethod(id object, NSString *name, NSUInteger count, BOOL errorOut) {
    Method method = class_getInstanceMethod(object_getClass(object), NSSelectorFromString(name));
    char *type;
    BOOL valid;
    if (!method || method_getNumberOfArguments(method) != count + 2) return NO;
    type = method_copyReturnType(method);
    valid = type && strcmp(type, "@") == 0;
    free(type);
    for (NSUInteger i = 0; i < count; ++i) {
        type = method_copyArgumentType(method, (unsigned)i + 2);
        valid = valid && type && strcmp(type, errorOut && i + 1 == count ? "^@" : "@") == 0;
        free(type);
    }
    return valid;
}
static id get(id object, NSString *name) {
    ARXMessage0 send = (ARXMessage0)(void *)objc_msgSend;
    if (!object || !objectMethod(object, name, 0, NO)) return nil;
    return send(object, NSSelectorFromString(name));
}
static BOOL exactText(id a, id b) {
    NSString *textA = text(a);
    NSString *textB = text(b);
    return textA && textB && [textA isEqual:textB];
}
static BOOL eventKitBound(id calendar, id reminder, NSDictionary *request) {
    id parent = get(reminder, @"calendar");
    return exactText(get(get(calendar, @"source"), @"sourceIdentifier"), request[@"sourceID"]) &&
        exactText(get(calendar, @"calendarIdentifier"), request[@"listID"]) &&
        exactText(get(reminder, @"calendarItemIdentifier"), request[@"reminderID"]) &&
        exactText(get(parent, @"calendarIdentifier"), request[@"listID"]) &&
        exactText(get(get(parent, @"source"), @"sourceIdentifier"), request[@"sourceID"]);
}
static NSString *identifier(id object, NSString *entity) {
    id identifier = get(object, @"remObjectID");
    id url = get(identifier, @"urlRepresentation");
    NSURL *urlValue;
    NSString *value;
    NSString *prefix;
    NSString *uuid;
    if (!isKind(url, NSURL.class)) return nil;
    urlValue = (NSURL *)url;
    value = [urlValue absoluteString];
    prefix = [NSString stringWithFormat:@"x-apple-reminderkit://%@/", entity];
    if (![value hasPrefix:prefix] || value.length > 100) return nil;
    uuid = [value substringFromIndex:prefix.length];
    return arx_uuid(uuid.UTF8String) ? value : nil;
}
static id backing(id object, NSString *className) {
#if defined(ARX_SECTION_READER_FIXTURES)
    // Synthetic-only seam; excluded from the native binary.
    (void)className;
    return get(object, @"fixturePrivateObject");
#else
    id frozen = get(object, @"backingObject");
    Ivar ivar;
    const char *type;
    id value;
    Class expected;
    if (!frozen) return nil;
    ivar = class_getInstanceVariable(object_getClass(frozen), "_remObject");
    type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    // An ivar with this name but a primitive/struct encoding is NOT an object.
    if (!type || type[0] != '@') return nil;
    value = object_getIvar(frozen, ivar);
    expected = NSClassFromString(className);
    return expected && isKind(value, expected) ? value : nil;
#endif
}
static id storeFor(id reminder) {
#if defined(ARX_SECTION_READER_FIXTURES)
    return get(reminder, @"fixtureStore");
#else
    Ivar ivar = class_getInstanceVariable(object_getClass(reminder), "_store");
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    id store = type && type[0] == '@' ? object_getIvar(reminder, ivar) : nil;
    Class expected;
    // Both routes are observed upstream. Neither constructs a default store.
    if (!store) store = get(reminder, @"store");
    expected = NSClassFromString(@"REMStore");
    return expected && isKind(store, expected) ? store : nil;
#endif
}
// Working-reference route (apple-reminders-mcp Sections.swift): a FRESH
// REMStore from the ReminderKit framework, never a store recovered from
// EventKit internals. dlopen only when the class is not already loaded.
static id freshStore(void) {
#if defined(ARX_SECTION_READER_FIXTURES)
    return nil;
#else
    Class cls;
    NSObject *allocated;
    if (!NSClassFromString(@"REMStore"))
        dlopen("/System/Library/PrivateFrameworks/ReminderKit.framework/ReminderKit", RTLD_LAZY);
    cls = NSClassFromString(@"REMStore");
    allocated = cls ? [cls alloc] : nil;
    if (!objectMethod(allocated, @"init", 0, NO)) return nil;
    return [allocated init];
#endif
}
// Working-reference route: construct a REMObjectID from the ALREADY VERIFIED
// reminder UUID (bound to EventKit/private identity above) instead of passing
// a private remObjectID object whose class/selector may have drifted.
// itemID is the verified x-apple-reminderkit://REMCDReminder/<uuid> string.
#if !defined(ARX_SECTION_READER_FIXTURES)
static id constructedReminderID(NSString *itemID) {
    NSString *prefix = @"x-apple-reminderkit://REMCDReminder/";
    NSUUID *uuid;
    Class cls;
    SEL sel;
    ARXMessage2 send = (ARXMessage2)(void *)objc_msgSend;
    if (![itemID hasPrefix:prefix]) return nil;
    uuid = [[NSUUID alloc] initWithUUIDString:[itemID substringFromIndex:prefix.length]];
    if (!uuid) return nil;
    cls = NSClassFromString(@"REMObjectID");
    sel = NSSelectorFromString(@"objectIDWithUUID:entityName:");
    if (!cls || ![cls respondsToSelector:sel]) return nil;
    return send(cls, sel, uuid, @"REMCDReminder");
}
#endif
static id fetchID(id item, NSString *itemID) {
#if defined(ARX_SECTION_READER_FIXTURES)
    (void)itemID;
    return get(item, @"remObjectID");
#else
    (void)item;
    return constructedReminderID(itemID);
#endif
}
@interface NSObject (ARXExactViewInitializer)
- (instancetype)initWithStore:(id)store;
@end

@implementation ARXExactSectionReader
- (NSDictionary *)readRequest:(NSDictionary *)request grant:(NSDictionary *)grant
                    calendar:(id)calendar reminder:(id)reminder {
    @try {
        id readGrant;
        id list;
        id item;
        id parent;
        NSString *listID;
        NSString *itemID;
        NSString *accountID;
        id store;
        id view = nil;
#if !defined(ARX_SECTION_READER_FIXTURES)
        Class cls;
        NSObject *allocated;
#endif
        NSString *selector;
        id reminderObjectID;
        NSError *error = nil;
        ARXMessageError send = (ARXMessageError)(void *)objc_msgSend;
        id section;
        NSString *sectionID;
        id sectionParent;
        NSString *actualName;
        NSString *expected;
        if (![request isKindOfClass:NSDictionary.class] || ![grant isKindOfClass:NSDictionary.class])
            return unknown(@"denied");
        readGrant = grant[@"read"];
        if (!isKind(readGrant, NSNumber.class) || !equal(readGrant, @YES))
            return unknown(@"denied");
        for (NSString *key in @[@"sourceID", @"listID", @"reminderID"]) {
            if (!exactText(request[key], grant[key])) return unknown(@"denied");
        }
        marker(@"objects.bind", NO);
#if !defined(ARX_SECTION_READER_FIXTURES)
        if (!isKind(calendar, EKCalendar.class) || !isKind(reminder, EKReminder.class))
            return unknown(@"identity_unverified");
#endif
        // Identity comes from these exact EventKit objects, never a constructed
        // UUID or an equality between unrelated EventKit/private namespaces.
        if (!eventKitBound(calendar, reminder, request)) return unknown(@"identity_unverified");
        list = backing(calendar, @"REMList");
        item = backing(reminder, @"REMReminder");
        parent = get(item, @"list");
        listID = identifier(list, @"REMCDList");
        itemID = identifier(item, @"REMCDReminder");
        accountID = identifier(get(list, @"account"), @"REMCDAccount");
        if (!listID || !itemID || !accountID ||
            !exactText(identifier(parent, @"REMCDList"), listID) ||
            !exactText(identifier(get(item, @"account"), @"REMCDAccount"), accountID) ||
            !exactText(identifier(get(parent, @"account"), @"REMCDAccount"), accountID))
            return unknown(@"identity_unverified");
        // Re-read provenance before any membership call. This does not prove
        // transaction isolation; runtime freshness remains an experiment gate.
        if (backing(calendar, @"REMList") != list || backing(reminder, @"REMReminder") != item ||
            !eventKitBound(calendar, reminder, request))
            return unknown(@"identity_unverified");
        marker(@"objects.bind", YES);
        // The section lookup covers exact-store resolution, the guarded view
        // and the single membership call. The after marker fires when the
        // call returns; it never proves the call completed a transaction.
        marker(@"membership.call", NO);
        store = freshStore();
        if (!store) store = storeFor(item);
        if (!store) return unknown(@"store_unavailable");
#if defined(ARX_SECTION_READER_FIXTURES)
        view = get(store, @"fixtureView");
#else
        cls = NSClassFromString(@"REMListSectionsDataView");
        allocated = cls ? [cls alloc] : nil;
        if (!objectMethod(allocated, @"initWithStore:", 1, NO)) return unknown(@"view_init_unavailable");
        view = [(NSObject *)allocated initWithStore:store];
#endif
        selector = @"fetchListSectionWithReminderID:error:";
        if (!objectMethod(view, selector, 2, YES)) return unknown(@"fetch_selector_unavailable");
        reminderObjectID = fetchID(item, itemID);
        if (!reminderObjectID) return unknown(@"id_construction_unavailable");
        section = send(view, NSSelectorFromString(selector), reminderObjectID, &error);
        marker(@"membership.call", YES);
        // Working-reference semantics, narrowed by the lane's reviewed
        // discipline: an explicit provider -3009 (com.apple.reminderkit) is the
        // definitive "in no section" answer, a POSITIVE state. Nil-without-error
        // stays unknown ("nil never none"): absence of a signal is not a signal.
        if (error) {
            if ([error.domain isEqual:@"com.apple.reminderkit"] && error.code == -3009)
                return @{ @"state": @"no_section", @"reason": @"membership_none_3009" };
            return @{ @"state": @"unknown", @"reason": @"membership_error",
                @"errorDomain": domainToken(error.domain), @"errorCode": @(error.code) };
        }
        if (!section) return unknown(@"membership_nil_no_error");
        if (backing(calendar, @"REMList") != list || backing(reminder, @"REMReminder") != item ||
            !exactText(identifier(get(item, @"list"), @"REMCDList"), listID) ||
            !exactText(identifier(get(item, @"account"), @"REMCDAccount"), accountID) ||
            !exactText(identifier(get(get(item, @"list"), @"account"), @"REMCDAccount"), accountID) ||
            !eventKitBound(calendar, reminder, request))
            return unknown(@"identity_unverified");
        sectionID = identifier(section, @"REMCDListSection");
        sectionParent = get(section, @"list");
        if (!sectionID || !exactText(identifier(sectionParent, @"REMCDList"), listID) ||
            !exactText(identifier(get(sectionParent, @"account"), @"REMCDAccount"), accountID))
            return unknown(@"membership_section_identity");
        actualName = nameText([(NSObject *)section valueForKey:@"displayName"]);
        if (!actualName) return unknown(@"membership_unnamed");
        expected = text(request[@"expectedSection"]);
        if (!expected)
            // Batch name-reporting mode: the identity and membership
            // verification above is unchanged; the bounded plain-text name is
            // returned without a match boolean or any expected value.
            return @{ @"state": @"section", @"reason": @"exact_object_name",
                @"actualSection": actualName };
        // Disposable-scope capture: the expected and returned
        // names ride with the match boolean. The returned name is verified to
        // the selected list/account above but may be a pre-existing section.
        return @{ @"state": @"section", @"reason": @"exact_object_candidate",
            @"sectionMatched": @([actualName isEqual:expected]),
            @"expectedSection": expected, @"actualSection": actualName };
    } @catch (NSException *exception) {
        return @{ @"state": @"unknown", @"reason": @"private_api_exception",
            @"exceptionName": exceptionToken(exception.name) };
    }
}
@end

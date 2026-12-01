#import "Worker.h"
#import "ExactReader.h"
#import "Diagnostic.h"
#if !defined(ARX_SECTION_READER_FIXTURES)
#import "ArxSectionsBuildStamp.h"
#else
#define ARX_SECTIONS_SOURCE_REVISION @"fixture"
#define ARX_SECTIONS_SOURCE_MANIFEST @"fixture"
#define ARX_SECTIONS_REQUIRES_ATTRIBUTION 0
#endif
#if !defined(ARX_SECTION_READER_FIXTURES)
#import <EventKit/EventKit.h>
#endif
#include <signal.h>
#include <string.h>
#include <unistd.h>

// -Wobjc-messaging-id: an unqualified id is never messaged; NSObject protocol
// checks go through id<NSObject>. A static type never changes which selector
// runs or on which object.
static BOOL isKind(id value, Class type) {
    return [(id<NSObject>)value isKindOfClass:type];
}
static BOOL equal(id a, id b) {
    return [(id<NSObject>)a isEqual:b];
}

static void deadline(int number) __attribute__((noreturn));
static void deadline(int number) { (void)number; _exit(124); }
// Returns the value when it is a non-empty bounded string, else nil. The
// byte bound matches what the parent accepts, so a value this returns is one
// the parent would take.
static NSString *textValue(id value) {
    NSString *string;
    if (!isKind(value, NSString.class)) return nil;
    string = (NSString *)value;
    return [string length] > 0 && [string length] <= 256 ? string : nil;
}
static BOOL text(id value) {
    return textValue(value) != nil;
}
// Fixed before/after operation markers: each is one raw write of a complete
// newline-terminated line, emitted in program order, always before the result
// JSON. A marker proves only that execution REACHED that point - never that an
// operation entered a private call or completed. A lost write must not kill
// the run, so marker write failures are ignored and the parent treats a
// missing marker as missing.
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
static int writeData(NSData *data, int status) {
    const unsigned char *p = (const unsigned char *)data.bytes;
    size_t remaining = data.length;
    while (remaining) {
        ssize_t count = write(STDOUT_FILENO, p, remaining);
        if (count <= 0) return 74;
        remaining -= (size_t)count;
        p += count;
    }
    return status;
}
// This process handles one request, then exits. The nonce binds only that
// exchange; it grants no permission and is not a source/build identity.
static NSString *requestNonce;
static int output(NSDictionary *result, int status) {
    NSData *data;
    unsigned budget;
    if (requestNonce) {
        NSMutableDictionary *bound = [result mutableCopy];
        bound[@"requestNonce"] = requestNonce;
        bound[@"sourceRevision"] = ARX_SECTIONS_SOURCE_REVISION;
        bound[@"sourceManifest"] = ARX_SECTIONS_SOURCE_MANIFEST;
        result = bound;
    }
    marker(@"reply.encode", NO);
    data = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:NULL];
    if (!data) return 70;
    // reply.encode.after fires after serialization and BEFORE the write loop,
    // so the result JSON is always the trailing blob of the stream.
    marker(@"reply.encode", YES);
    // Labels are local selection data only. Section-read output is fixed and tiny.
    budget = equal(result[@"state"], @"labels") ? 16384u :
        (equal(result[@"state"], @"sections") ? 65536u : 2048u);
    if (data.length > budget) {
        // A labels payload over the bound used to die here as a bare exit 70,
        // which the parent could only report as worker result unavailable.
        // Emit the fixed refusal instead so the stop names itself. The nested
        // refusal skips encode markers (already emitted above) so the marker
        // stream never carries a duplicate.
        if (equal(result[@"state"], @"sections")) {
            NSData *fallback = [NSJSONSerialization dataWithJSONObject:
                (requestNonce ? @{ @"state": @"unknown", @"reason": @"sections_too_large", @"requestNonce": requestNonce,
                    @"sourceRevision": ARX_SECTIONS_SOURCE_REVISION,
                    @"sourceManifest": ARX_SECTIONS_SOURCE_MANIFEST }
                    : @{ @"state": @"unknown", @"reason": @"sections_too_large" })
                options:NSJSONWritingSortedKeys error:NULL];
            return fallback ? writeData(fallback, 77) : 70;
        }
        if (equal(result[@"state"], @"labels")) {
            NSData *fallback = [NSJSONSerialization dataWithJSONObject:
                (requestNonce ? @{ @"state": @"unknown", @"reason": @"labels_too_large", @"requestNonce": requestNonce,
                    @"sourceRevision": ARX_SECTIONS_SOURCE_REVISION,
                    @"sourceManifest": ARX_SECTIONS_SOURCE_MANIFEST }
                    : @{ @"state": @"unknown", @"reason": @"labels_too_large" })
                options:NSJSONWritingSortedKeys error:NULL];
            return fallback ? writeData(fallback, 77) : 70;
        }
        return 70;
    }
    return writeData(data, status);
}
// Fixed-refusal helper, called only from the real-reader branch below; the
// fixture build compiles that branch out, so the guard keeps -Werror
// -Wunused-function clean in both configurations. Same treatment as
// permissionDetail.
#if !defined(ARX_SECTION_READER_FIXTURES)
static int refused(NSString *reason) {
    return output(@{ @"state": @"unknown", @"reason": reason }, 77);
}
#endif
// Fixed permission-status tokens only; the raw enum never crosses the stream.
#if !defined(ARX_SECTION_READER_FIXTURES)
static NSString *permissionDetail(EKAuthorizationStatus status) {
    switch (status) {
        case EKAuthorizationStatusNotDetermined: return @"status_not_determined";
        case EKAuthorizationStatusRestricted: return @"status_restricted";
        case EKAuthorizationStatusDenied: return @"status_denied";
        case EKAuthorizationStatusFullAccess:
        case EKAuthorizationStatusWriteOnly:
        default: return @"status_other";
    }
}
#endif
@implementation ARXSectionWorker
+ (NSString *)sourceRevision { return ARX_SECTIONS_SOURCE_REVISION; }
+ (NSString *)sourceManifest { return ARX_SECTIONS_SOURCE_MANIFEST; }
+ (BOOL)requiresAttribution { return ARX_SECTIONS_REQUIRES_ATTRIBUTION != 0; }
+ (int)run {
    signal(SIGALRM, deadline);
    alarm(10);
    @autoreleasepool {
        @try {
            unsigned char bytes[4097];
            size_t count = 0;
            ssize_t n = 0;
            id input;
            id candidate;
            NSUUID *nonce;
            NSString *action;
            NSString *nonceCandidate;
            NSString *sourceID;
            NSString *listID;
            NSString *reminderID;
            NSString *expectedSection;
#if !defined(ARX_SECTION_READER_FIXTURES)
            EKAuthorizationStatus statusValue;
            EKEventStore *store;
            NSArray<EKCalendar *> *calendars;
            NSMutableArray *labelRows;
            EKCalendar *calendar;
            NSPredicate *predicate;
            dispatch_semaphore_t done;
            __block NSArray<EKReminder *> *rows = nil;
            BOOL timedOut;
            NSBundle *kit;
            BOOL loaded;
            NSMutableArray *results;
            ARXExactSectionReader *reader;
            NSString *rid;
            NSDictionary *request;
            NSDictionary *grant;
            NSDictionary *result;
            NSMutableDictionary *entry;
            EKReminder *only;
            EKCalendarItem *item;
            NSDictionary *diagnostic;
#endif
            marker(@"input.read", NO);
            while (count < sizeof(bytes) && (n = read(STDIN_FILENO, bytes + count, sizeof(bytes) - count)) > 0)
                count += (size_t)n;
            if (n < 0 || count == 0 || count > 4096) return 64;
            input = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:count] options:(NSJSONReadingOptions)0 error:NULL];
            if (!isKind(input, NSDictionary.class) || !text(input[@"action"])) return 64;
            if (input[@"requestNonce"]) {
                candidate = input[@"requestNonce"];
                if (!isKind(candidate, NSString.class)) return 64;
                nonce = [[NSUUID alloc] initWithUUIDString:candidate];
                if (!nonce || ![nonce.UUIDString isEqual:candidate]) return 64;
                nonceCandidate = (NSString *)candidate;
                requestNonce = [nonceCandidate copy];
            }
            action = input[@"action"];
            if (![@[@"labels", @"locate", @"read", @"sections"] containsObject:action]) return 64;
            // Validated once here; the dictionary literals and EventKit calls
            // below use these proven values, never a fresh unverified lookup.
            sourceID = textValue(input[@"sourceID"]);
            listID = textValue(input[@"listID"]);
            if ([action isEqual:@"sections"]) {
                // Batch read of one list: server-resolved list identity only.
                // Not a scratch action: no scratch confirmation and no fixed
                // title gate. The app supplies the IDs of a list the client
                // already has read access to; the helper has no listener.
                if (!sourceID || !listID) return 64;
                // Batch reads can outlast the single-read deadline: the 8s
                // enumeration bound plus per-reminder membership calls.
                // Technical bound: the app waits 35 seconds in total.
                alarm(30);
            } else if (![action isEqual:@"labels"]) {
                if (!sourceID || !listID ||
                    !equal(input[@"scratchConfirmed"], @"yes")) return 64;
            }
            if ([action isEqual:@"read"]) {
                reminderID = textValue(input[@"reminderID"]);
                expectedSection = textValue(input[@"expectedSection"]);
                if (!sourceID || !listID || !reminderID || !expectedSection) return 64;
            }
            marker(@"input.read", YES);
#if defined(ARX_SECTION_READER_FIXTURES)
            return output(@{ @"state": @"unknown", @"reason": @"fixture_no_provider" }, 69);
#else
            // Synthetic same-app mode: this argument refuses before any EventKit
            // store, existing permission state or private provider is touched.
            if ([NSProcessInfo.processInfo.arguments containsObject:@"--sections-local-fixtures"])
                return output(@{ @"state": @"unknown", @"reason": @"fixture_no_provider" }, 69);
            // No requestFullAccess, TCC prompt, service, new identity or entitlement.
            marker(@"permission.check", NO);
            statusValue = [EKEventStore authorizationStatusForEntityType:EKEntityTypeReminder];
            marker(@"permission.check", YES);
            if (statusValue != EKAuthorizationStatusFullAccess)
                return output(@{ @"state": @"unknown", @"reason": @"existing_permission_unavailable",
                    @"detail": permissionDetail(statusValue) }, 77);
            marker(@"store.create", NO);
            store = [EKEventStore new];
            marker(@"store.create", YES);
            if ([action isEqual:@"labels"]) {
                marker(@"lists.enumerate", NO);
                calendars = [store calendarsForEntityType:EKEntityTypeReminder];
                marker(@"lists.enumerate", YES);
                marker(@"labels.validate", NO);
                if (calendars.count > 100) return refused(@"label_bound_exceeded");
                labelRows = [NSMutableArray new];
                for (EKCalendar *eachCalendar in calendars) {
                    if (!text(eachCalendar.calendarIdentifier) || !text(eachCalendar.source.sourceIdentifier) ||
                        !text(eachCalendar.title) || !text(eachCalendar.source.title)) return refused(@"labels_unverified");
                    [labelRows addObject:@{ @"id": eachCalendar.calendarIdentifier, @"sourceID": eachCalendar.source.sourceIdentifier,
                        @"title": eachCalendar.title, @"sourceTitle": eachCalendar.source.title }];
                }
                marker(@"labels.validate", YES);
                return output(@{ @"state": @"labels", @"reason": @"local_selection_only", @"lists": labelRows }, 0);
            }
            if ([action isEqual:@"sections"]) {
                marker(@"calendar.bind", NO);
                calendar = [store calendarWithIdentifier:listID];
                marker(@"calendar.bind", YES);
                if (!calendar || !text(calendar.calendarIdentifier) ||
                    ![calendar.calendarIdentifier isEqual:input[@"listID"]])
                    return refused(@"identity_list_unverified");
                if (!text(calendar.source.sourceIdentifier) ||
                    ![calendar.source.sourceIdentifier isEqual:input[@"sourceID"]])
                    return refused(@"identity_source_unverified");
                marker(@"sections.enumerate", NO);
                predicate = [store predicateForRemindersInCalendars:@[calendar]];
                if (!predicate) return refused(@"selection_unavailable");
                done = dispatch_semaphore_create(0);
                [store fetchRemindersMatchingPredicate:predicate completion:^(NSArray<EKReminder *> *found) {
                    rows = found;
                    dispatch_semaphore_signal(done);
                }];
                timedOut = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC)) != 0;
                marker(@"sections.enumerate", YES);
                if (timedOut) return refused(@"selection_timeout");
                // A nil fetch is a failed read, never an empty list.
                if (rows == nil) return refused(@"selection_unavailable");
                // Whole-list bound: page via the bridge instead of relaxing.
                if (rows.count > 200) return refused(@"sections_bound_exceeded");
                marker(@"framework.load", NO);
                kit = [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/ReminderKit.framework"];
                loaded = [kit load];
                marker(@"framework.load", YES);
                if (!loaded) return refused(@"private_framework_unavailable");
                // Per-reminder failure degrades to that reminder's Unknown;
                // the batch itself never reports a section it did not verify.
                marker(@"sections.read", NO);
                results = [NSMutableArray new];
                reader = [ARXExactSectionReader new];
                for (EKReminder *reminder in rows) {
                    rid = reminder.calendarItemIdentifier;
                    if (!text(rid)) {
                        [results addObject:@{ @"state": @"unknown", @"reason": @"identity_unverified" }];
                        continue;
                    }
                    request = @{ @"sourceID": sourceID,
                        @"listID": listID, @"reminderID": rid };
                    grant = @{ @"read": @YES, @"sourceID": sourceID,
                        @"listID": listID, @"reminderID": rid };
                    result = [reader readRequest:request grant:grant
                        calendar:calendar reminder:reminder];
                    entry = [ARXSectionDiagnostic(result) mutableCopy];
                    entry[@"reminderID"] = rid;
                    [results addObject:entry];
                }
                marker(@"sections.read", YES);
                return output(@{ @"state": @"sections", @"reason": @"local_selection_only",
                    @"results": results }, 0);
            }
            marker(@"calendar.bind", NO);
            calendar = [store calendarWithIdentifier:listID];
            marker(@"calendar.bind", YES);
            // The failed identity check names its own fixed sub-reason.
            if (!calendar || !text(calendar.calendarIdentifier) ||
                ![calendar.calendarIdentifier isEqual:input[@"listID"]]) return refused(@"identity_list_unverified");
            if (!text(calendar.source.sourceIdentifier) ||
                ![calendar.source.sourceIdentifier isEqual:input[@"sourceID"]]) return refused(@"identity_source_unverified");
            if (![calendar.title isEqual:@"Arx Test A"]) return refused(@"identity_title_unverified");
            if ([action isEqual:@"locate"]) {
                marker(@"predicate.create", NO);
                predicate = [store predicateForRemindersInCalendars:@[calendar]];
                marker(@"predicate.create", YES);
                if (!predicate) return refused(@"selection_unavailable");
                marker(@"reminders.fetch", NO);
                done = dispatch_semaphore_create(0);
                [store fetchRemindersMatchingPredicate:predicate completion:^(NSArray<EKReminder *> *found) {
                    rows = found;
                    dispatch_semaphore_signal(done);
                }];
                timedOut = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC)) != 0;
                marker(@"reminders.fetch", YES);
                if (timedOut) return refused(@"selection_timeout");
                marker(@"row.check", NO);
                // A nil fetch is a failed read. An empty array is zero rows.
                if (rows == nil) return refused(@"selection_unavailable");
                // Do not inspect or output ANY reminder's fields until the exact
                // selected scratch list has exactly one object. Never fetch other lists.
                if (rows.count != 1) return refused(@"selection_not_exactly_one");
                only = rows.firstObject;
                if (![only.calendar.calendarIdentifier isEqual:input[@"listID"]]) return refused(@"identity_list_unverified");
                if (![only.calendar.source.sourceIdentifier isEqual:input[@"sourceID"]]) return refused(@"identity_source_unverified");
                if (!text(only.calendarItemIdentifier) || !text(only.title)) return refused(@"identity_title_unverified");
                marker(@"row.check", YES);
                return output(@{ @"state": @"item", @"reason": @"local_selection_only",
                    @"item": @{ @"id": only.calendarItemIdentifier, @"title": only.title } }, 0);
            }
            // The read branch above proved reminderID non-nil; the analyzer
            // cannot carry that through the action-string comparisons, so the
            // value is re-proven at the point of use.
            if (!reminderID) return 64;
            item = [store calendarItemWithIdentifier:reminderID];
            if (![item isKindOfClass:EKReminder.class]) return refused(@"identity_unverified");
            marker(@"framework.load", NO);
            kit = [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/ReminderKit.framework"];
            loaded = [kit load];
            marker(@"framework.load", YES);
            if (!loaded) return refused(@"private_framework_unavailable");
            // This scope is generated by the local selection UI, not network input
            // or an Arx client grant. The worker cannot listen or start sharing.
            grant = @{ @"read": @YES, @"sourceID": sourceID,
                @"listID": listID, @"reminderID": reminderID };
            result = [[ARXExactSectionReader new] readRequest:input grant:grant calendar:calendar reminder:item];
            diagnostic = ARXSectionDiagnostic(result);
            return output(diagnostic, equal(diagnostic[@"sectionMatched"], @YES) ? 0 : 69);
#endif
        } @catch (NSException *exception) {
            // Fixed token only: an unrecognized exception name becomes "other"
            // and the name text itself never crosses the stream.
            NSArray *known = @[@"NSInvalidArgumentException", @"NSInternalInconsistencyException",
                               @"NSRangeException", @"NSGenericException"];
            NSString *name = [known containsObject:exception.name] ? exception.name : @"other";
            return output(@{ @"state": @"unknown", @"reason": @"private_api_exception",
                @"exceptionName": name }, 77);
        }
    }
}
@end

#import <Foundation/Foundation.h>

// -Wobjc-messaging-id: an unqualified id is never messaged; NSObject protocol
// checks go through id<NSObject>. A static type never changes which selector
// runs or on which object.
static inline BOOL ARXDiagnosticEqual(id a, id b) {
    return [(id<NSObject>)a isEqual:b];
}
static inline BOOL ARXDiagnosticIsKind(id value, Class type) {
    return [(id<NSObject>)value isKindOfClass:type];
}

// Fixed final fields only. Unknown or malformed results cannot carry private text.
static inline NSDictionary *ARXSectionDiagnostic(NSDictionary *result) {
    NSString *reason;
    if ([result isKindOfClass:NSDictionary.class]) {
        // Batch name-reporting result: bounded plain-text name, no match
        // boolean, no expected value. Fixed fields only.
        if (ARXDiagnosticEqual(result[@"state"], @"section") &&
            ARXDiagnosticEqual(result[@"reason"], @"exact_object_name")) {
            NSString *named = result[@"actualSection"];
            if ([named isKindOfClass:NSString.class] && named.length > 0 && named.length <= 256)
                return @{ @"state": @"section", @"reason": @"exact_object_name",
                    @"actualSection": named };
            return @{ @"state": @"unknown", @"reason": @"membership_unnamed" };
        }
        if (ARXDiagnosticEqual(result[@"state"], @"section") &&
            ARXDiagnosticIsKind(result[@"sectionMatched"], NSNumber.class)) {
            BOOL match = ARXDiagnosticEqual(result[@"sectionMatched"], @YES);
            NSMutableDictionary *clean = [@{ @"state": match ? @"section" : @"unknown",
                @"reason": match ? @"exact_object_candidate" : @"section_name_mismatch",
                @"sectionMatched": @(match) } mutableCopy];
            // Names for the single-read diagnostic, bounded plain text only.
            // The returned name is verified to the selected list/account by the
            // reader but may be a pre-existing section in that list.
            NSString *expected = result[@"expectedSection"];
            NSString *actual = result[@"actualSection"];
            if ([expected isKindOfClass:NSString.class] && expected.length > 0 && expected.length <= 256 &&
                [actual isKindOfClass:NSString.class] && actual.length > 0 && actual.length <= 256) {
                clean[@"expectedSection"] = expected;
                clean[@"actualSection"] = actual;
            }
            return clean;
        }
        reason = result[@"reason"];
        // Confirmed no-section positive: fixed fields only, never private text.
        if (ARXDiagnosticEqual(result[@"state"], @"no_section") &&
            ARXDiagnosticEqual(result[@"reason"], @"membership_none_3009")) {
            return @{ @"state": @"no_section", @"reason": @"membership_none_3009",
                @"sectionMatched": @NO };
        }
        if (ARXDiagnosticEqual(result[@"state"], @"unknown") && [reason isKindOfClass:NSString.class]) {
            if ([reason isEqual:@"unavailable"]) reason = @"membership_api_unavailable";
            if ([@[@"denied", @"identity_unverified", @"identity_list_unverified",
                   @"identity_source_unverified", @"identity_title_unverified",
                   @"membership_api_unavailable", @"membership_unverified", @"membership_nil_no_error",
                   @"membership_error", @"membership_section_identity", @"membership_unnamed",
                   @"store_unavailable", @"view_init_unavailable",
                   @"fetch_selector_unavailable", @"id_construction_unavailable",
                   @"private_api_exception"] containsObject:reason]) {
                NSString *exception;
                NSMutableDictionary *clean =
                    [@{ @"state": @"unknown", @"reason": reason, @"sectionMatched": @NO } mutableCopy];
                // Structured error detail only: allowlisted domain/exception
                // names or the fixed token "other", and an integer code.
                NSString *domain = result[@"errorDomain"];
                if (domain != nil &&
                    [@[@"EKErrorDomain", @"NSCocoaErrorDomain", @"other"] containsObject:domain]) {
                    NSNumber *code;
                    clean[@"errorDomain"] = domain;
                    code = result[@"errorCode"];
                    if ([code isKindOfClass:NSNumber.class]) clean[@"errorCode"] = code;
                }
                exception = result[@"exceptionName"];
                if (exception != nil &&
                    [@[@"NSInvalidArgumentException", @"NSInternalInconsistencyException",
                       @"NSRangeException", @"NSGenericException", @"other"] containsObject:exception])
                    clean[@"exceptionName"] = exception;
                return clean;
            }
        }
    }
    return @{ @"state": @"unknown", @"reason": @"worker_unavailable", @"sectionMatched": @NO };
}

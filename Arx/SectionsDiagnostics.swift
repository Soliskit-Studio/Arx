import Darwin
import Foundation

// Closed vocabulary for every reason shown or mapped at the display boundary.
nonisolated internal enum SectionsDiagnostics {

  // Closed vocabulary at the final display/copy boundary. Never echo worker text.
  nonisolated internal static func diagnosticReason(_ reason: String) -> String {
    diagnosticReason(reason, stage: nil)
  }

  nonisolated internal static func diagnosticReason(
    _ reason: String, stage: String?
  ) -> String {
    // The interval phrase is parent-composed from validated marker lines only.
    let interval: String = stage.map { " " + $0 } ?? ""
    // Numbered child fates are fixed tokens too: ASCII digits only, and the
    // number is all that ever crosses this boundary.
    for (prefix, phrase) in [
      ("child_signaled_", "worker stopped by signal "), ("child_exit_", "worker exited, code "),
    ] where reason.hasPrefix(prefix) {
      let digits: Substring = reason.dropFirst(prefix.count)
      guard !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
        return "unrecognized result; read unknown"
      }
      return phrase + digits + interval + "; read unknown"
    }
    if let phrase = accessPhrase(for: reason) {
      return phrase
    }
    if let phrase = providerPhrase(for: reason, interval: interval) {
      return phrase
    }
    return transportPhrase(for: reason, interval: interval)
  }

  private static func accessPhrase(for reason: String) -> String? {
    accessPhrases[reason]
  }

  private static func providerPhrase(for reason: String, interval: String) -> String? {
    if reason == "timeout" {
      return "worker timed out" + interval + "; read unknown"
    }
    return providerPhrases[reason]
  }

  private static func transportPhrase(for reason: String, interval: String) -> String {
    if reason == "helper_identity_unverified" {
      return "worker file identity unverified" + interval + "; read unknown"
    }
    return transportPhrases[reason] ?? "unrecognized result; read unknown"
  }
}

nonisolated private let accessPhrases: [String: String] = [
  "existing_permission_unavailable": "existing permission unavailable",
  "label_bound_exceeded": "label limit exceeded",
  "labels_unverified": "labels unverified",
  "selection_unavailable": "selection unavailable",
  "selection_timeout": "selection timed out",
  "selection_not_exactly_one": "expected one reminder",
  "identity_unverified": "object binding unverified",
  "identity_list_unverified": "list identity unverified",
  "identity_source_unverified": "account identity unverified",
  "identity_title_unverified": "title identity unverified",
]

nonisolated private let providerPhrases: [String: String] = [
  "private_framework_unavailable": "private framework unavailable",
  "membership_api_unavailable": "membership API unavailable",
  "membership_unverified": "membership unverified",
  "membership_nil_no_error": "membership unverified (empty result, no error)",
  "membership_none_3009": "membership unverified (provider code -3009)",
  "membership_error": "membership unverified (lookup error)",
  "store_unavailable": "private store unavailable",
  "view_init_unavailable": "section view unavailable",
  "fetch_selector_unavailable": "membership lookup unavailable",
  "id_construction_unavailable": "membership identifier construction unavailable",
  "membership_section_identity": "membership unverified (section identity)",
  "membership_unnamed": "membership unverified (section unnamed)",
  "section_name_mismatch": "expected section did not match",
  "private_api_exception": "private API exception",
  "denied": "scope refused",
  "read_busy": "section reading busy; read unknown",
]

nonisolated private let transportPhrases: [String: String] = [
  "worker_unavailable": "worker result unavailable; read unknown",
  "spawn_unavailable": "worker launch unavailable; read unknown",
  "input_unavailable": "worker input unavailable; read unknown",
  "request_binding_unverified": "worker request binding unverified; read unknown",
  "build_binding_unverified": "worker build binding unverified; read unknown",
  "spawn_failed": "worker launch failed; read unknown",
  "pipe_setup_failed": "worker channel setup failed; read unknown",
  "write_failed": "worker write failed; read unknown",
  "read_failed": "worker read failed; read unknown",
  "output_too_large": "reply too large; read unknown",
  "output_undecodable": "reply not readable; read unknown",
  "labels_too_large": "label names too large; read unknown",
  "sections_too_large": "section labels too large; read unknown",
  "sections_bound_exceeded": "list reminder limit exceeded; read unknown",
  "exact_object_name": "section label read",
  "exact_object_candidate": "candidate section matched",
  "fixture": "synthetic fixture",
]

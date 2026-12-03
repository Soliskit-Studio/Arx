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
    switch reason {
    case "existing_permission_unavailable":
      return "existing permission unavailable"

    case "label_bound_exceeded":
      return "label limit exceeded"

    case "labels_unverified":
      return "labels unverified"

    case "selection_unavailable":
      return "selection unavailable"

    case "selection_timeout":
      return "selection timed out"

    case "selection_not_exactly_one":
      return "expected one reminder"

    case "identity_unverified":
      return "object binding unverified"

    case "identity_list_unverified":
      return "list identity unverified"

    case "identity_source_unverified":
      return "account identity unverified"

    case "identity_title_unverified":
      return "title identity unverified"

    default:
      return nil
    }
  }

  private static func providerPhrase(for reason: String, interval: String) -> String? {
    switch reason {
    case "private_framework_unavailable":
      return "private framework unavailable"

    case "membership_api_unavailable":
      return "membership API unavailable"

    case "membership_unverified":
      return "membership unverified"

    case "membership_nil_no_error":
      return "membership unverified (empty result, no error)"

    case "membership_none_3009":
      return "membership unverified (provider code -3009)"

    case "membership_error":
      return "membership unverified (lookup error)"

    case "store_unavailable":
      return "private store unavailable"

    case "view_init_unavailable":
      return "section view unavailable"

    case "fetch_selector_unavailable":
      return "membership lookup unavailable"

    case "id_construction_unavailable":
      return "membership identifier construction unavailable"

    case "membership_section_identity":
      return "membership unverified (section identity)"

    case "membership_unnamed":
      return "membership unverified (section unnamed)"

    case "section_name_mismatch":
      return "expected section did not match"

    case "private_api_exception":
      return "private API exception"

    case "denied":
      return "scope refused"

    case "timeout":
      return "worker timed out" + interval + "; read unknown"

    case "read_busy":
      return "section reading busy; read unknown"

    default:
      return nil
    }
  }

  private static func transportPhrase(for reason: String, interval: String) -> String {
    switch reason {
    case "worker_unavailable":
      return "worker result unavailable; read unknown"

    case "spawn_unavailable":
      return "worker launch unavailable; read unknown"

    case "input_unavailable":
      return "worker input unavailable; read unknown"

    case "request_binding_unverified":
      return "worker request binding unverified; read unknown"

    case "build_binding_unverified":
      return "worker build binding unverified; read unknown"

    case "helper_identity_unverified":
      return "worker file identity unverified" + interval + "; read unknown"

    case "spawn_failed":
      return "worker launch failed; read unknown"

    case "pipe_setup_failed":
      return "worker channel setup failed; read unknown"

    case "write_failed":
      return "worker write failed; read unknown"

    case "read_failed":
      return "worker read failed; read unknown"

    case "output_too_large":
      return "reply too large; read unknown"

    case "output_undecodable":
      return "reply not readable; read unknown"

    case "labels_too_large":
      return "label names too large; read unknown"

    case "sections_too_large":
      return "section labels too large; read unknown"

    case "sections_bound_exceeded":
      return "list reminder limit exceeded; read unknown"

    case "exact_object_name":
      return "section label read"

    case "exact_object_candidate":
      return "candidate section matched"

    case "fixture":
      return "synthetic fixture"

    default:
      return "unrecognized result; read unknown"
    }
  }
}

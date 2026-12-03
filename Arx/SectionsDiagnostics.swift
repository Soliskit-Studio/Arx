import Darwin
import Foundation

// Closed vocabulary for every reason shown or mapped at the display boundary.
nonisolated internal enum SectionsDiagnostics {

  // Closed vocabulary at the final display/copy boundary. Never echo worker text.
  nonisolated internal static func diagnosticReason(
    _ reason: String, stage: String? = nil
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
    return switch reason {
    case "existing_permission_unavailable":
      "existing permission unavailable"

    case "label_bound_exceeded":
      "label limit exceeded"

    case "labels_unverified":
      "labels unverified"

    case "selection_unavailable":
      "selection unavailable"

    case "selection_timeout":
      "selection timed out"

    case "selection_not_exactly_one":
      "expected one reminder"

    case "identity_unverified":
      "object binding unverified"

    case "identity_list_unverified":
      "list identity unverified"

    case "identity_source_unverified":
      "account identity unverified"

    case "identity_title_unverified":
      "title identity unverified"

    case "private_framework_unavailable":
      "private framework unavailable"

    case "membership_api_unavailable":
      "membership API unavailable"

    case "membership_unverified":
      "membership unverified"

    case "membership_nil_no_error":
      "membership unverified (empty result, no error)"

    case "membership_none_3009":
      "membership unverified (provider code -3009)"

    case "membership_error":
      "membership unverified (lookup error)"

    case "store_unavailable":
      "private store unavailable"

    case "view_init_unavailable":
      "section view unavailable"

    case "fetch_selector_unavailable":
      "membership lookup unavailable"

    case "id_construction_unavailable":
      "membership identifier construction unavailable"

    case "membership_section_identity":
      "membership unverified (section identity)"

    case "membership_unnamed":
      "membership unverified (section unnamed)"

    case "section_name_mismatch":
      "expected section did not match"

    case "private_api_exception":
      "private API exception"

    case "denied":
      "scope refused"

    case "timeout":
      "worker timed out" + interval + "; read unknown"

    case "read_busy":
      "section reading busy; read unknown"

    case "worker_unavailable":
      "worker result unavailable; read unknown"

    case "spawn_unavailable":
      "worker launch unavailable; read unknown"

    case "input_unavailable":
      "worker input unavailable; read unknown"

    case "request_binding_unverified":
      "worker request binding unverified; read unknown"

    case "build_binding_unverified":
      "worker build binding unverified; read unknown"

    case "helper_identity_unverified":
      "worker file identity unverified" + interval + "; read unknown"

    case "spawn_failed":
      "worker launch failed; read unknown"

    case "pipe_setup_failed":
      "worker channel setup failed; read unknown"

    case "write_failed":
      "worker write failed; read unknown"

    case "read_failed":
      "worker read failed; read unknown"

    case "output_too_large":
      "reply too large; read unknown"

    case "output_undecodable":
      "reply not readable; read unknown"

    case "labels_too_large":
      "label names too large; read unknown"

    case "sections_too_large":
      "section labels too large; read unknown"

    case "sections_bound_exceeded":
      "list reminder limit exceeded; read unknown"

    case "exact_object_name":
      "section label read"

    case "exact_object_candidate":
      "candidate section matched"

    case "fixture":
      "synthetic fixture"

    default:
      "unrecognized result; read unknown"
    }
  }
}

import CryptoKit
import Darwin
import Foundation

nonisolated private let asciiDigitFirst: UInt8 = 48  // '0'
nonisolated private let asciiDigitLast: UInt8 = 57  // '9'
nonisolated private let asciiLowerHexFirst: UInt8 = 97  // 'a'
nonisolated private let asciiLowerHexLast: UInt8 = 102  // 'f'
nonisolated private let maxHelperFileBytes: Int = 16_777_216  // 16 MiB.
nonisolated private let fileReadBufferSize: Int = 65_536  // 64 KiB.

nonisolated private func isLowerHexByte(_ byte: UInt8) -> Bool {
  (asciiDigitFirst...asciiDigitLast).contains(byte)
    || (asciiLowerHexFirst...asciiLowerHexLast).contains(byte)
}

// The file hash identifies
// bytes observed at the embedded-helper path, not the image the kernel ran.
nonisolated internal struct SectionsBuildAttribution: Sendable {

  internal static func lowercaseHex(_ value: String, count: Int) -> Bool {
    value.utf8.count == count && value.utf8.allSatisfy(isLowerHexByte)
  }

  internal static func helperDigest(_ helper: URL, deadline: UInt64) throws -> String {
    let bytes: Data = try boundedFile(helper, maximum: maxHelperFileBytes, deadline: deadline)
    guard DispatchTime.now().uptimeNanoseconds < deadline else {
      throw AttributionFailure.unverified
    }
    let digest: String = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    guard DispatchTime.now().uptimeNanoseconds < deadline else {
      throw AttributionFailure.unverified
    }
    return digest
  }

  // Byte and admission/time checks, not cancellation of an in-flight read.
  // All paths come from the app bundle, never the helper's JSON response.
  private static func boundedFile(_ url: URL, maximum: Int, deadline: UInt64) throws -> Data {
    let descriptor: Int32 = open(url.path, O_RDONLY | O_NOFOLLOW)
    guard descriptor >= 0 else { throw AttributionFailure.unverified }
    defer { close(descriptor) }
    var initial: stat = stat()
    guard fstat(descriptor, &initial) == 0,
      initial.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
      initial.st_size >= 0, initial.st_size <= maximum
    else { throw AttributionFailure.unverified }
    var result: Data = Data()
    var buffer: [UInt8] = [UInt8](repeating: 0, count: fileReadBufferSize)
    while true {
      guard DispatchTime.now().uptimeNanoseconds < deadline else {
        throw AttributionFailure.unverified
      }
      let count: Int = read(descriptor, &buffer, min(buffer.count, maximum + 1 - result.count))
      guard count >= 0 else { throw AttributionFailure.unverified }
      if count == 0 { break }
      result.append(contentsOf: buffer.prefix(count))
      guard result.count <= maximum else { throw AttributionFailure.unverified }
    }
    var final: stat = stat()
    guard fstat(descriptor, &final) == 0,
      initial.st_dev == final.st_dev, initial.st_ino == final.st_ino,
      initial.st_size == final.st_size,
      initial.st_mtimespec.tv_sec == final.st_mtimespec.tv_sec,
      initial.st_mtimespec.tv_nsec == final.st_mtimespec.tv_nsec,
      initial.st_ctimespec.tv_sec == final.st_ctimespec.tv_sec,
      initial.st_ctimespec.tv_nsec == final.st_ctimespec.tv_nsec,
      result.count == Int(final.st_size)
    else { throw AttributionFailure.unverified }
    return result
  }

  internal enum AttributionFailure: Error { case unverified }
}

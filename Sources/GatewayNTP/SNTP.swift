import Foundation

enum SNTP {
  static func response(to request: [UInt8], received: Date, sent: Date) -> [UInt8]? {
    guard request.count == 48, request[0] & 7 == 3 else { return nil }
    let version = (request[0] >> 3) & 7
    guard version == 3 || version == 4 else { return nil }

    // macOSの時計をローカルの基準時計として配信する。
    var reply = [UInt8](repeating: 0, count: 48)
    reply[0] = version << 3 | 4
    reply[1] = 1
    reply[2] = request[2]
    reply[3] = UInt8(bitPattern: -10)
    reply[12...15] = ArraySlice("LOCL".utf8)
    reply[16..<24] = timestamp(received)
    reply[24..<32] = request[40..<48]
    reply[32..<40] = timestamp(received)
    reply[40..<48] = timestamp(sent)
    return reply
  }

  private static func timestamp(_ date: Date) -> ArraySlice<UInt8> {
    let unix = date.timeIntervalSince1970
    let whole = floor(unix)
    let seconds = UInt32(truncatingIfNeeded: Int64(whole) + 2_208_988_800)
    let fraction = UInt64((unix - whole) * 4_294_967_296)
    return withUnsafeBytes(of: (UInt64(seconds) << 32 | fraction).bigEndian) { ArraySlice($0) }
  }
}

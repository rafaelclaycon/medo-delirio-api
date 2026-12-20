//
//  ContentHubFileURL.swift
//  medo-delirio-api
//

import Vapor

/// The short-lived URL an item's audio file is served from:
/// `/api/v4/content-hub/files/<id>.<mp3 or m4a>?expires=<unix seconds>&signature=<hex>`.
///
/// The app asks for one with its subscriber credentials, then hands it to AVPlayer or a
/// download task as is. Neither has to attach a header, and a URL that leaks stops working
/// once it expires. The signature is an HMAC of the file name and the expiry, so neither
/// can be changed without the key.
enum ContentHubFileURL {

    static func fileName(for id: UUID, format: ContentHubItem.FileFormat) -> String {
        "\(id.uuidString).\(format.fileExtension)"
    }

    static func path(for id: UUID, format: ContentHubItem.FileFormat, expires: Int, key: SymmetricKey) -> String {
        let name = fileName(for: id, format: format)
        return "/api/v4/content-hub/files/\(name)?expires=\(expires)&signature=\(signature(fileName: name, expires: expires, key: key))"
    }

    static func signature(fileName: String, expires: Int, key: SymmetricKey) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data("\(fileName):\(expires)".utf8), using: key)
        return code.map { String(format: "%02x", $0) }.joined()
    }

    /// Whether `signature` is right for this file and expiry, and the expiry hasn't passed.
    static func isValid(fileName: String, expires: Int, signature: String, key: SymmetricKey, now: Date = Date()) -> Bool {
        guard expires > Int(now.timeIntervalSince1970),
              let given = Data(hex: signature) else {
            return false
        }
        // `isValidAuthenticationCode` compares in constant time.
        return HMAC<SHA256>.isValidAuthenticationCode(given, authenticating: Data("\(fileName):\(expires)".utf8), using: key)
    }
}

private extension Data {

    /// Nil unless `hex` is an even number of hex digits.
    init?(hex: String) {
        guard hex.count.isMultiple(of: 2) else {
            return nil
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}

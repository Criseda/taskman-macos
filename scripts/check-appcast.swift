// SPDX-License-Identifier: GPL-3.0-only
// Checks a signed list of versions as an installed TaskMan does, with the public key only (scripts/publish.sh).
// Usage: swift scripts/check-appcast.swift <appcast.xml> <zip> <version> <the zip's address> <public key>
import CryptoKit
import Foundation

func fail(_ problem: String) -> Never {
    FileHandle.standardError.write(Data("check-appcast: \(problem)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 5 else { fail("needs five arguments") }
let (list, zip) = (try Data(contentsOf: URL(filePath: arguments[1])), try Data(contentsOf: URL(filePath: arguments[2])))
let (version, address) = (arguments[3], arguments[4])
guard let keyData = Data(base64Encoded: arguments[5]),
    let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
else { fail("the public key is not one") }

func isSigned(_ data: Data, _ signature: String?) -> Bool {
    guard let signature, let bytes = Data(base64Encoded: signature) else { return false }
    return key.isValidSignature(bytes, for: data)
}

// Sparkle signs the list up to a comment at its end, which holds the signature.
guard let block = list.range(of: Data("<!-- sparkle-signatures:\n".utf8), options: .backwards) else {
    fail("the list is not signed")
}
let lines = String(decoding: list[block.upperBound...], as: UTF8.self).split(separator: "\n")
let listSignature = lines.first { $0.hasPrefix("edSignature:") }?.dropFirst("edSignature:".count)
guard isSigned(list[..<block.lowerBound], listSignature?.trimmingCharacters(in: .whitespaces)) else {
    fail("the list's signature is not from the key in Info.plist")
}

let items = try XMLDocument(data: list).nodes(forXPath: "/rss/channel/item").compactMap { $0 as? XMLElement }
guard items.count == 1, let item = items.first else { fail("the list has \(items.count) versions, not one") }
let listed = item.elements(forName: "sparkle:version").first?.stringValue
guard listed == version else { fail("the list has version \(listed ?? "none"), not \(version)") }
guard let enclosure = item.elements(forName: "enclosure").first else { fail("the list names no zip") }
func attribute(_ name: String) -> String? { enclosure.attribute(forName: name)?.stringValue }
guard attribute("url") == address else { fail("the zip's address is \(attribute("url") ?? "missing")") }
guard attribute("length") == String(zip.count) else { fail("the zip's size is wrong") }
guard isSigned(zip, attribute("sparkle:edSignature")) else {
    fail("the zip's signature is not from the key in Info.plist")
}

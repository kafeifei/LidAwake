import CryptoKit
import Foundation

private let sparkleNamespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"

private struct AppcastVerificationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func sparkleElements(named localName: String, in parent: XMLElement) -> [XMLElement] {
    let namespaced = parent.elements(forLocalName: localName, uri: sparkleNamespace)
    if !namespaced.isEmpty {
        return namespaced
    }
    return parent.elements(forName: "sparkle:\(localName)")
}

private func sparkleText(named localName: String, in parent: XMLElement) -> String? {
    sparkleElements(named: localName, in: parent)
        .first?
        .stringValue?
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func sparkleAttribute(named localName: String, on element: XMLElement) -> String? {
    if let attr = element.attribute(forLocalName: localName, uri: sparkleNamespace)?.stringValue {
        return attr
    }
    return element.attribute(forName: "sparkle:\(localName)")?.stringValue
}

private func verifyAppcast(
    appcastURL: URL,
    archiveURL: URL,
    infoPlistURL: URL,
    expectedVersion: String,
    expectedBuildNumber: String,
    expectedMinAutoupdateVersion: String,
    expectedDownloadURLPrefix: String
) throws {
    let plistData = try Data(contentsOf: infoPlistURL)
    guard let plist = try PropertyListSerialization.propertyList(
        from: plistData,
        options: [],
        format: nil
    ) as? [String: Any],
    let publicKeyBase64 = plist["SUPublicEDKey"] as? String,
    !publicKeyBase64.isEmpty,
    let publicKeyData = Data(base64Encoded: publicKeyBase64),
    publicKeyData.count == 32 else {
        throw AppcastVerificationError(message: "Invalid or missing SUPublicEDKey in \(infoPlistURL.path)")
    }

    let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData)
    let archiveData = try Data(contentsOf: archiveURL)
    let document = try XMLDocument(contentsOf: appcastURL, options: [.nodePreserveWhitespace])

    guard let root = document.rootElement(),
          let channel = root.elements(forName: "channel").first else {
        throw AppcastVerificationError(message: "appcast.xml is missing <channel>")
    }

    let items = channel.elements(forName: "item")
    guard items.count == 1, let item = items.first else {
        throw AppcastVerificationError(message: "Expected exactly 1 <item> in appcast.xml, found \(items.count)")
    }

    let version = sparkleText(named: "version", in: item)
    guard version == expectedBuildNumber else {
        throw AppcastVerificationError(
            message: "Expected sparkle:version '\(expectedBuildNumber)', got '\(version ?? "<nil>")'"
        )
    }

    let shortVersion = sparkleText(named: "shortVersionString", in: item)
    guard shortVersion == expectedVersion else {
        throw AppcastVerificationError(
            message: "Expected sparkle:shortVersionString '\(expectedVersion)', got '\(shortVersion ?? "<nil>")'"
        )
    }

    let minAutoupdate = sparkleText(named: "minimumAutoupdateVersion", in: item)
    guard minAutoupdate == expectedMinAutoupdateVersion else {
        throw AppcastVerificationError(
            message: "Expected sparkle:minimumAutoupdateVersion '\(expectedMinAutoupdateVersion)', got '\(minAutoupdate ?? "<nil>")'"
        )
    }

    let ignoreSkipped = sparkleText(named: "ignoreSkippedUpgradesBelowVersion", in: item)
    guard ignoreSkipped == expectedBuildNumber else {
        throw AppcastVerificationError(
            message: "Expected sparkle:ignoreSkippedUpgradesBelowVersion '\(expectedBuildNumber)', got '\(ignoreSkipped ?? "<nil>")'"
        )
    }

    guard let fullNotes = sparkleText(named: "fullReleaseNotesLink", in: item),
          fullNotes.hasPrefix("https://") else {
        throw AppcastVerificationError(message: "Expected https:// sparkle:fullReleaseNotesLink in appcast.xml")
    }

    guard let enclosure = item.elements(forName: "enclosure").first else {
        throw AppcastVerificationError(message: "appcast.xml item is missing <enclosure>")
    }

    guard expectedDownloadURLPrefix.hasPrefix("https://"),
          expectedDownloadURLPrefix.hasSuffix("/") else {
        throw AppcastVerificationError(
            message: "Expected download URL prefix must start with https:// and end with '/': \(expectedDownloadURLPrefix)"
        )
    }
    let expectedEnclosureURL = expectedDownloadURLPrefix + archiveURL.lastPathComponent
    guard let enclosureURL = enclosure.attribute(forName: "url")?.stringValue,
          enclosureURL == expectedEnclosureURL else {
        throw AppcastVerificationError(
            message: "Expected enclosure url '\(expectedEnclosureURL)', got '\(enclosure.attribute(forName: "url")?.stringValue ?? "<nil>")'"
        )
    }

    guard let lengthString = enclosure.attribute(forName: "length")?.stringValue,
          let length = Int(lengthString),
          length == archiveData.count else {
        throw AppcastVerificationError(message: "Enclosure length does not match archive byte count (\(archiveData.count))")
    }

    guard let signatureBase64 = sparkleAttribute(named: "edSignature", on: enclosure),
          !signatureBase64.isEmpty,
          let signature = Data(base64Encoded: signatureBase64) else {
        throw AppcastVerificationError(message: "Missing or invalid sparkle:edSignature attribute on <enclosure>")
    }

    guard publicKey.isValidSignature(signature, for: archiveData) else {
        throw AppcastVerificationError(message: "sparkle:edSignature failed Ed25519 verification against SUPublicEDKey")
    }
}

private func expectFailure(_ label: String, _ block: () throws -> Void) throws {
    do {
        try block()
    } catch {
        return
    }
    throw AppcastVerificationError(message: "Self-test expected failure for: \(label)")
}

private func runSelfTest() throws {
    let fileManager = FileManager.default
    let tempDir = fileManager.temporaryDirectory.appendingPathComponent("verify-appcast-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: tempDir) }

    let privateKey = Curve25519.Signing.PrivateKey()
    let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
    let archiveData = Data("lidawake-test-archive".utf8)
    let signatureBase64 = try privateKey.signature(for: archiveData).base64EncodedString()

    let version = "0.3.2"
    let buildNumber = "0.3.2"
    let minAutoupdate = "0.2.0"
    let downloadURLPrefix = "https://lidawake.kaye.fly/releases/v\(version)/"
    let archiveURL = tempDir.appendingPathComponent("LidAwake-\(version).zip")
    let infoPlistURL = tempDir.appendingPathComponent("Info.plist")
    let appcastURL = tempDir.appendingPathComponent("appcast.xml")

    try archiveData.write(to: archiveURL)
    let plistData = try PropertyListSerialization.data(
        fromPropertyList: ["SUPublicEDKey": publicKeyBase64],
        format: .xml,
        options: 0
    )
    try plistData.write(to: infoPlistURL)

    func makeXML(
        sparkleVersion: String = buildNumber,
        minAutoupdateVersion: String? = minAutoupdate,
        length: Int = archiveData.count,
        signature: String = signatureBase64,
        enclosureURL: String = downloadURLPrefix + "LidAwake-\(version).zip"
    ) -> String {
        let minTag = minAutoupdateVersion.map {
            "<sparkle:minimumAutoupdateVersion>\($0)</sparkle:minimumAutoupdateVersion>"
        } ?? ""
        return """
        <?xml version="1.0" standalone="yes"?>
        <rss xmlns:sparkle="\(sparkleNamespace)" version="2.0">
          <channel>
            <title>LidAwake</title>
            <item>
              <title>\(version)</title>
              <sparkle:fullReleaseNotesLink>https://github.com/kafeifei/LidAwake/releases</sparkle:fullReleaseNotesLink>
              \(minTag)
              <sparkle:ignoreSkippedUpgradesBelowVersion>\(buildNumber)</sparkle:ignoreSkippedUpgradesBelowVersion>
              <sparkle:version>\(sparkleVersion)</sparkle:version>
              <sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
              <enclosure url="\(enclosureURL)" length="\(length)" type="application/octet-stream" sparkle:edSignature="\(signature)"/>
            </item>
          </channel>
        </rss>
        """
    }

    try Data(makeXML().utf8).write(to: appcastURL)
    try verifyAppcast(
        appcastURL: appcastURL,
        archiveURL: archiveURL,
        infoPlistURL: infoPlistURL,
        expectedVersion: version,
        expectedBuildNumber: buildNumber,
        expectedMinAutoupdateVersion: minAutoupdate,
        expectedDownloadURLPrefix: downloadURLPrefix
    )

    let tamperedSig = Data(repeating: 0, count: 64).base64EncodedString()
    try Data(makeXML(signature: tamperedSig).utf8).write(to: appcastURL)
    try expectFailure("tampered signature") {
        try verifyAppcast(
            appcastURL: appcastURL,
            archiveURL: archiveURL,
            infoPlistURL: infoPlistURL,
            expectedVersion: version,
            expectedBuildNumber: buildNumber,
            expectedMinAutoupdateVersion: minAutoupdate,
            expectedDownloadURLPrefix: downloadURLPrefix
        )
    }

    try Data(makeXML(length: archiveData.count + 1).utf8).write(to: appcastURL)
    try expectFailure("wrong length") {
        try verifyAppcast(
            appcastURL: appcastURL,
            archiveURL: archiveURL,
            infoPlistURL: infoPlistURL,
            expectedVersion: version,
            expectedBuildNumber: buildNumber,
            expectedMinAutoupdateVersion: minAutoupdate,
            expectedDownloadURLPrefix: downloadURLPrefix
        )
    }

    try Data(makeXML(sparkleVersion: "0.3.1").utf8).write(to: appcastURL)
    try expectFailure("wrong version") {
        try verifyAppcast(
            appcastURL: appcastURL,
            archiveURL: archiveURL,
            infoPlistURL: infoPlistURL,
            expectedVersion: version,
            expectedBuildNumber: buildNumber,
            expectedMinAutoupdateVersion: minAutoupdate,
            expectedDownloadURLPrefix: downloadURLPrefix
        )
    }

    try Data(makeXML(minAutoupdateVersion: nil).utf8).write(to: appcastURL)
    try expectFailure("missing minimumAutoupdateVersion") {
        try verifyAppcast(
            appcastURL: appcastURL,
            archiveURL: archiveURL,
            infoPlistURL: infoPlistURL,
            expectedVersion: version,
            expectedBuildNumber: buildNumber,
            expectedMinAutoupdateVersion: minAutoupdate,
            expectedDownloadURLPrefix: downloadURLPrefix
        )
    }

    try Data(makeXML(enclosureURL: "https://github.com/kafeifei/LidAwake/releases/download/v\(version)/LidAwake-\(version).zip").utf8).write(to: appcastURL)
    try expectFailure("wrong enclosure host") {
        try verifyAppcast(
            appcastURL: appcastURL,
            archiveURL: archiveURL,
            infoPlistURL: infoPlistURL,
            expectedVersion: version,
            expectedBuildNumber: buildNumber,
            expectedMinAutoupdateVersion: minAutoupdate,
            expectedDownloadURLPrefix: downloadURLPrefix
        )
    }

    print("verify-appcast self-test passed.")
}

private func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--self-test"] {
        try runSelfTest()
        return
    }
    guard args.count == 6 || args.count == 7 else {
        throw AppcastVerificationError(
            message: "Usage: verify-appcast [--self-test | <appcast.xml> <archive.zip> <Info.plist> <version> <build-number> <min-autoupdate-version> [download-url-prefix]]"
        )
    }
    let downloadURLPrefix = args.count == 7 ? args[6] : "https://lidawake.kaye.fly/releases/v\(args[3])/"
    try verifyAppcast(
        appcastURL: URL(fileURLWithPath: args[0]),
        archiveURL: URL(fileURLWithPath: args[1]),
        infoPlistURL: URL(fileURLWithPath: args[2]),
        expectedVersion: args[3],
        expectedBuildNumber: args[4],
        expectedMinAutoupdateVersion: args[5],
        expectedDownloadURLPrefix: downloadURLPrefix
    )
    print("appcast.xml verified: \(args[0])")
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}

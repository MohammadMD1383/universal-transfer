import Contacts
import ContactsUI
import CoreNFC
import Flutter
import NetworkExtension
import UIKit
import UniformTypeIdentifiers

/// The iPhone side of lib/platform.dart.
final class NativeBridge: NSObject, FlutterStreamHandler {
  static let shared = NativeBridge()

  private var sink: FlutterEventSink?
  private var waitingItems: [[String: Any]] = []
  private lazy var direct = PeerToPeer { [weak self] e in self?.send(e) }
  private lazy var nfc = NfcReader { [weak self] e in self?.send(e) }
  private let permissions = Permissions()
  private var joined: String?
  private var awake = 0
  private var background = UIBackgroundTaskIdentifier.invalid
  private var folderReply: FlutterResult?
  private var contactReply: FlutterResult?
  private var folders: [URL] = []
  private var open: [Int: FileHandle] = [:]
  private var nextId = 0
  private let io = DispatchQueue(label: "files", qos: .userInitiated)

  func register(_ messenger: FlutterBinaryMessenger) {
    FlutterEventChannel(name: "universal_transfer/events", binaryMessenger: messenger).setStreamHandler(self)
    FlutterMethodChannel(name: "universal_transfer/native", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] c, r in self?.handle(c, r) }
  }

  func onListen(withArguments _: Any?, eventSink: @escaping FlutterEventSink) -> FlutterError? {
    sink = eventSink
    return nil
  }

  func onCancel(withArguments _: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  private func send(_ e: [String: Any]) {
    DispatchQueue.main.async { self.sink?(e) }
  }

  private func fail(_ message: String) -> FlutterError {
    FlutterError(code: "failed", message: message, details: nil)
  }

  private func handle(_ c: FlutterMethodCall, _ r: @escaping FlutterResult) {
    let a = c.arguments as? [String: Any] ?? [:]
    switch c.method {
    case "caps":
      r(["joinWifi": true, "nfcRead": NFCTagReaderSession.readingAvailable, "appleP2p": true, "contacts": true])
    case "permissions": r(permissions.list())
    case "askPermission": permissions.ask(a["id"] as! String) { r($0) }
    case "permissionSettings":
      UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
      r(nil)
    case "p2pStart":
      direct.start(id: a["id"] as! String, name: a["name"] as! String, os: a["os"] as! String,
                   port: a["port"] as! Int, visible: a["visible"] as! Bool)
      r(nil)
    case "joinWifi": join(a["ssid"] as! String, a["pass"] as! String, once: true, r)
    case "saveWifi": join(a["ssid"] as! String, a["pass"] as! String, once: false, r)
    case "stopWifi":
      if let s = joined { NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: s) }
      joined = nil
      r(nil)
    case "nfcReader":
      (a["on"] as! Bool) ? nfc.start() : nfc.stop()
      r(nil)
    case "nfcSend":
      nfc.send((a["data"] as! FlutterStandardTypedData).data) { d, e in
        DispatchQueue.main.async {
          if let d { r(FlutterStandardTypedData(bytes: d)) } else { r(self.fail(e ?? "The phones moved apart")) }
        }
      }
    case "nfcCard": r(nil) // Apple keeps answering as a card for itself.
    case "pickFolder": pickFolder(r)
    case "pickContact": pickContact(r)
    case "copySecret":
      // Stays on this device and leaves the clipboard by itself.
      UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: a["text"] as! String]],
                                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(45)])
      r(nil)
    case "openContent": openContent(a["uri"] as! String, (a["start"] as! NSNumber).uint64Value, r)
    case "readContent":
      let id = a["id"] as! Int, n = a["n"] as! Int
      io.async {
        do {
          let d = try self.open[id]?.read(upToCount: n) ?? Data()
          DispatchQueue.main.async { r(FlutterStandardTypedData(bytes: d)) }
        } catch {
          DispatchQueue.main.async { r(self.fail(error.localizedDescription)) }
        }
      }
    case "closeContent":
      let id = a["id"] as! Int
      io.async {
        try? self.open.removeValue(forKey: id)?.close()
        DispatchQueue.main.async { r(nil) }
      }
    case "takeShared":
      r(waitingItems)
      waitingItems = []
    case "keepAwake":
      keepAwake(a["on"] as! Bool)
      r(nil)
    case "multicast": r(nil) // Needs a permission from Apple, so Bonjour is used instead.
    case "openLink":
      guard let u = URL(string: a["url"] as! String), ["http", "https"].contains(u.scheme ?? "") else {
        return r(fail("This is not a web link"))
      }
      UIApplication.shared.open(u) { ok in r(ok ? nil : self.fail("This link could not be opened")) }
    default: r(FlutterMethodNotImplemented)
    }
  }

  // MARK: Wi-Fi

  /// iOS asks the person each time. An app cannot create a network here.
  private func join(_ ssid: String, _ pass: String, once: Bool, _ r: @escaping FlutterResult) {
    let c = pass.isEmpty
      ? NEHotspotConfiguration(ssid: ssid)
      : NEHotspotConfiguration(ssid: ssid, passphrase: pass, isWEP: false)
    c.joinOnce = once
    NEHotspotConfigurationManager.shared.apply(c) { e in
      DispatchQueue.main.async {
        if let e = e as NSError?, !(e.domain == NEHotspotConfigurationErrorDomain
          && e.code == NEHotspotConfigurationError.alreadyAssociated.rawValue) {
          return r(self.fail("The network was not joined: \(e.localizedDescription)"))
        }
        if once { self.joined = ssid }
        r(nil)
      }
    }
  }

  // MARK: Staying alive

  /// iOS gives an app that leaves the screen a short extra time, no more. An
  /// interrupted transfer continues when the app is opened again.
  private func keepAwake(_ on: Bool) {
    awake = max(0, awake + (on ? 1 : -1))
    let app = UIApplication.shared
    app.isIdleTimerDisabled = awake > 0
    if awake > 0, background == .invalid {
      background = app.beginBackgroundTask { [weak self] in self?.endBackground() }
    } else if awake == 0 {
      endBackground()
    }
  }

  private func endBackground() {
    guard background != .invalid else { return }
    UIApplication.shared.endBackgroundTask(background)
    background = .invalid
  }

  // MARK: Files

  private func item(_ u: URL, _ name: String) -> [String: Any]? {
    guard let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]) else { return nil }
    var m: [String: Any] = ["name": name, "uri": u.absoluteString, "size": v.fileSize ?? 0, "dir": v.isDirectory ?? false]
    if let d = v.contentModificationDate { m["modified"] = Int(d.timeIntervalSince1970 * 1000) }
    return m
  }

  private var top: UIViewController? {
    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
  }

  private func pickContact(_ r: @escaping FlutterResult) {
    guard let top else { return r(nil) }
    contactReply?(nil)
    contactReply = r
    // Apple's own list, which hands over the chosen contact and nothing else.
    let p = CNContactPickerViewController()
    p.delegate = self
    top.present(p, animated: true)
  }

  private func pickFolder(_ r: @escaping FlutterResult) {
    guard let top else { return r([[String: Any]]()) }
    folderReply?([[String: Any]]())
    folderReply = r
    let p = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    p.delegate = self
    top.present(p, animated: true)
  }

  private func openContent(_ uri: String, _ start: UInt64, _ r: @escaping FlutterResult) {
    guard let u = URL(string: uri), u.isFileURL else { return r(fail("A file could not be opened")) }
    nextId += 1
    let id = nextId
    io.async {
      do {
        let h = try FileHandle(forReadingFrom: u)
        try h.seek(toOffset: start)
        self.open[id] = h
        DispatchQueue.main.async { r(id) }
      } catch {
        DispatchQueue.main.async { r(self.fail(error.localizedDescription)) }
      }
    }
  }

  /// Files another app opened in this one, from its share sheet.
  func opened(_ urls: [URL]) {
    let l = urls.filter(\.isFileURL).compactMap { u -> [String: Any]? in
      if u.startAccessingSecurityScopedResource() { folders.append(u) }
      return item(u, u.lastPathComponent)
    }
    guard !l.isEmpty else { return }
    if sink != nil { send(["e": "shared", "items": l]) } else { waitingItems += l }
  }
}

extension NativeBridge: UIDocumentPickerDelegate {
  func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
    folderReply?([[String: Any]]())
    folderReply = nil
  }

  func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let r = folderReply else { return }
    folderReply = nil
    guard let root = urls.first else { return r([[String: Any]]()) }
    // Kept until the app closes: files are read when they are sent.
    if root.startAccessingSecurityScopedResource() { folders.append(root) }
    io.async {
      let base = root.standardizedFileURL.pathComponents.count
      var out: [[String: Any]] = [["name": root.lastPathComponent, "uri": root.absoluteString, "dir": true]]
      let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
      let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys)
      while let u = e?.nextObject() as? URL {
        let rel = u.standardizedFileURL.pathComponents.dropFirst(base).joined(separator: "/")
        if let i = self.item(u, "\(root.lastPathComponent)/\(rel)") { out.append(i) }
      }
      DispatchQueue.main.async { r(out) }
    }
  }
}

extension NativeBridge: CNContactPickerDelegate {
  func contactPickerDidCancel(_: CNContactPickerViewController) {
    contactReply?(nil)
    contactReply = nil
  }

  func contactPicker(_: CNContactPickerViewController, didSelect c: CNContact) {
    let name = CNContactFormatter.string(from: c, style: .fullName) ?? "Contact"
    contactReply?(["name": name, "card": card(c, name)])
    contactReply = nil
  }

  private func card(_ c: CNContact, _ name: String) -> String {
    // Asking for a detail that was not handed over would end the app.
    if c.areKeysAvailable([CNContactVCardSerialization.descriptorForRequiredKeys()]),
       let d = try? CNContactVCardSerialization.data(with: [c]), let s = String(data: d, encoding: .utf8) {
      return s
    }
    func e(_ s: String) -> String {
      s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
        .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: "\n", with: " ")
    }
    var out = ["BEGIN:VCARD", "VERSION:3.0", "N:;\(e(name));;;", "FN:\(e(name))"]
    if c.isKeyAvailable(CNContactPhoneNumbersKey) { out += c.phoneNumbers.map { "TEL;TYPE=CELL:\(e($0.value.stringValue))" } }
    if c.isKeyAvailable(CNContactEmailAddressesKey) { out += c.emailAddresses.map { "EMAIL:\(e($0.value as String))" } }
    return (out + ["END:VCARD", ""]).joined(separator: "\r\n")
  }
}

/// Reads an Android phone that answers as a card.
final class NfcReader: NSObject, NFCTagReaderSessionDelegate {
  private let event: ([String: Any]) -> Void
  private var session: NFCTagReaderSession?
  private var tag: NFCISO7816Tag?

  init(event: @escaping ([String: Any]) -> Void) { self.event = event }

  func start() {
    session?.invalidate()
    tag = nil
    guard let s = NFCTagReaderSession(pollingOption: .iso14443, delegate: self) else {
      return event(["e": "nfcTag", "error": "This iPhone cannot read NFC"])
    }
    s.alertMessage = "Hold the top of this iPhone against the back of the Android phone."
    session = s
    s.begin()
  }

  func stop() {
    session?.invalidate()
    session = nil
    tag = nil
  }

  func send(_ apdu: Data, _ done: @escaping (Data?, String?) -> Void) {
    guard let tag, let a = NFCISO7816APDU(data: apdu) else { return done(nil, nil) }
    tag.sendCommand(apdu: a) { d, s1, s2, e in
      if let e { done(nil, e.localizedDescription) } else { done(d + Data([s1, s2]), nil) }
    }
  }

  func tagReaderSessionDidBecomeActive(_: NFCTagReaderSession) {}

  func tagReaderSession(_ s: NFCTagReaderSession, didInvalidateWithError error: Error) {
    guard s === session else { return }
    session = nil
    if tag == nil { event(["e": "nfcTag", "error": "No phone was touched"]) }
    tag = nil
  }

  func tagReaderSession(_ s: NFCTagReaderSession, didDetect tags: [NFCTag]) {
    guard let first = tags.first, case let .iso7816(t) = first else { return s.restartPolling() }
    s.connect(to: first) { [weak self] e in
      guard let self else { return }
      if e != nil { return s.restartPolling() }
      self.tag = t
      s.alertMessage = "Connected. Keep the phones together."
      self.event(["e": "nfcTag", "max": 250])
    }
  }
}

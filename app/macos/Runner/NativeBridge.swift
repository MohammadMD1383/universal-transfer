import Cocoa
import FlutterMacOS

/// The Mac side of lib/platform.dart. Most of what phones need native code
/// for, a Mac does with its command line tools.
final class NativeBridge: NSObject, FlutterStreamHandler {
  static let shared = NativeBridge()
  private var sink: FlutterEventSink?
  private lazy var direct = PeerToPeer { [weak self] e in
    DispatchQueue.main.async { self?.sink?(e) }
  }
  private var waiting: [[String: Any]] = []
  private let permissions = Permissions()
  private var awake = 0
  private var activity: NSObjectProtocol?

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

  /// Files opened with this app, or dropped on its icon.
  func opened(_ urls: [URL]) {
    let l = urls.filter(\.isFileURL).map { ["path": $0.path] as [String: Any] }
    guard !l.isEmpty else { return }
    if let sink { sink(["e": "shared", "items": l]) } else { waiting += l }
  }

  private func handle(_ c: FlutterMethodCall, _ r: @escaping FlutterResult) {
    let a = c.arguments as? [String: Any] ?? [:]
    switch c.method {
    case "caps": r(["appleP2p": true])
    case "permissions": r(permissions.list())
    case "askPermission": permissions.ask(a["id"] as! String) { r($0) }
    case "permissionSettings":
      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
      r(nil)
    case "p2pStart":
      direct.start(id: a["id"] as! String, name: a["name"] as! String, os: a["os"] as! String,
                   port: a["port"] as! Int, visible: a["visible"] as! Bool)
      r(nil)
    case "takeShared":
      r(waiting)
      waiting = []
    case "copySecret":
      // Clipboard histories leave out what carries this mark.
      let p = NSPasteboard.general
      p.clearContents()
      p.setString(a["text"] as! String, forType: .string)
      p.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
      r(nil)
    case "keepAwake":
      awake = max(0, awake + ((a["on"] as! Bool) ? 1 : -1))
      if awake > 0, activity == nil {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Transferring")
      } else if awake == 0, let x = activity {
        ProcessInfo.processInfo.endActivity(x)
        activity = nil
      }
      r(nil)
    case "multicast", "stopWifi": r(nil)
    default: r(FlutterMethodNotImplemented)
    }
  }
}

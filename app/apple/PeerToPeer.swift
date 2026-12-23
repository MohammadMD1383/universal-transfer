import Foundation
import Network

/// Lets two Apple devices reach each other with no Wi-Fi network at all, over
/// the direct link AirDrop uses. It only carries bytes: each connection is
/// passed on to the app's normal server, which does its own encryption.
final class PeerToPeer {
  private static let type = "_utransfer-p2p._tcp"
  private let queue = DispatchQueue(label: "peer-to-peer")
  private let send: ([String: Any]) -> Void
  private var listener: NWListener?
  private var browser: NWBrowser?
  private var doors: [String: NWListener] = [:]
  private var bridges: [ObjectIdentifier: Bridge] = [:]

  init(send: @escaping ([String: Any]) -> Void) { self.send = send }

  private static func direct() -> NWParameters {
    let p = NWParameters.tcp
    p.includePeerToPeer = true
    return p
  }

  func start(id: String, name: String, os: String, port: Int, visible: Bool) {
    queue.async { [self] in
      stopNow()
      if visible, let l = try? NWListener(using: Self.direct()) {
        let txt = NWTXTRecord(["id": id, "n": name, "o": os])
        l.service = NWListener.Service(name: String(id.prefix(16)), type: Self.type, txtRecord: txt)
        l.newConnectionHandler = { [weak self] far in
          let home = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!)
          self?.join(far, NWConnection(to: home, using: .tcp))
        }
        l.start(queue: queue)
        listener = l
      }
      let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.type, domain: nil), using: Self.direct())
      b.browseResultsChangedHandler = { [weak self] results, _ in self?.found(results, me: id) }
      b.start(queue: queue)
      browser = b
    }
  }

  func stop() { queue.async { self.stopNow() } }

  private func stopNow() {
    listener?.cancel()
    browser?.cancel()
    listener = nil
    browser = nil
    for (id, d) in doors {
      d.cancel()
      send(["e": "p2pLost", "id": id])
    }
    doors = [:]
  }

  private func found(_ results: Set<NWBrowser.Result>, me: String) {
    var seen = Set<String>()
    for r in results {
      guard case let .bonjour(txt) = r.metadata, let id = txt["id"], id != me else { continue }
      seen.insert(id)
      if doors[id] == nil { open(id, name: txt["n"] ?? "Apple device", os: txt["o"] ?? "", to: r.endpoint) }
    }
    for id in doors.keys where !seen.contains(id) {
      doors.removeValue(forKey: id)?.cancel()
      send(["e": "p2pLost", "id": id])
    }
  }

  /// A port on this device only. Connecting to it reaches the other device.
  private func open(_ id: String, name: String, os: String, to far: NWEndpoint) {
    let p = NWParameters.tcp
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    guard let l = try? NWListener(using: p) else { return }
    l.stateUpdateHandler = { [weak self, weak l] s in
      if case .ready = s, let port = l?.port {
        self?.send(["e": "p2pPeer", "id": id, "name": name, "os": os, "port": Int(port.rawValue)])
      }
    }
    l.newConnectionHandler = { [weak self] near in
      self?.join(near, NWConnection(to: far, using: Self.direct()))
    }
    l.start(queue: queue)
    doors[id] = l
  }

  private func join(_ a: NWConnection, _ b: NWConnection) {
    let bridge = Bridge(a, b)
    let key = ObjectIdentifier(bridge)
    bridges[key] = bridge
    bridge.start(queue: queue) { [weak self] in self?.bridges[key] = nil }
  }
}

/// Copies bytes both ways between two connections until either one ends.
private final class Bridge {
  private let a: NWConnection
  private let b: NWConnection
  private var open = 2
  private var done: (() -> Void)?

  init(_ a: NWConnection, _ b: NWConnection) {
    self.a = a
    self.b = b
  }

  func start(queue: DispatchQueue, done: @escaping () -> Void) {
    self.done = done
    for c in [a, b] {
      c.stateUpdateHandler = { [weak self] s in
        if case .failed = s { self?.end() }
      }
      c.start(queue: queue)
    }
    pump(a, b)
    pump(b, a)
  }

  private func pump(_ from: NWConnection, _ to: NWConnection) {
    from.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, last, error in
      guard let self else { return }
      if error != nil { return self.end() }
      // The next read waits for this write, so a slow side slows the other.
      to.send(content: data, contentContext: last ? .finalMessage : .defaultMessage, isComplete: last,
              completion: .contentProcessed { [weak self] e in
        guard let self else { return }
        if e != nil { return self.end() }
        if !last { return self.pump(from, to) }
        self.open -= 1
        if self.open == 0 { self.end() }
      })
    }
  }

  private func end() {
    guard let d = done else { return }
    done = nil
    a.cancel()
    b.cancel()
    d()
  }
}

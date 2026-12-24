import AVFoundation
import CoreBluetooth
import CoreLocation

/// What the app asks the person to allow, for the page that explains each one.
/// The local network is missing here: Apple asks for it by itself when it is
/// first used, and offers no way to look up the answer.
final class Permissions: NSObject, CBCentralManagerDelegate, CLLocationManagerDelegate {
  private var bluetooth: CBCentralManager?
  private var location: CLLocationManager?
  private var bluetoothReply: ((String) -> Void)?
  private var locationReply: ((String) -> Void)?

  func list() -> [[String: Any]] {
    ["bluetooth", "camera", "microphone", "location"].map { ["id": $0, "state": state($0)] }
  }

  /// Apple shows each question once. After a no, only the settings help.
  private func state(_ id: String) -> String {
    switch id {
    case "bluetooth":
      switch CBCentralManager.authorization {
      case .allowedAlways: return "allowed"
      case .notDetermined: return "ask"
      default: return "settings"
      }
    case "location":
      switch (location ?? CLLocationManager()).authorizationStatus {
      case .notDetermined: return "ask"
      case .denied, .restricted: return "settings"
      default: return "allowed"
      }
    default:
      switch AVCaptureDevice.authorizationStatus(for: id == "camera" ? .video : .audio) {
      case .authorized: return "allowed"
      case .notDetermined: return "ask"
      default: return "settings"
      }
    }
  }

  func ask(_ id: String, _ done: @escaping (String) -> Void) {
    guard state(id) == "ask" else { return done(state(id)) }
    switch id {
    case "bluetooth":
      bluetoothReply = done
      // Making one is what brings up the question.
      bluetooth = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    case "location":
      locationReply = done
      let l = CLLocationManager()
      location = l
      l.delegate = self
      l.requestWhenInUseAuthorization()
    default:
      AVCaptureDevice.requestAccess(for: id == "camera" ? .video : .audio) { _ in
        DispatchQueue.main.async { done(self.state(id)) }
      }
    }
  }

  func centralManagerDidUpdateState(_: CBCentralManager) {
    guard state("bluetooth") != "ask" else { return }
    bluetoothReply?(state("bluetooth"))
    bluetoothReply = nil
    bluetooth = nil
  }

  /// Also called once at the start, before the person has answered.
  func locationManagerDidChangeAuthorization(_: CLLocationManager) {
    guard state("location") != "ask" else { return }
    locationReply?(state("location"))
    locationReply = nil
  }
}

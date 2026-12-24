import 'dart:io';
import 'dart:math';

/// Temporary Wi-Fi on computers, through each system's own tool.
class DesktopWifi {
  static bool get canHost => Platform.isLinux || Platform.isWindows;
  static String? _joined;
  static bool _hosting = false;

  static String _random(int n) {
    const a = 'abcdefghjkmnpqrstuvwxyz23456789';
    final r = Random.secure();
    return List.generate(n, (_) => a[r.nextInt(a.length)]).join();
  }

  static Future<String> _run(String exe, List<String> args, {Map<String, String>? env}) async {
    final r = await Process.run(exe, args, environment: env);
    if (r.exitCode != 0) {
      final e = '${r.stderr}'.trim();
      throw Exception(e.isEmpty ? '$exe failed' : e.split('\n').first);
    }
    return '${r.stdout}';
  }

  /// Does nothing when Wi-Fi is on already.
  static Future<void> _radioOn() => _run('nmcli', ['radio', 'wifi', 'on']).then((_) {}, onError: (_) {});

  static Future<(String, String)> host() async {
    final ssid = 'Transfer-${_random(4)}', pass = _random(12);
    if (Platform.isLinux) {
      await _radioOn();
      await _run('nmcli', ['device', 'wifi', 'hotspot', 'con-name', 'universal-transfer', 'ssid', ssid, 'password', pass]);
    } else if (Platform.isWindows) {
      // Windows offers a hotspot only through its Mobile hotspot feature.
      await _run('powershell', ['-NoProfile', '-NonInteractive', '-Command', _winHotspot],
          env: {'UT_SSID': ssid, 'UT_PASS': pass, 'UT_ON': '1'});
    } else {
      throw UnsupportedError('macOS does not let apps create a Wi-Fi network');
    }
    _hosting = true;
    return (ssid, pass);
  }

  static Future<void> stop() async {
    if (_hosting) {
      _hosting = false;
      try {
        if (Platform.isLinux) await _run('nmcli', ['connection', 'delete', 'universal-transfer']);
        if (Platform.isWindows) {
          await _run('powershell', ['-NoProfile', '-NonInteractive', '-Command', _winHotspot],
              env: {'UT_SSID': '', 'UT_PASS': '', 'UT_ON': '0'});
        }
      } catch (_) {}
    }
    final j = _joined;
    _joined = null;
    if (j == null) return;
    try {
      if (Platform.isLinux) await _run('nmcli', ['connection', 'delete', j]);
      if (Platform.isWindows) await _run('netsh', ['wlan', 'delete', 'profile', 'name=$j']);
    } catch (_) {}
  }

  static Future<void> join(String ssid, String pass, {bool keep = false}) async {
    if (Platform.isLinux) {
      await _radioOn();
      await _run('nmcli', ['device', 'wifi', 'rescan']).catchError((_) => '');
      for (var i = 0; ; i++) {
        try {
          await _run('nmcli', ['--wait', '20', 'device', 'wifi', 'connect', ssid, 'password', pass]);
          break;
        } catch (_) {
          if (i == 4) rethrow;
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }
    } else if (Platform.isMacOS) {
      final ports = await _run('networksetup', ['-listallhardwareports']);
      final dev = RegExp(r'Hardware Port: Wi-Fi\s+Device: (\S+)').firstMatch(ports)?[1] ?? 'en0';
      final out = await _run('networksetup', ['-setairportnetwork', dev, ssid, pass]);
      if (out.contains('Could not') || out.contains('Error')) throw Exception(out.trim());
    } else if (Platform.isWindows) {
      String x(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
      final f = File('${Directory.systemTemp.path}\\ut-${_random(8)}.xml');
      await f.writeAsString('<?xml version="1.0"?><WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">'
          '<name>${x(ssid)}</name><SSIDConfig><SSID><name>${x(ssid)}</name></SSID></SSIDConfig><connectionType>ESS</connectionType>'
          '<connectionMode>manual</connectionMode><MSM><security><authEncryption><authentication>WPA2PSK</authentication>'
          '<encryption>AES</encryption><useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType>'
          '<protected>false</protected><keyMaterial>${x(pass)}</keyMaterial></sharedKey></security></MSM></WLANProfile>');
      try {
        await _run('netsh', ['wlan', 'add', 'profile', 'filename=${f.path}', 'user=current']);
        await _run('netsh', ['wlan', 'connect', 'name=$ssid', 'ssid=$ssid']);
        await Future<void>.delayed(const Duration(seconds: 4));
      } finally {
        await f.delete();
      }
    }
    // A network to keep must not be forgotten when the next transfer ends.
    if (!keep) _joined = ssid;
  }

  static const _winHotspot = r'''
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$M=[Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager,Windows.Networking.NetworkOperators,ContentType=WindowsRuntime]
$N=[Windows.Networking.Connectivity.NetworkInformation,Windows.Networking.Connectivity,ContentType=WindowsRuntime]
$gen=([System.WindowsRuntimeSystemExtensions].GetMethods()|?{$_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'})[0]
$act=([System.WindowsRuntimeSystemExtensions].GetMethods()|?{$_.Name -eq 'AsTask' -and !$_.IsGenericMethod -and $_.GetParameters().Count -eq 1})[0]
$p=$N::GetInternetConnectionProfile()
if(!$p){$p=$N::GetConnectionProfiles()|select -First 1}
if(!$p){throw 'Windows needs a network connection before it can create a hotspot'}
$t=$M::CreateFromConnectionProfile($p)
$R=[Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult]
if($env:UT_ON -eq '1'){
$c=$t.GetCurrentAccessPointConfiguration();$c.Ssid=$env:UT_SSID;$c.Passphrase=$env:UT_PASS
$act.Invoke($null,@($t.ConfigureAccessPointAsync($c))).Wait()
$r=$gen.MakeGenericMethod($R).Invoke($null,@($t.StartTetheringAsync()));$r.Wait()
if($r.Result.Status -ne 'Success'){throw $r.Result.Status}
}else{$r=$gen.MakeGenericMethod($R).Invoke($null,@($t.StopTetheringAsync()));$r.Wait()}
''';
}

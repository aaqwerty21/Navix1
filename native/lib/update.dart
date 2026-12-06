import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import 'main.dart';
import 'settings.dart';

/// The build number CI stamps into the app (github run number).
const kBuild = int.fromEnvironment('NX_BUILD', defaultValue: 0);

/// Checks GitHub for a newer Navix, downloads it in the background,
/// and opens Android's installer as soon as it is ready.
class Updater extends ChangeNotifier {
  static final Updater i = Updater._();
  Updater._();

  static const base = 'https://github.com/aaqwerty21/Navix1/releases/download/native-latest/';

  int? remoteBuild;
  String remoteVersion = '';
  List<String> notes = [];
  double? progress; // 0..1 while downloading
  String? apkPath;
  String status = '';
  DateTime _lastCheck = DateTime.fromMillisecondsSinceEpoch(0);
  bool _busy = false;

  bool get hasUpdate => remoteBuild != null && remoteBuild! > kBuild;

  String get _apkName {
    final a = Abi.current();
    if (a == Abi.androidArm) return 'Navix-Native-old-phones.apk';
    if (a == Abi.androidX64) return 'Navix-Native-x86_64.apk';
    return 'Navix-Native.apk';
  }

  /// [manual]: the user pressed "check now", so always check and report.
  Future<void> check(ShellState shell, {bool manual = false}) async {
    if (_busy) return;
    if (!manual && (!cfg.b('autoUpdate') || DateTime.now().difference(_lastCheck).inMinutes < 30)) return;
    if (kBuild == 0 && !manual) return; // a local build, not from CI
    _busy = true;
    _lastCheck = DateTime.now();
    status = 'جارٍ التحقق…';
    notifyListeners();
    try {
      final r = await http.get(Uri.parse('${base}version.json?t=${DateTime.now().millisecondsSinceEpoch}')).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw Exception('http ${r.statusCode}');
      final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      remoteBuild = (j['build'] as num).toInt();
      remoteVersion = '${j['version'] ?? ''}';
      notes = [for (final n in (j['notes'] as List? ?? [])) '$n'];
      if (!hasUpdate) {
        status = 'عندك آخر نسخة ✓';
        notifyListeners();
        return;
      }
      await _download();
      if (apkPath != null) {
        status = 'التحديث جاهز';
        notifyListeners();
        // install right away, unless the driver is in the middle of a trip
        if (shell.mode != Mode.drive) await install();
      }
    } catch (e) {
      status = manual ? 'ما گدرت أتحقق، تأكد من الإنترنت' : '';
      notifyListeners();
    } finally {
      _busy = false;
    }
  }

  Future<void> _download() async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/navix-$remoteBuild.apk');
    if (await f.exists() && await f.length() > 1000000) {
      apkPath = f.path;
      return;
    }
    // remove older downloads
    for (final e in dir.listSync()) {
      if (e is File && e.path.contains('navix-') && e.path.endsWith('.apk')) {
        try {
          e.deleteSync();
        } catch (_) {}
      }
    }
    final client = http.Client();
    try {
      final res = await client.send(http.Request('GET', Uri.parse('$base$_apkName'))).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw Exception('http ${res.statusCode}');
      final total = res.contentLength ?? 0;
      final tmp = File('${f.path}.part');
      final out = tmp.openWrite();
      var got = 0;
      progress = 0;
      status = 'جارٍ تنزيل التحديث…';
      notifyListeners();
      await for (final chunk in res.stream) {
        out.add(chunk);
        got += chunk.length;
        if (total > 0) {
          final p = got / total;
          if ((p - (progress ?? 0)) > .02 || p >= 1) {
            progress = p;
            notifyListeners();
          }
        }
      }
      await out.close();
      await tmp.rename(f.path);
      apkPath = f.path;
    } finally {
      progress = null;
      client.close();
    }
  }

  /// Opens Android's installer (one tap on "تحديث").
  Future<void> install() async {
    final p = apkPath;
    if (p == null) return;
    final r = await OpenFilex.open(p, type: 'application/vnd.android.package-archive');
    if (r.type != ResultType.done) {
      status = 'اسمح لـ Navix بتثبيت التحديثات من الإعدادات، وبعدين اضغط ثبّت';
      notifyListeners();
    }
  }
}

/// The card shown on the home screen while an update is downloading or ready.
class UpdateBanner extends StatelessWidget {
  final Pal pal;
  const UpdateBanner({super.key, required this.pal});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Updater.i,
        builder: (context, _) {
          final u = Updater.i;
          if (!u.hasUpdate || (u.progress == null && u.apkPath == null)) return const SizedBox.shrink();
          return Container(
            margin: const EdgeInsets.only(top: 14),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0x332F7BFF), Color(0x2200E5FF)]),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: const Color(0x6600E5FF)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Text('🚀', style: TextStyle(fontSize: 22)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(u.apkPath != null ? 'تحديث Navix ${u.remoteVersion} جاهز' : 'جارٍ تنزيل Navix ${u.remoteVersion}…',
                      style: TextStyle(color: pal.text, fontWeight: FontWeight.w800, fontSize: 16)),
                ),
                if (u.apkPath != null)
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: Pal.blue, foregroundColor: Colors.white),
                    onPressed: u.install,
                    child: const Text('ثبّت الآن'),
                  ),
              ]),
              if (u.progress != null) ...[
                const SizedBox(height: 10),
                LinearProgressIndicator(value: u.progress, minHeight: 6, borderRadius: BorderRadius.circular(3)),
              ],
              for (final n in u.notes.take(4)) Padding(padding: const EdgeInsets.only(top: 6), child: Text('• $n', style: TextStyle(color: pal.muted, fontSize: 13.5))),
            ]),
          );
        },
      );
}

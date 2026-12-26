import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:path_provider/path_provider.dart';

const udpPort = 45454, tcpPort = 45455;

typedef _CrcC = Uint32 Function(Uint32, Pointer<Uint8>, IntPtr);
typedef _Crc = int Function(int, Pointer<Uint8>, int);
final _Crc _crc = DynamicLibrary.open(Platform.isWindows ? 'stin.dll' : 'libstin.so')
    .lookupFunction<_CrcC, _Crc>('stin_crc32');

int crc32(int seed, List<int> data) {
  if (data.isEmpty) return seed;
  final p = malloc<Uint8>(data.length);
  p.asTypedList(data.length).setAll(0, data);
  final r = _crc(seed, p, data.length);
  malloc.free(p);
  return r;
}

class Item {
  Item(this.path, this.rel, this.size);
  final String path, rel;
  final int size;
}

String baseName(String p) =>
    p.split(RegExp(r'[/\\]')).lastWhere((s) => s.isNotEmpty, orElse: () => 'item');

/// Expands the chosen files and folders into a flat file list.
Future<List<Item>> expand(List<String> paths) async {
  final out = <Item>[];
  for (var i = 0; i < paths.length; i++) {
    final root = paths[i];
    final name = '${i + 1}_${baseName(root)}';
    if (await FileSystemEntity.isDirectory(root)) {
      await for (final e in Directory(root).list(recursive: true, followLinks: false)) {
        if (e is File) {
          final tail = e.path.substring(root.length).replaceAll('\\', '/');
          out.add(Item(e.path, '$name/${tail.replaceFirst(RegExp('^/'), '')}', await e.length()));
        }
      }
    } else {
      out.add(Item(root, baseName(root), await File(root).length()));
    }
  }
  return out;
}

class _Reader {
  _Reader(Stream<Uint8List> s) : _it = StreamIterator(s);
  final StreamIterator<Uint8List> _it;
  Uint8List _buf = Uint8List(0);
  Future<Uint8List> some(int max) async {
    while (_buf.isEmpty) {
      if (!await _it.moveNext().timeout(const Duration(seconds: 60))) {
        throw const SocketException('Connection closed');
      }
      _buf = _it.current;
    }
    final n = max < _buf.length ? max : _buf.length;
    final out = Uint8List.sublistView(_buf, 0, n);
    _buf = Uint8List.sublistView(_buf, n);
    return out;
  }

  Future<String> line() async {
    final b = <int>[];
    while (true) {
      final c = (await some(1))[0];
      if (c == 10) return utf8.decode(b);
      b.add(c);
      if (b.length > 4000000) throw const FormatException('Header too large');
    }
  }
}

class Net {
  Net(this.name, {required this.ask, required this.status, required this.changed});
  final String name;
  final Future<bool> Function(String from, int count, int bytes) ask;
  final void Function(String) status;
  final void Function() changed;
  final peers = <String, (String, DateTime)>{};
  List<String> shared = [];
  RawDatagramSocket? _udp;

  Future<void> start() async {
    final server = await ServerSocket.bind(InternetAddress.anyIPv4, tcpPort);
    server.listen(_incoming);
    final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort, reuseAddress: true);
    udp.broadcastEnabled = true;
    _udp = udp;
    udp.listen((e) async {
      if (e != RawSocketEvent.read) return;
      final d = udp.receive();
      if (d == null) return;
      final p = utf8.decode(d.data, allowMalformed: true).split('|');
      if (p.length != 2 || p[0] != 'STIN' || (await localIps()).contains(d.address.address)) return;
      peers[d.address.address] = (p[1], DateTime.now());
      changed();
    });
    Timer.periodic(const Duration(seconds: 2), (_) => _beacon());
  }

  Future<List<String>> localIps() async => [
        for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
          for (final a in i.addresses) a.address
      ];

  Future<void> _beacon() async {
    final data = utf8.encode('STIN|${name.replaceAll('|', ' ')}');
    final targets = {'255.255.255.255'};
    for (final ip in await localIps()) {
      targets.add('${ip.substring(0, ip.lastIndexOf('.'))}.255');
    }
    for (final t in targets) {
      try {
        _udp?.send(data, InternetAddress(t), udpPort);
      } catch (_) {}
    }
    peers.removeWhere((_, v) => DateTime.now().difference(v.$2).inSeconds > 8);
    changed();
  }

  /// Sent after scanning a QR code: asks that device to invite us.
  Future<void> requestFrom(String ip) async {
    try {
      final s = await Socket.connect(ip, tcpPort, timeout: const Duration(seconds: 8));
      s.writeln(jsonEncode({'type': 'pull'}));
      await s.close();
      status('Request sent');
    } catch (e) {
      status('Could not connect: $e');
    }
  }

  Future<void> invite(String ip) async {
    if (shared.isEmpty) return status('Open a project on the Share tab first');
    Socket? s;
    try {
      final items = await expand(shared);
      if (items.isEmpty) return status('Nothing to send');
      s = await Socket.connect(ip, tcpPort, timeout: const Duration(seconds: 8));
      final reply = _Reader(s);
      s.write('${jsonEncode({
            'type': 'offer',
            'name': name,
            'files': [for (final i in items) {'p': i.rel, 's': i.size}]
          })}\n');
      status('Waiting for approval');
      if (await reply.line().timeout(const Duration(seconds: 60)) != 'Y') {
        return status('Invitation declined');
      }
      status('Sending');
      for (final i in items) {
        var crc = 0, sent = 0;
        await s.addStream(File(i.path).openRead(0, i.size).map((c) {
          crc = crc32(crc, c);
          sent += c.length;
          return c;
        }));
        if (sent != i.size) throw const FileSystemException('File changed while sending');
        s.write('$crc\n');
      }
      await s.flush();
      status(await reply.line() == 'OK' ? 'Sent' : 'Transfer failed');
    } catch (e) {
      status('Transfer failed: $e');
    } finally {
      s?.destroy();
    }
  }

  Future<String> _saveRoot() async {
    final base = Platform.isAndroid
        ? '/storage/emulated/0/Download'
        : (await getDownloadsDirectory())!.path;
    return '$base/STin/${DateTime.now().millisecondsSinceEpoch}';
  }

  Future<void> _incoming(Socket s) async {
    try {
      final r = _Reader(s);
      final h = jsonDecode(await r.line()) as Map<String, dynamic>;
      if (h['type'] == 'pull') {
        await invite(s.remoteAddress.address);
        return;
      }
      final files = (h['files'] as List).cast<Map<String, dynamic>>();
      for (final f in files) {
        final parts = (f['p'] as String).split('/');
        if (parts.any((x) => x.isEmpty || x == '.' || x == '..' || x.contains('\\') || x.contains(':'))) {
          throw const FormatException('Unsafe file name');
        }
      }
      final total = files.fold<int>(0, (a, f) => a + (f['s'] as int));
      if (!await ask(h['name'] as String, files.length, total)) {
        s.writeln('N');
        await s.flush();
        return;
      }
      final root = await _saveRoot();
      s.writeln('Y');
      status('Receiving');
      for (final f in files) {
        final file = File('$root/${f['p']}');
        await file.parent.create(recursive: true);
        final out = await file.open(mode: FileMode.write);
        var left = f['s'] as int, crc = 0;
        try {
          while (left > 0) {
            final c = await r.some(left);
            await out.writeFrom(c);
            crc = crc32(crc, c);
            left -= c.length;
          }
        } finally {
          await out.close();
        }
        if (int.parse(await r.line()) != crc) throw const FormatException('File is corrupted');
      }
      s.writeln('OK');
      await s.flush();
      status('Saved to $root');
    } catch (e) {
      status('Transfer failed: $e');
    } finally {
      s.destroy();
    }
  }
}

import 'dart:convert';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'net.dart';

const seed = Color(0xFF7559FF);
const native = MethodChannel('stin');
final nav = GlobalKey<NavigatorState>();
final messenger = GlobalKey<ScaffoldMessengerState>();

void main() => runApp(const App());

ThemeData theme(Brightness b) {
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(20));
  return ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: b),
    cardTheme: CardThemeData(shape: shape),
    dialogTheme: DialogThemeData(shape: shape),
    inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16))),
    snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, shape: shape),
  );
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'STin',
        debugShowCheckedModeBanner: false,
        navigatorKey: nav,
        scaffoldMessengerKey: messenger,
        theme: theme(Brightness.light),
        darkTheme: theme(Brightness.dark),
        home: const Home(),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int tab = 0;
  final picked = <String>[];
  Map<String, List<String>> projects = {};
  String? active, qr;
  late final Net net = Net(Platform.localHostname == 'localhost' ? 'Android ${DateTime.now().millisecond}' : Platform.localHostname,
      ask: ask, status: toast, changed: () {
    if (mounted) setState(() {});
  });

  @override
  void initState() {
    super.initState();
    init();
  }

  Future<File> get store async =>
      File('${(await getApplicationSupportDirectory()).path}/projects.json');

  Future<void> init() async {
    try {
      if (Platform.isAndroid) await native.invokeMethod('setup');
      final f = await store;
      if (await f.exists()) {
        projects = (jsonDecode(await f.readAsString()) as Map)
            .map((k, v) => MapEntry(k as String, List<String>.from(v as List)));
      }
      await net.start();
      final ips = await net.localIps();
      if (ips.isNotEmpty) qr = 'stin:${ips.first}';
      if (mounted) setState(() {});
    } catch (e) {
      toast('Startup failed: $e');
    }
  }

  void toast(String m) => messenger.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m)));

  Future<bool> ask(String from, int count, int bytes) async =>
      await showDialog<bool>(
        context: nav.currentContext!,
        barrierDismissible: false,
        builder: (c) => AlertDialog(
          title: Text('$from wants to share'),
          content: Text('$count files, ${(bytes / 1048576).toStringAsFixed(1)} MB'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Decline')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Accept')),
          ],
        ),
      ) ??
      false;

  void add(Iterable<String> paths) => setState(() {
        for (final p in paths) {
          if (picked.length >= 5) return toast('Maximum 5 items');
          if (!picked.contains(p)) picked.add(p);
        }
      });

  Future<void> save() async {
    final ctl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Project name'),
        content: TextField(controller: ctl, autofocus: true, maxLength: 40),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    projects[name] = List.of(picked);
    await (await store).writeAsString(jsonEncode(projects));
    setState(() {
      active = name;
      net.shared = projects[name]!;
      picked.clear();
      tab = 1;
    });
  }

  Future<bool> bluetoothOk() async {
    if (!Platform.isAndroid) return true;
    if (await native.invokeMethod<bool>('bluetooth') ?? false) return true;
    toast('Turn on Bluetooth');
    return false;
  }

  Future<void> scan() async {
    var done = false;
    final code = await nav.currentState!.push<String>(MaterialPageRoute(
      builder: (c) => Scaffold(
        appBar: AppBar(title: const Text('Scan QR')),
        body: MobileScanner(onDetect: (capture) {
          final v = capture.barcodes.firstOrNull?.rawValue;
          if (!done && v != null && v.startsWith('stin:')) {
            done = true;
            Navigator.pop(c, v);
          }
        }),
      ),
    ));
    if (code != null) await net.requestFrom(code.substring(5));
  }

  Widget card(IconData icon, String title, {String? sub, VoidCallback? onTap, Widget? trailing}) =>
      Card(
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: Icon(icon),
          title: Text(title),
          subtitle: sub == null ? null : Text(sub),
          trailing: trailing,
          onTap: onTap,
        ),
      );

  List<Widget> share() => [
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
              onPressed: () async => add((await openFiles()).map((f) => f.path)),
              icon: const Icon(Icons.insert_drive_file),
              label: const Text('Add files')),
          FilledButton.tonalIcon(
              onPressed: () async {
                final d = await getDirectoryPath();
                if (d != null) add([d]);
              },
              icon: const Icon(Icons.folder),
              label: const Text('Add folder')),
          OutlinedButton(
              onPressed: picked.isEmpty ? null : save, child: const Text('Save')),
        ]),
        const SizedBox(height: 12),
        for (final p in picked)
          card(Icons.attach_file, baseName(p),
              trailing: IconButton(
                  onPressed: () => setState(() => picked.remove(p)),
                  icon: const Icon(Icons.close))),
        for (final e in projects.entries)
          card(e.key == active ? Icons.check_circle : Icons.inventory_2, e.key,
              sub: '${e.value.length} items',
              onTap: () => setState(() {
                    active = e.key;
                    net.shared = e.value;
                  })),
      ];

  List<Widget> devices() => [
        if (qr != null)
          Center(
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(24)),
              child: QrImageView(data: qr!, size: 180),
            ),
          ),
        if (Platform.isAndroid)
          Center(
            child: TextButton.icon(
                onPressed: () async {
                  if (await bluetoothOk()) await scan();
                },
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan QR')),
          ),
        if (net.peers.isEmpty) const Center(child: Text('Searching for devices')),
        for (final p in net.peers.entries)
          card(Icons.devices, p.value.$1, sub: p.key, onTap: () async {
            if (await bluetoothOk()) await net.invite(p.key);
          }),
      ];

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    const icons = [Icons.send, Icons.devices];
    const labels = ['Share', 'Devices'];
    final body = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(padding: const EdgeInsets.all(16), children: tab == 0 ? share() : devices()),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        leading: Padding(
          padding: const EdgeInsets.all(8),
          child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.asset('assets/logo.jpg')),
        ),
        title: const Text('STin'),
      ),
      body: wide
          ? Row(children: [
              NavigationRail(
                  selectedIndex: tab,
                  labelType: NavigationRailLabelType.all,
                  onDestinationSelected: (i) => setState(() => tab = i),
                  destinations: [
                    for (var i = 0; i < 2; i++)
                      NavigationRailDestination(icon: Icon(icons[i]), label: Text(labels[i]))
                  ]),
              Expanded(child: body),
            ])
          : body,
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: tab,
              onDestinationSelected: (i) => setState(() => tab = i),
              destinations: [
                for (var i = 0; i < 2; i++)
                  NavigationDestination(icon: Icon(icons[i]), label: labels[i])
              ]),
    );
  }
}

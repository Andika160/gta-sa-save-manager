import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'SA Save Manager',
        theme: ThemeData(
            colorSchemeSeed: Colors.orange,
            brightness: Brightness.dark,
            useMaterial3: true),
        home: const Home(),
      );
}

final slotRe = RegExp(r'^GTASAsf(\d+)\.b$', caseSensitive: false);
final bakRe = RegExp(r'^(GTASAsf\d+)_(\d{8}_\d{6})\.b$', caseSensitive: false);

const autoNote = 'Auto-backup';
const safetyNote = 'Pengaman otomatis sebelum restore';
const autoNotes = {autoNote, safetyNote};

String two(int n) => n.toString().padLeft(2, '0');
String stamp(DateTime d) =>
    '${d.year}${two(d.month)}${two(d.day)}_${two(d.hour)}${two(d.minute)}${two(d.second)}';
String fmt(DateTime d) =>
    '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
String size(int b) => '${(b / 1024).toStringAsFixed(1)} KB';

String slotOf(File f) => bakRe.firstMatch(p.basename(f.path))!.group(1)!;
String stampOf(File f) => bakRe.firstMatch(p.basename(f.path))!.group(2)!;
int slotNum(String s) => int.parse(RegExp(r'\d+').firstMatch(s)!.group(0)!);
File sidecar(String backupFilePath) => File('$backupFilePath.txt');

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  late SharedPreferences prefs;
  String? savePath;
  String backupPath = '/storage/emulated/0/GTASA_SaveBackups';
  Map<String, String> notes = {};
  List<File> slots = [], backups = [];
  bool auto = true;
  int keep = 10; // 0 = tanpa batas
  int tab = 0;
  bool ready = false;

  @override
  void initState() {
    super.initState();
    init();
  }

  Future<void> init() async {
    prefs = await SharedPreferences.getInstance();
    savePath = prefs.getString('savePath');
    backupPath = prefs.getString('backupPath') ?? backupPath;
    auto = prefs.getBool('auto') ?? true;
    keep = prefs.getInt('keep') ?? 10;
    await Permission.manageExternalStorage.request();
    await Permission.storage.request();
    ready = true;
    refresh();
    await autoBackup();
  }

  void toast(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  List<File> list(String? dir, RegExp re) {
    if (dir == null) return [];
    try {
      final d = Directory(dir);
      if (!d.existsSync()) return [];
      return d
          .listSync()
          .whereType<File>()
          .where((f) => re.hasMatch(p.basename(f.path)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  void refresh() {
    final s = list(savePath, slotRe)
      ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    final bk = list(backupPath, bakRe)
      ..sort((a, b) => stampOf(b).compareTo(stampOf(a)));
    final n = <String, String>{};
    for (final f in bk) {
      try {
        final sc = sidecar(f.path);
        if (sc.existsSync()) n[p.basename(f.path)] = sc.readAsStringSync().trim();
      } catch (_) {}
    }
    setState(() {
      slots = s;
      backups = bk;
      notes = n;
    });
  }

  Future<void> saveNote(File b, String text) async {
    final sc = sidecar(b.path);
    try {
      if (text.isEmpty) {
        if (sc.existsSync()) await sc.delete();
      } else {
        await sc.writeAsString(text);
      }
    } catch (e) {
      toast('Gagal simpan label: $e');
    }
  }

  Future<void> pick(bool isSave) async {
    final dir = await FilePicker.platform.getDirectoryPath();
    if (dir == null) return;
    await prefs.setString(isSave ? 'savePath' : 'backupPath', dir);
    if (isSave) {
      savePath = dir;
    } else {
      backupPath = dir;
    }
    refresh();
  }

  Future<bool> confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Batal')),
            FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('Lanjut')),
          ],
        ),
      ) ??
      false;

  Future<String?> askNote(String initial) {
    final ctl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Label / catatan (opsional)'),
        content: TextField(
            controller: ctl,
            maxLines: 3,
            decoration: const InputDecoration(
                hintText: 'mis. sebelum misi..., mod yang dipakai')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: const Text('Batal')),
          FilledButton(
              onPressed: () => Navigator.pop(c, ctl.text.trim()),
              child: const Text('Simpan')),
        ],
      ),
    );
  }

  Future<void> backup(File f, {String? note, bool quiet = false}) async {
    try {
      await Directory(backupPath).create(recursive: true);
      final name =
          '${p.basenameWithoutExtension(f.path)}_${stamp(DateTime.now())}.b';
      final dest = await f.copy(p.join(backupPath, name));
      if (note != null && note.isNotEmpty) await saveNote(dest, note);
      if (!quiet) toast('Backup dibuat: $name');
    } catch (e) {
      toast('Gagal backup: $e');
    }
    refresh();
    await prune();
  }

  // Hapus backup lama per slot. Backup berlabel buatan pengguna tidak disentuh.
  Future<void> prune() async {
    if (keep == 0) return;
    final groups = <String, List<File>>{};
    for (final b in backups) {
      groups.putIfAbsent(slotOf(b).toLowerCase(), () => []).add(b);
    }
    var deleted = false;
    for (final g in groups.values) {
      var count = g.length;
      for (final b in g.reversed) {
        if (count <= keep) break;
        final n = notes[p.basename(b.path)] ?? '';
        if (n.isEmpty || autoNotes.contains(n)) {
          try {
            await b.delete();
            final sc = sidecar(b.path);
            if (sc.existsSync()) await sc.delete();
            count--;
            deleted = true;
          } catch (_) {}
        }
      }
    }
    if (deleted) refresh();
  }

  Future<void> autoBackup() async {
    if (!auto || savePath == null) return;
    var made = 0;
    for (final f in List<File>.from(slots)) {
      final slot = p.basenameWithoutExtension(f.path).toLowerCase();
      final last = backups
          .where((b) => slotOf(b).toLowerCase() == slot)
          .firstOrNull;
      if (last != null &&
          listEquals(await f.readAsBytes(), await last.readAsBytes())) {
        continue;
      }
      await backup(f, note: autoNote, quiet: true);
      made++;
    }
    if (made > 0) toast('Auto-backup: $made slot');
  }

  File slotFile(int n) {
    for (final f in slots) {
      if (slotNum(p.basenameWithoutExtension(f.path)) == n) return f;
    }
    return File(p.join(savePath!, 'GTASAsf$n.b'));
  }

  Future<int?> pickSlot(int original) => showDialog<int>(
        context: context,
        builder: (c) => SimpleDialog(
          title: const Text('Restore ke slot mana?'),
          children: [
            for (var n = 1; n <= 8; n++)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c, n),
                child: Text(
                    'Slot $n${n == original ? ' (asal)' : ''} - ${slotFile(n).existsSync() ? 'terisi, akan ditimpa' : 'kosong'}'),
              ),
          ],
        ),
      );

  Future<void> restore(File b) async {
    if (savePath == null) {
      toast('Pilih folder save dulu di Pengaturan');
      return;
    }
    final n = await pickSlot(slotNum(slotOf(b)));
    if (n == null) return;
    final target = slotFile(n);
    final exists = target.existsSync();
    if (exists &&
        !await confirm('Timpa slot $n?',
            'Save saat ini akan ditimpa. Backup pengaman dibuat otomatis.')) {
      return;
    }
    try {
      if (exists) await backup(target, note: safetyNote, quiet: true);
      await b.copy(target.path);
      toast('Restore ke slot $n berhasil');
    } catch (e) {
      toast('Gagal restore: $e');
    }
    refresh();
  }

  Future<void> editNote(File b) async {
    final n = await askNote(notes[p.basename(b.path)] ?? '');
    if (n == null) return;
    await saveNote(b, n);
    refresh();
  }

  Future<void> remove(File b) async {
    if (!await confirm('Hapus backup?', p.basename(b.path))) return;
    try {
      await b.delete();
      final sc = sidecar(b.path);
      if (sc.existsSync()) await sc.delete();
    } catch (e) {
      toast('Gagal hapus: $e');
    }
    refresh();
  }

  Future<void> pickKeep() async {
    final v = await showDialog<int>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Batas backup per slot'),
        children: [
          for (final n in [5, 10, 20, 0])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, n),
              child: Text(n == 0 ? 'Tanpa batas' : '$n terbaru'),
            ),
        ],
      ),
    );
    if (v == null) return;
    await prefs.setInt('keep', v);
    setState(() => keep = v);
  }

  Widget empty(String t) => Center(
      child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(t, textAlign: TextAlign.center)));

  Widget slotsPage() {
    if (savePath == null) {
      return empty('Belum ada folder save.\nBuka tab Pengaturan lalu pilih folder.');
    }
    if (slots.isEmpty) return empty('Tidak ada file GTASAsf*.b di folder ini.');
    return ListView(children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: FilledButton.icon(
          onPressed: () async {
            for (final f in List<File>.from(slots)) {
              await backup(f);
            }
          },
          icon: const Icon(Icons.backup),
          label: const Text('Backup semua slot'),
        ),
      ),
      for (final f in slots)
        ListTile(
          leading: const Icon(Icons.sd_storage),
          title: Text(p.basename(f.path)),
          subtitle: Text('${size(f.lengthSync())} • ${fmt(f.lastModifiedSync())}'),
          trailing: IconButton(
            icon: const Icon(Icons.backup_outlined),
            onPressed: () async {
              final n = await askNote('');
              if (n != null) backup(f, note: n);
            },
          ),
        ),
    ]);
  }

  Widget backupsPage() {
    if (backups.isEmpty) return empty('Belum ada backup.');
    return ListView(children: [
      for (final b in backups)
        ListTile(
          leading: const Icon(Icons.history),
          title: Text(p.basename(b.path)),
          isThreeLine: (notes[p.basename(b.path)] ?? '').isNotEmpty,
          subtitle: Text(
              '${fmt(b.lastModifiedSync())} • ${size(b.lengthSync())}'
              '${(notes[p.basename(b.path)] ?? '').isEmpty ? '' : '\n${notes[p.basename(b.path)]}'}'),
          trailing: PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'r') restore(b);
              if (v == 'n') editNote(b);
              if (v == 'd') remove(b);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'r', child: Text('Restore')),
              PopupMenuItem(value: 'n', child: Text('Edit label')),
              PopupMenuItem(value: 'd', child: Text('Hapus')),
            ],
          ),
        ),
    ]);
  }

  Widget settingsPage() => ListView(children: [
        ListTile(
            leading: const Icon(Icons.folder),
            title: const Text('Folder save game'),
            subtitle: Text(savePath ?? 'Belum dipilih'),
            onTap: () => pick(true)),
        ListTile(
            leading: const Icon(Icons.folder_copy),
            title: const Text('Folder backup'),
            subtitle: Text(backupPath),
            onTap: () => pick(false)),
        SwitchListTile(
            secondary: const Icon(Icons.autorenew),
            title: const Text('Auto-backup saat aplikasi dibuka'),
            subtitle: const Text('Hanya jika isi slot berbeda dari backup terakhir'),
            value: auto,
            onChanged: (v) async {
              await prefs.setBool('auto', v);
              setState(() => auto = v);
            }),
        ListTile(
            leading: const Icon(Icons.layers),
            title: const Text('Batas backup per slot'),
            subtitle: Text(keep == 0
                ? 'Tanpa batas'
                : '$keep terbaru. Backup berlabel buatanmu tidak dihapus otomatis'),
            onTap: pickKeep),
        ListTile(
            leading: const Icon(Icons.lock_open),
            title: const Text('Izin akses semua file'),
            subtitle: const Text('Ketuk jika folder tidak terbaca'),
            onTap: () async {
              await Permission.manageExternalStorage.request();
              refresh();
            }),
      ]);

  @override
  Widget build(BuildContext context) {
    final pages = [slotsPage(), backupsPage(), settingsPage()];
    return Scaffold(
      appBar: AppBar(
        title: const Text('SA Save Manager'),
        actions: [
          IconButton(onPressed: refresh, icon: const Icon(Icons.refresh))
        ],
      ),
      body: ready ? pages[tab] : const Center(child: CircularProgressIndicator()),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.save), label: 'Slot'),
          NavigationDestination(icon: Icon(Icons.history), label: 'Backup'),
          NavigationDestination(icon: Icon(Icons.settings), label: 'Pengaturan'),
        ],
      ),
    );
  }
} 
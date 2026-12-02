import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'GTA SA Save Manager',
        theme: ThemeData(
            colorSchemeSeed: Colors.orange,
            brightness: Brightness.dark,
            useMaterial3: true),
        home: const Home(),
      );
}

final slotRe = RegExp(r'^GTASAsf(\d+)\.b$', caseSensitive: false);
final bakRe = RegExp(r'^(GTASAsf\d+)_(\d{8}_\d{6})\.b$', caseSensitive: false);

String two(int n) => n.toString().padLeft(2, '0');
String stamp(DateTime d) =>
    '${d.year}${two(d.month)}${two(d.day)}_${two(d.hour)}${two(d.minute)}${two(d.second)}';
String fmt(DateTime d) =>
    '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
String size(int b) => '${(b / 1024).toStringAsFixed(1)} KB';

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
    notes = Map<String, String>.from(jsonDecode(prefs.getString('notes') ?? '{}'));
    await Permission.manageExternalStorage.request();
    await Permission.storage.request();
    ready = true;
    refresh();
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
    setState(() {
      slots = list(savePath, slotRe)
        ..sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
      backups = list(backupPath, bakRe)
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    });
  }

  Future<void> saveNotes() => prefs.setString('notes', jsonEncode(notes));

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

  Future<void> backup(File f, {String? note}) async {
    try {
      await Directory(backupPath).create(recursive: true);
      final name =
          '${p.basenameWithoutExtension(f.path)}_${stamp(DateTime.now())}.b';
      await f.copy(p.join(backupPath, name));
      if (note != null && note.isNotEmpty) {
        notes[name] = note;
        await saveNotes();
      }
      toast('Backup dibuat: $name');
    } catch (e) {
      toast('Gagal backup: $e');
    }
    refresh();
  }

  Future<void> restore(File b) async {
    if (savePath == null) {
      toast('Pilih folder save dulu di Pengaturan');
      return;
    }
    final slot = bakRe.firstMatch(p.basename(b.path))!.group(1)!;
    final target = File(p.join(savePath!, '$slot.b'));
    final ok = await confirm(
        'Restore ke $slot.b?',
        target.existsSync()
            ? 'File save saat ini akan ditimpa. Backup pengaman dibuat otomatis.'
            : 'Slot ini kosong, file akan dibuat.');
    if (!ok) return;
    try {
      if (target.existsSync()) {
        await backup(target, note: 'Pengaman otomatis sebelum restore');
      }
      await b.copy(target.path);
      toast('Restore berhasil');
    } catch (e) {
      toast('Gagal restore: $e');
    }
    refresh();
  }

  Future<void> editNote(File b) async {
    final name = p.basename(b.path);
    final n = await askNote(notes[name] ?? '');
    if (n == null) return;
    notes[name] = n;
    await saveNotes();
    setState(() {});
  }

  Future<void> remove(File b) async {
    if (!await confirm('Hapus backup?', p.basename(b.path))) return;
    try {
      await b.delete();
      notes.remove(p.basename(b.path));
      await saveNotes();
    } catch (e) {
      toast('Gagal hapus: $e');
    }
    refresh();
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
            for (final f in slots) {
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
        title: const Text('GTA SA Save Manager'),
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

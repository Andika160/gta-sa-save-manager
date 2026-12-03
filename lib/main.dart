import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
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
File pinFile(String backupFilePath) => File('$backupFilePath.pin');
String warn(File f) => f.lengthSync() < 1024
    ? '\nPeringatan: ukuran sangat kecil, file mungkin korup'
    : '';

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
  Set<String> pinned = {};
  String? filterSlot;
  String query = '';
  String browsePath = '/storage/emulated/0';
  List<FileSystemEntity> entries = [];
  FileSystemEntity? clip;
  bool clipMove = false;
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
    browsePath = savePath ?? browsePath;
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
    final pn = <String>{};
    for (final f in bk) {
      try {
        final sc = sidecar(f.path);
        if (sc.existsSync()) n[p.basename(f.path)] = sc.readAsStringSync().trim();
        if (pinFile(f.path).existsSync()) pn.add(p.basename(f.path));
      } catch (_) {}
    }
    setState(() {
      slots = s;
      backups = bk;
      notes = n;
      pinned = pn;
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
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: ctl,
              maxLines: 3,
              decoration: const InputDecoration(
                  hintText: 'mis. sebelum misi..., mod yang dipakai')),
          const SizedBox(height: 8),
          Wrap(spacing: 6, children: [
            for (final t in ['Sebelum misi', 'Sebelum mod', 'Save aman', 'Selesai'])
              ActionChip(label: Text(t), onPressed: () => ctl.text = t),
          ]),
        ]),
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
        if (!pinned.contains(p.basename(b.path)) &&
            (n.isEmpty || autoNotes.contains(n))) {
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

  Future<int?> pickSlot(int original,
          {String title = 'Restore ke slot mana?'}) =>
      showDialog<int>(
        context: context,
        builder: (c) => SimpleDialog(
          title: Text(title),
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
      final pf = pinFile(b.path);
      if (pf.existsSync()) await pf.delete();
    } catch (e) {
      toast('Gagal hapus: $e');
    }
    refresh();
  }

  Future<void> shareFiles(List<String> paths) async {
    try {
      await Share.shareXFiles([for (final x in paths) XFile(x)]);
    } catch (e) {
      toast('Gagal membagikan: $e');
    }
  }

  Future<void> shareNewest() async {
    final seen = <String>{};
    final paths = <String>[];
    for (final b in backups) {
      if (seen.add(slotOf(b).toLowerCase())) paths.add(b.path);
    }
    if (paths.isEmpty) {
      toast('Belum ada backup');
      return;
    }
    await shareFiles(paths);
  }

  // Salin file .b (dari Drive / penyimpanan lain) ke folder backup.
  Future<bool> importFile(File src, String origName) async {
    String name;
    if (bakRe.hasMatch(origName)) {
      name = origName;
    } else if (slotRe.hasMatch(origName)) {
      name = '${p.basenameWithoutExtension(origName)}_${stamp(DateTime.now())}.b';
    } else {
      return false;
    }
    await Directory(backupPath).create(recursive: true);
    final dest = await src.copy(p.join(backupPath, name));
    await saveNote(dest, 'Import: $origName');
    return true;
  }

  Future<void> importFromPicker() async {
    final r = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (r == null) return;
    var ok = 0;
    var skip = 0;
    for (final f in r.files) {
      final path = f.path;
      if (path == null) {
        skip++;
        continue;
      }
      try {
        if (await importFile(File(path), f.name)) {
          ok++;
        } else {
          skip++;
        }
      } catch (_) {
        skip++;
      }
    }
    toast('Import: $ok berhasil'
        '${skip > 0 ? ', $skip dilewati (nama file harus GTASAsfN.b)' : ''}');
    refresh();
  }

  Future<String?> askText(String title, String initial) {
    final ctl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: TextField(controller: ctl, autofocus: true),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: const Text('Batal')),
          FilledButton(
              onPressed: () => Navigator.pop(c, ctl.text.trim()),
              child: const Text('OK')),
        ],
      ),
    );
  }

  void loadDir() {
    try {
      final l = Directory(browsePath).listSync()
        ..sort((a, b) {
          final ad = a is Directory;
          final bd = b is Directory;
          if (ad != bd) return ad ? -1 : 1;
          return p
              .basename(a.path)
              .toLowerCase()
              .compareTo(p.basename(b.path).toLowerCase());
        });
      setState(() => entries = l);
    } catch (e) {
      setState(() => entries = []);
      toast('Tidak bisa membuka folder: $e');
    }
  }

  void goTo(String path) {
    browsePath = path;
    loadDir();
  }

  Future<void> copyEntity(FileSystemEntity src, String dest) async {
    if (src is File) {
      await src.copy(dest);
    } else if (src is Directory) {
      await Directory(dest).create(recursive: true);
      await for (final child in src.list()) {
        await copyEntity(child, p.join(dest, p.basename(child.path)));
      }
    }
  }

  Future<void> paste() async {
    final src = clip;
    if (src == null) return;
    final name = p.basename(src.path);
    final dest = p.join(browsePath, name);
    if (FileSystemEntity.typeSync(dest) != FileSystemEntityType.notFound) {
      toast('Sudah ada item bernama $name di folder ini');
      return;
    }
    if (src is Directory &&
        (p.equals(src.path, browsePath) || p.isWithin(src.path, browsePath))) {
      toast('Tidak bisa menempel folder ke dalam dirinya sendiri');
      return;
    }
    try {
      if (clipMove) {
        try {
          await src.rename(dest);
        } catch (_) {
          await copyEntity(src, dest);
          await src.delete(recursive: true);
        }
      } else {
        await copyEntity(src, dest);
      }
      toast(clipMove ? 'Dipindahkan' : 'Disalin');
      setState(() => clip = null);
    } catch (e) {
      toast('Gagal: $e');
    }
    loadDir();
    refresh();
  }

  Future<void> newFolder() async {
    final n = await askText('Folder baru', '');
    if (n == null || n.isEmpty) return;
    try {
      await Directory(p.join(browsePath, n)).create();
    } catch (e) {
      toast('Gagal membuat folder: $e');
    }
    loadDir();
  }

  Future<void> entryAction(FileSystemEntity e, String v) async {
    final name = p.basename(e.path);
    try {
      if (v == 'copy') {
        setState(() {
          clip = e;
          clipMove = false;
        });
      } else if (v == 'move') {
        setState(() {
          clip = e;
          clipMove = true;
        });
      } else if (v == 'rename') {
        final n = await askText('Ganti nama', name);
        if (n == null || n.isEmpty || n == name) return;
        await e.rename(p.join(p.dirname(e.path), n));
        loadDir();
        refresh();
      } else if (v == 'delete') {
        final ok = await confirm('Hapus "$name"?',
            '${e.path}\n\n${e is Directory ? 'Folder beserta isinya' : 'File'} akan dihapus permanen.');
        if (!ok) return;
        await e.delete(recursive: true);
        loadDir();
        refresh();
      } else if (v == 'asSave') {
        await prefs.setString('savePath', e.path);
        savePath = e.path;
        refresh();
        toast('Folder save diubah');
      } else if (v == 'asBackup') {
        await prefs.setString('backupPath', e.path);
        backupPath = e.path;
        refresh();
        toast('Folder backup diubah');
      } else if (v == 'stats' && e is File) {
        await showStats(e);
      } else if (v == 'share') {
        await shareFiles([e.path]);
      } else if (v == 'import' && e is File) {
        final ok = await importFile(e, name);
        toast(ok
            ? 'Diimport ke folder backup'
            : 'Nama file harus GTASAsfN.b (ganti nama dulu)');
        refresh();
      }
    } catch (err) {
      toast('Gagal: $err');
    }
  }

  Future<void> showStats(File f) async {
    try {
      final info = parseSave(await f.readAsBytes());
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) =>
                StatsPage(title: p.basename(f.path), info: info)),
      );
    } on FormatException catch (e) {
      toast(e.message);
    } catch (e) {
      toast('Gagal membaca save: $e');
    }
  }

  Future<void> togglePin(File b) async {
    final f = pinFile(b.path);
    try {
      if (f.existsSync()) {
        await f.delete();
      } else {
        await f.writeAsString('1');
      }
    } catch (e) {
      toast('Gagal mengubah kunci: $e');
    }
    refresh();
  }

  Future<void> copySlot(File f) async {
    final from = slotNum(p.basenameWithoutExtension(f.path));
    final n = await pickSlot(from, title: 'Salin ke slot mana?');
    if (n == null || n == from) return;
    final target = slotFile(n);
    final exists = target.existsSync();
    if (exists &&
        !await confirm('Timpa slot $n?',
            'Save di slot $n akan ditimpa. Backup pengaman dibuat otomatis.')) {
      return;
    }
    try {
      if (exists) await backup(target, note: safetyNote, quiet: true);
      await f.copy(target.path);
      toast('Slot $from disalin ke slot $n');
    } catch (e) {
      toast('Gagal menyalin: $e');
    }
    refresh();
  }

  Future<void> cleanAuto() async {
    final newest = <String>{};
    final targets = <File>[];
    for (final b in backups) {
      if (newest.add(slotOf(b).toLowerCase())) continue;
      final name = p.basename(b.path);
      final n = notes[name] ?? '';
      if (!pinned.contains(name) && (n.isEmpty || autoNotes.contains(n))) {
        targets.add(b);
      }
    }
    if (targets.isEmpty) {
      toast('Tidak ada backup yang perlu dibersihkan');
      return;
    }
    if (!await confirm('Bersihkan ${targets.length} backup?',
        'Yang dihapus: backup tanpa label dan backup otomatis. Backup berlabel, terkunci, dan yang terbaru di tiap slot tetap aman.')) {
      return;
    }
    for (final b in targets) {
      try {
        await b.delete();
        final sc = sidecar(b.path);
        if (sc.existsSync()) await sc.delete();
      } catch (_) {}
    }
    refresh();
    toast('${targets.length} backup dibersihkan');
  }

  String slotStatus(File f) {
    final slot = p.basenameWithoutExtension(f.path).toLowerCase();
    final last =
        backups.where((b) => slotOf(b).toLowerCase() == slot).firstOrNull;
    if (last == null) return 'Belum pernah di-backup';
    return f.lastModifiedSync().isAfter(last.lastModifiedSync())
        ? 'Berubah sejak backup terakhir'
        : 'Sudah di-backup';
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
      for (final f in slots) slotTile(f),
    ]);
  }

  Widget slotTile(File f) {
    final st = slotStatus(f);
    return ListTile(
      leading: Icon(Icons.sd_storage,
          color: st == 'Sudah di-backup' ? Colors.green : Colors.amber),
      title: Text(p.basename(f.path)),
      onTap: () => showStats(f),
      isThreeLine: true,
      subtitle: Text(
          '${size(f.lengthSync())} • ${fmt(f.lastModifiedSync())}\n$st${warn(f)}'),
      trailing: PopupMenuButton<String>(
        onSelected: (v) async {
          if (v == 'b') {
            final n = await askNote('');
            if (n != null) backup(f, note: n);
          }
          if (v == 'c') copySlot(f);
          if (v == 's') shareFiles([f.path]);
          if (v == 'i') showStats(f);
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'i', child: Text('Lihat statistik')),
          PopupMenuItem(value: 'b', child: Text('Backup')),
          PopupMenuItem(value: 'c', child: Text('Salin ke slot lain')),
          PopupMenuItem(value: 's', child: Text('Bagikan / simpan ke Drive')),
        ],
      ),
    );
  }

  Widget backupTile(File b) {
    final name = p.basename(b.path);
    final note = notes[name] ?? '';
    final locked = pinned.contains(name);
    return ListTile(
      leading: Icon(locked ? Icons.lock : Icons.history),
      title: Text(name),
      onTap: () => showStats(b),
      isThreeLine: note.isNotEmpty || b.lengthSync() < 1024,
      subtitle: Text(
          '${fmt(b.lastModifiedSync())} • ${size(b.lengthSync())}${note.isEmpty ? '' : '\n$note'}${warn(b)}'),
      trailing: PopupMenuButton<String>(
        onSelected: (v) {
          if (v == 'r') restore(b);
          if (v == 'n') editNote(b);
          if (v == 'p') togglePin(b);
          if (v == 's') shareFiles([b.path]);
          if (v == 'i') showStats(b);
          if (v == 'd') remove(b);
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'i', child: Text('Lihat statistik')),
          const PopupMenuItem(value: 'r', child: Text('Restore')),
          const PopupMenuItem(value: 'n', child: Text('Edit label')),
          PopupMenuItem(
              value: 'p',
              child: Text(locked ? 'Buka kunci' : 'Kunci (tidak dihapus otomatis)')),
          const PopupMenuItem(value: 's', child: Text('Bagikan / simpan ke Drive')),
          const PopupMenuItem(value: 'd', child: Text('Hapus')),
        ],
      ),
    );
  }

  Widget backupsPage() {
    if (backups.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Belum ada backup.'),
          const SizedBox(height: 12),
          FilledButton.icon(
              onPressed: importFromPicker,
              icon: const Icon(Icons.file_download),
              label: const Text('Import dari Drive / penyimpanan')),
        ]),
      );
    }
    final slotNames = {for (final b in backups) slotOf(b)}.toList()..sort();
    final q = query.toLowerCase();
    final shown = backups.where((b) {
      if (filterSlot != null && slotOf(b) != filterSlot) return false;
      if (q.isEmpty) return true;
      final name = p.basename(b.path);
      return name.toLowerCase().contains(q) ||
          (notes[name] ?? '').toLowerCase().contains(q);
    }).toList();
    final total = backups.fold<int>(0, (sum, b) => sum + b.lengthSync());
    return ListView(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: TextField(
          decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Cari label atau nama backup',
              border: OutlineInputBorder(),
              isDense: true),
          onChanged: (v) => setState(() => query = v.trim()),
        ),
      ),
      SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                  label: const Text('Semua'),
                  selected: filterSlot == null,
                  onSelected: (_) => setState(() => filterSlot = null)),
            ),
            for (final sn in slotNames)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                    label: Text('Slot ${slotNum(sn)}'),
                    selected: filterSlot == sn,
                    onSelected: (_) => setState(() => filterSlot = sn)),
              ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          Expanded(
              child: Text('${backups.length} backup • ${size(total)}',
                  style: Theme.of(context).textTheme.bodySmall)),
          IconButton(
              tooltip: 'Import dari Drive / penyimpanan',
              onPressed: importFromPicker,
              icon: const Icon(Icons.file_download)),
          IconButton(
              tooltip: 'Bagikan backup terbaru tiap slot',
              onPressed: shareNewest,
              icon: const Icon(Icons.share)),
          TextButton.icon(
              onPressed: cleanAuto,
              icon: const Icon(Icons.cleaning_services, size: 18),
              label: const Text('Bersihkan')),
        ]),
      ),
      if (shown.isEmpty)
        const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text('Tidak ada backup yang cocok.'))),
      for (final b in shown) backupTile(b),
    ]);
  }

  Widget filesPage() {
    return Column(children: [
      ListTile(
        dense: true,
        leading: IconButton(
          icon: const Icon(Icons.arrow_upward),
          onPressed: () {
            final up = p.dirname(browsePath);
            if (up != browsePath) goTo(up);
          },
        ),
        title: Text(browsePath, style: const TextStyle(fontSize: 12)),
        trailing: PopupMenuButton<String>(
          onSelected: (v) {
            if (v == 'new') newFolder();
            if (v == 'root') goTo('/storage/emulated/0');
            if (v == 'save' && savePath != null) goTo(savePath!);
            if (v == 'backup') goTo(backupPath);
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'new', child: Text('Folder baru')),
            PopupMenuItem(value: 'root', child: Text('Penyimpanan internal')),
            PopupMenuItem(value: 'save', child: Text('Ke folder save')),
            PopupMenuItem(value: 'backup', child: Text('Ke folder backup')),
          ],
        ),
      ),
      if (clip != null)
        Container(
          color: Theme.of(context).colorScheme.secondaryContainer,
          child: ListTile(
            dense: true,
            leading: Icon(clipMove ? Icons.drive_file_move : Icons.copy),
            title: Text('${clipMove ? 'Pindah' : 'Salin'}: ${p.basename(clip!.path)}',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              TextButton(onPressed: paste, child: const Text('Tempel di sini')),
              IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => clip = null)),
            ]),
          ),
        ),
      Expanded(
        child: entries.isEmpty
            ? empty('Folder kosong atau tidak bisa dibaca.')
            : ListView(children: [for (final e in entries) entryTile(e)]),
      ),
    ]);
  }

  Widget entryTile(FileSystemEntity e) {
    final isDir = e is Directory;
    final name = p.basename(e.path);
    var sub = '';
    if (e is File) {
      try {
        sub = '${size(e.lengthSync())} • ${fmt(e.lastModifiedSync())}';
      } catch (_) {}
    }
    final isSave = slotRe.hasMatch(name) || bakRe.hasMatch(name);
    return ListTile(
      leading: Icon(isDir
          ? Icons.folder
          : (isSave ? Icons.save : Icons.insert_drive_file)),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: sub.isEmpty ? null : Text(sub),
      onTap: isDir ? () => goTo(e.path) : null,
      trailing: PopupMenuButton<String>(
        onSelected: (v) => entryAction(e, v),
        itemBuilder: (_) => [
          const PopupMenuItem(value: 'copy', child: Text('Salin')),
          const PopupMenuItem(value: 'move', child: Text('Pindahkan')),
          const PopupMenuItem(value: 'rename', child: Text('Ganti nama')),
          if (isDir)
            const PopupMenuItem(value: 'asSave', child: Text('Jadikan folder save')),
          if (isDir)
            const PopupMenuItem(value: 'asBackup', child: Text('Jadikan folder backup')),
          if (!isDir && name.toLowerCase().endsWith('.b'))
            const PopupMenuItem(value: 'stats', child: Text('Lihat statistik')),
          if (!isDir)
            const PopupMenuItem(value: 'share', child: Text('Bagikan / simpan ke Drive')),
          if (!isDir)
            const PopupMenuItem(value: 'import', child: Text('Import ke folder backup')),
          const PopupMenuItem(value: 'delete', child: Text('Hapus')),
        ],
      ),
    );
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
    final pages = [slotsPage(), backupsPage(), filesPage(), settingsPage()];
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
        onDestinationSelected: (i) {
          setState(() => tab = i);
          if (i == 2) loadDir();
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.save), label: 'Slot'),
          NavigationDestination(icon: Icon(Icons.history), label: 'Backup'),
          NavigationDestination(icon: Icon(Icons.folder_open), label: 'File'),
          NavigationDestination(icon: Icon(Icons.settings), label: 'Pengaturan'),
        ],
      ),
    );
  }
}

class StatsPage extends StatelessWidget {
  final String title;
  final SaveInfo info;
  const StatsPage({super.key, required this.title, required this.info});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        if (info.warning != null)
          Card(
            color: Theme.of(context).colorScheme.errorContainer,
            child: Padding(
                padding: const EdgeInsets.all(12), child: Text(info.warning!)),
          ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Progres game', style: t.titleSmall),
              const SizedBox(height: 4),
              Text('${fmtNum(info.progressPct, dec: 2)}%',
                  style: t.headlineMedium),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                  value: (info.progressPct / 100).clamp(0.0, 1.0).toDouble()),
            ]),
          ),
        ),
        for (final sec in info.sections)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(sec.title, style: t.titleMedium),
                const Divider(),
                for (final r in sec.rows)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(children: [
                      Expanded(child: Text(r.label)),
                      Text(r.value,
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                    ]),
                  ),
              ]),
            ),
          ),
      ]),
    );
  }
}

// ===== Pembaca statistik save GTA SA (format Android, 195.000 byte) =====

class StatRow {
  final String label;
  final String value;
  const StatRow(this.label, this.value);
}

class StatSection {
  final String title;
  final List<StatRow> rows;
  const StatSection(this.title, this.rows);
}

class SaveInfo {
  final double progressPct;
  final List<StatSection> sections;
  final String? warning;
  const SaveInfo(this.progressPct, this.sections, this.warning);
}

const weaponNames = <int, String>{
  1: 'Brass Knuckles', 2: 'Golf Club', 3: 'Nightstick', 4: 'Knife',
  5: 'Baseball Bat', 6: 'Shovel', 7: 'Pool Cue', 8: 'Katana', 9: 'Chainsaw',
  10: 'Purple Dildo', 11: 'Dildo', 12: 'Vibrator', 13: 'Silver Vibrator',
  14: 'Flowers', 15: 'Cane', 16: 'Grenade', 17: 'Tear Gas', 18: 'Molotov',
  22: 'Pistol', 23: 'Silenced Pistol', 24: 'Desert Eagle', 25: 'Shotgun',
  26: 'Sawn-off Shotgun', 27: 'SPAS-12', 28: 'Micro SMG', 29: 'MP5',
  30: 'AK-47', 31: 'M4', 32: 'Tec-9', 33: 'Country Rifle',
  34: 'Sniper Rifle', 35: 'RPG', 36: 'HS Rocket', 37: 'Flamethrower',
  38: 'Minigun', 39: 'Satchel Charge', 40: 'Detonator', 41: 'Spray Can',
  42: 'Fire Extinguisher', 43: 'Camera', 44: 'Night Vision',
  45: 'Thermal Goggles', 46: 'Parachute',
};

String fmtNum(num v, {int dec = 0}) {
  final neg = v < 0;
  final s = v.abs().toStringAsFixed(dec);
  var intPart = s;
  var frac = '';
  if (dec > 0) {
    final parts = s.split('.');
    intPart = parts[0];
    frac = parts[1];
  }
  final b = StringBuffer();
  for (var i = 0; i < intPart.length; i++) {
    if (i > 0 && (intPart.length - i) % 3 == 0) b.write('.');
    b.write(intPart[i]);
  }
  return '${neg ? '-' : ''}$b${dec > 0 ? ',$frac' : ''}';
}

SaveInfo parseSave(Uint8List d) {
  final bd = ByteData.sublistView(d);
  final pos = <int>[];
  for (var i = 0; i + 5 <= d.length && pos.length < 29; i++) {
    if (d[i] == 0x42 &&
        d[i + 1] == 0x4C &&
        d[i + 2] == 0x4F &&
        d[i + 3] == 0x43 &&
        d[i + 4] == 0x4B) {
      pos.add(i);
      i += 4;
    }
  }
  if (pos.length < 28) {
    throw const FormatException(
        'Bukan file save GTA SA yang dikenali (blok data tidak lengkap).');
  }
  int start(int b) => pos[b] + 5;
  int end(int b) => b + 1 < pos.length ? pos[b + 1] : d.length;
  int u32(int o) => bd.getUint32(o, Endian.little);
  int i32(int o) => bd.getInt32(o, Endian.little);
  double f32(int o) => bd.getFloat32(o, Endian.little);

  final s15 = start(15);
  final s16 = start(16);
  if (end(15) - s15 < 0x2C ||
      u32(s15) != 0x28 ||
      end(16) - s16 < 0x794) {
    throw const FormatException(
        'Struktur save tidak cocok dengan format yang dikenal.');
  }

  var sum = 0;
  for (var i = 0; i < d.length - 4; i++) {
    sum = (sum + d[i]) & 0xFFFFFFFF;
  }
  final checksumOk = sum == u32(d.length - 4);

  double fs(int id) => f32(s16 + id * 4);
  int ist(int id) => i32(s16 + 0x148 + (id - 120) * 4);
  String pct(double v) => '${fmtNum((v / 10).clamp(0.0, 100.0), dec: 1)}%';
  String km(double m) => '${fmtNum(m / 1000, dec: 1)} km';

  final money = i32(s15 + 4);
  final made = fs(0);
  final total = fs(1);
  final progress = total > 0 ? made / total * 100 : 0.0;

  final keyChars = <int>[];
  for (var i = 0; i < 8; i++) {
    final c = d[s16 + 0x544 + i];
    if (c == 0) break;
    if (c >= 32 && c < 127) keyChars.add(c);
  }
  final lastMission = keyChars.isEmpty ? '-' : String.fromCharCodes(keyChars);

  final sections = <StatSection>[];
  sections.add(StatSection('Ringkasan', [
    StatRow('Uang', '\$${fmtNum(money)}'),
    StatRow('Misi selesai', '${ist(147)} dari ${ist(148)}'),
    StatRow('Misi terakhir (kode)', lastMission),
    StatRow('Hari berlalu di game', '${ist(134)}'),
  ]));

  // Karakter + senjata (blok 2)
  final s2 = start(2);
  if (u32(s2) >= 1 && end(2) - s2 > 0x300) {
    final base = s2 + 4;
    final firstSize = u32(base + 0x0C);
    final extra = firstSize == 0x18C ? 0 : 4;
    final health = f32(base + 0x1C + extra);
    final armor = f32(base + 0x20 + extra);
    final charRows = <StatRow>[];
    if (health >= 0 && health <= 1000) {
      charRows.add(StatRow('Health', fmtNum(health)));
    }
    if (armor >= 0 && armor <= 1000) {
      charRows.add(StatRow('Armor', fmtNum(armor)));
    }
    final sec2 = base + 0x10 + firstSize;
    if (sec2 + 9 <= end(2)) {
      final w = d[sec2 + 8];
      if (w <= 6) charRows.add(StatRow('Wanted level', '$w bintang'));
    }
    charRows.addAll([
      StatRow('Stamina', pct(fs(22))),
      StatRow('Otot', pct(fs(23))),
      StatRow('Lemak', pct(fs(21))),
      StatRow('Respect', pct(fs(68))),
      StatRow('Sex appeal', pct(fs(25))),
    ]);
    sections.add(StatSection('Karakter', charRows));

    final wRows = <StatRow>[];
    for (var slot = 0; slot < 13; slot++) {
      final o = base + 0x24 + extra + slot * 0x1C;
      if (o + 16 > end(2)) break;
      final type = u32(o);
      final name = weaponNames[type];
      if (name == null) continue;
      final ammo = u32(o + 12);
      wRows.add(StatRow(name, ammo > 1 ? fmtNum(ammo) : '-'));
    }
    if (wRows.isNotEmpty) sections.add(StatSection('Senjata (amunisi)', wRows));
  }

  sections.add(StatSection('Aktivitas', [
    StatRow('Orang dibunuh', fmtNum(ist(121))),
    StatRow('Headshot', fmtNum(ist(130))),
    StatRow('Peluru ditembakkan', fmtNum(ist(126))),
    StatRow('Peluru kena sasaran', fmtNum(ist(128))),
    StatRow('Kendaraan jalan dihancurkan', fmtNum(ist(122))),
    StatRow('Bintang wanted didapat', fmtNum(ist(131))),
    StatRow('Ditangkap (busted)', fmtNum(ist(133))),
    StatRow('Kunjungan rumah sakit', fmtNum(ist(135))),
  ]));

  sections.add(StatSection('Jarak tempuh', [
    StatRow('Jalan kaki', km(fs(3))),
    StatRow('Mobil', km(fs(4))),
    StatRow('Motor', km(fs(5))),
    StatRow('Perahu', km(fs(6))),
  ]));

  // Koleksi
  final coll = <StatRow>[];
  final s20 = start(20);
  final tagCount = u32(s20);
  if (tagCount > 0 && tagCount <= 200 && s20 + 4 + tagCount <= end(20)) {
    var sprayed = 0;
    for (var i = 0; i < tagCount; i++) {
      if (d[s20 + 4 + i] == 255) sprayed++;
    }
    coll.add(StatRow('Gang tag disemprot', '$sprayed dari $tagCount'));
  }
  final s24 = start(24);
  final jumps = u32(s24);
  if (jumps > 0 && jumps <= 200 && s24 + 4 + jumps * 0x44 <= end(24)) {
    var done = 0;
    var found = 0;
    for (var i = 0; i < jumps; i++) {
      final o = s24 + 4 + i * 0x44;
      done += d[o + 0x40] != 0 ? 1 : 0;
      found += d[o + 0x41] != 0 ? 1 : 0;
    }
    coll.add(StatRow('Unique stunt jump selesai', '$done dari $jumps ($found ditemukan)'));
  }
  coll.addAll([
    StatRow('Tiram (oyster)', '${ist(243)} dari ${ist(244)}'),
    StatRow('Tapal kuda (horseshoe)', '${ist(241)} dari ${ist(242)}'),
    StatRow('Foto (snapshot)', '${ist(231)} dari ${ist(232)}'),
  ]);
  sections.add(StatSection('Koleksi', coll));

  return SaveInfo(
    progress,
    sections,
    checksumOk
        ? null
        : 'Checksum file tidak cocok. Save mungkin sudah dimodifikasi atau rusak.',
  );
} 
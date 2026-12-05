import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';

void main() => runApp(const MyFilesApp());

enum FileKind { video, audio, image, document, app, archive, other }

const Map<FileKind, String> defaultNames = {
  FileKind.video: 'Видео', FileKind.audio: 'Аудио', FileKind.image: 'Расмҳо',
  FileKind.document: 'Ҳуҷҷатҳо', FileKind.app: 'APK', FileKind.archive: 'Архивҳо',
  FileKind.other: 'Дигар',
};

class LocalFile {
  const LocalFile(this.file, this.size, this.modified);
  final File file;
  final int size;
  final DateTime modified;
  String get name => file.uri.pathSegments.isEmpty ? file.path : file.uri.pathSegments.last;
  String get extension => name.contains('.') ? name.split('.').last.toLowerCase() : '';
  FileKind get kind {
    const groups = <FileKind, Set<String>>{
      FileKind.video: {'mp4','mkv','avi','mov','webm','3gp','m4v','ts'},
      FileKind.audio: {'mp3','wav','flac','aac','ogg','m4a','opus','wma'},
      FileKind.image: {'jpg','jpeg','png','webp','gif','bmp','heic','svg','tiff'},
      FileKind.document: {'pdf','doc','docx','xls','xlsx','ppt','pptx','txt','rtf','csv','odt'},
      FileKind.app: {'apk','apks','xapk'},
      FileKind.archive: {'zip','rar','7z','tar','gz','bz2'},
    };
    for (final e in groups.entries) {
      if (e.value.contains(extension)) return e.key;
    }
    return FileKind.other;
  }
}

class MyFilesApp extends StatelessWidget {
  const MyFilesApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'MyFiles',
    theme: ThemeData(
      useMaterial3: true, brightness: Brightness.dark,
      scaffoldBackgroundColor: const Color(0xFF07111F),
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF13C8E8), brightness: Brightness.dark),
    ),
    home: const FilesHome(),
  );
}

class FilesHome extends StatefulWidget {
  const FilesHome({super.key});
  @override
  State<FilesHome> createState() => _FilesHomeState();
}

class _FilesHomeState extends State<FilesHome> {
  static const _channel = MethodChannel('myfiles/device');
  final List<LocalFile> _all = [];
  final Set<FileKind> _selected = FileKind.values.toSet();
  final _search = TextEditingController();
  final _minGb = TextEditingController();
  final Map<FileKind, String> _names = Map<FileKind, String>.from(defaultNames);
  final Map<FileKind, Set<String>> _extraExtensions = {};
  List<Map<String, String>> _trash = [];
  bool _loading = false, _permission = false, _showHidden = false;
  String _sort = 'date', _error = '';
  int _totalBytes = 0, _freeBytes = 0;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
    _checkPermission();
    _loadStorage();
  }

  @override
  void dispose() {
    _search.dispose();
    _minGb.dispose();
    super.dispose();
  }

  Future<void> _loadPreferences() async {
    final p = await SharedPreferences.getInstance();
    final names = p.getString('category_names');
    final extensions = p.getString('category_extensions');
    final trash = p.getString('trash_items');
    if (!mounted) return;
    setState(() {
      _showHidden = p.getBool('show_hidden') ?? false;
      if (names != null) {
        final map = Map<String, dynamic>.from(jsonDecode(names));
        for (final k in FileKind.values) {
          if (map[k.name] is String) _names[k] = map[k.name] as String;
        }
      }
      if (extensions != null) {
        final map = Map<String, dynamic>.from(jsonDecode(extensions));
        for (final k in FileKind.values) {
          if (map[k.name] is List) {
            _extraExtensions[k] = (map[k.name] as List)
              .map((e) => e.toString().toLowerCase().replaceAll('.', '').trim())
              .where((e) => e.isNotEmpty).toSet();
          }
        }
      }
      if (trash != null) {
        _trash = (jsonDecode(trash) as List)
          .map((e) => Map<String, String>.from(e as Map)).toList();
      }
    });
  }

  Future<void> _savePreferences() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('category_names', jsonEncode({for (final e in _names.entries) e.key.name: e.value}));
    await p.setString('category_extensions', jsonEncode({for (final e in _extraExtensions.entries) e.key.name: e.value.toList()}));
    await p.setString('trash_items', jsonEncode(_trash));
    await p.setBool('show_hidden', _showHidden);
  }

  Future<void> _loadStorage() async {
    try {
      final data = await _channel.invokeMapMethod<String, dynamic>('storageInfo');
      if (!mounted || data == null) return;
      setState(() {
        _totalBytes = (data['total'] as num?)?.toInt() ?? 0;
        _freeBytes = (data['free'] as num?)?.toInt() ?? 0;
      });
    } catch (_) {}
  }

  Future<void> _checkPermission() async {
    final status = await Permission.manageExternalStorage.status;
    if (!mounted) return;
    setState(() => _permission = status.isGranted);
    if (status.isGranted) _scan();
  }

  Future<void> _requestAccess() async {
    final status = await Permission.manageExternalStorage.request();
    if (!mounted) return;
    setState(() => _permission = status.isGranted);
    if (status.isGranted) {
      _scan();
    } else {
      await openAppSettings();
      _checkPermission();
    }
  }

  FileKind _kind(LocalFile f) {
    for (final entry in _extraExtensions.entries) {
      if (entry.value.contains(f.extension)) return entry.key;
    }
    return f.kind;
  }

  Future<void> _scan() async {
    if (_loading || !_permission) return;
    setState(() { _loading = true; _error = ''; });
    final found = <LocalFile>[];
    try {
      final root = Directory('/storage/emulated/0');
      final blocked = <String>{'Android/data', 'Android/obb'};
      final pending = <Directory>[root];
      while (pending.isNotEmpty) {
        final dir = pending.removeLast();
        final relative = dir.path.replaceFirst(root.path + '/', '');
        if (blocked.any((p) => relative == p || relative.startsWith('$p/'))) continue;
        try {
          await for (final entity in dir.list(followLinks: false)) {
            final name = entity.uri.pathSegments.isEmpty ? entity.path : entity.uri.pathSegments.last;
            if (!_showHidden && name.startsWith('.')) continue;
            if (entity.path.startsWith(root.path + '/MyFiles/Trash/')) continue;
            if (entity is Directory) {
              pending.add(entity);
            } else if (entity is File) {
              try {
                final stat = await entity.stat();
                found.add(LocalFile(entity, stat.size, stat.modified));
              } catch (_) {}
            }
          }
        } catch (_) {}
      }
      found.sort((a, b) => b.modified.compareTo(a.modified));
      _all..clear()..addAll(found);
    } catch (e) {
      _error = 'Хатои хондани файлҳо: $e';
    }
    if (mounted) setState(() => _loading = false);
  }

  List<LocalFile> get _visible {
    final query = _search.text.trim().toLowerCase();
    final gb = double.tryParse(_minGb.text.trim().replaceAll(',', '.')) ?? 0;
    final minBytes = (gb * 1024 * 1024 * 1024).round();
    final list = _all.where((f) => _selected.contains(_kind(f)) && f.size >= minBytes &&
      (query.isEmpty || f.name.toLowerCase().contains(query))).toList();
    if (_sort == 'name') list.sort((a,b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (_sort == 'size') list.sort((a,b) => b.size.compareTo(a.size));
    if (_sort == 'date') list.sort((a,b) => b.modified.compareTo(a.modified));
    return list;
  }

  String _size(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '$bytes B';
  }

  IconData _icon(FileKind k) => switch (k) {
    FileKind.video => Icons.play_circle_fill_rounded,
    FileKind.audio => Icons.music_note_rounded,
    FileKind.image => Icons.image_rounded,
    FileKind.document => Icons.description_rounded,
    FileKind.app => Icons.android_rounded,
    FileKind.archive => Icons.inventory_2_rounded,
    FileKind.other => Icons.insert_drive_file_rounded,
  };

  Color _color(FileKind k) => switch (k) {
    FileKind.video => const Color(0xFFB18CFF),
    FileKind.audio => const Color(0xFF47C7F2),
    FileKind.image => const Color(0xFF54D6A0),
    FileKind.document => const Color(0xFFFFC66D),
    FileKind.app => const Color(0xFF91D66B),
    FileKind.archive => const Color(0xFFFF8D9D),
    FileKind.other => const Color(0xFF9AAAC0),
  };

  String _date(DateTime d) => '${d.day.toString().padLeft(2,'0')}.${d.month.toString().padLeft(2,'0')}.${d.year}';


  Future<void> _openStorageDetails() async {
    await _loadStorage();
    if (!mounted || _totalBytes <= 0) return;
    final used = (_totalBytes - _freeBytes).clamp(0, _totalBytes);
    final usedPercent = used / _totalBytes * 100;
    final freePercent = _freeBytes / _totalBytes * 100;
    await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Хотираи телефон'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Пур шудааст: ${usedPercent.toStringAsFixed(1)}%', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
        const SizedBox(height: 10),
        ClipRRect(borderRadius: BorderRadius.circular(8), child: LinearProgressIndicator(
          minHeight: 12, value: usedPercent / 100,
          backgroundColor: const Color(0xFF26374B),
          color: usedPercent >= 90 ? Colors.redAccent : const Color(0xFF39C8DE),
        )),
        const SizedBox(height: 14),
        _storageLine('Истифода шудааст', _size(used), '${usedPercent.toStringAsFixed(1)}%'),
        _storageLine('Хотираи холӣ', _size(_freeBytes), '${freePercent.toStringAsFixed(1)}%'),
        _storageLine('Ҳаҷми умумӣ', _size(_totalBytes), '100%'),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Пӯшидан')),
        TextButton(onPressed: () { Navigator.pop(ctx); _loadStorage(); }, child: const Text('Навсозӣ')),
      ],
    ));
  }

  Widget _storageLine(String label, String amount, String percent) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(children: [
      Expanded(child: Text(label, style: const TextStyle(color: Color(0xFFB8C8D9)))),
      Text(amount, style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(width: 10),
      SizedBox(width: 54, child: Text(percent, textAlign: TextAlign.end,
        style: const TextStyle(color: Color(0xFF55D7E8), fontWeight: FontWeight.w700))),
    ]),
  );

  Future<void> _openFile(LocalFile item) async {
    try {
      final result = await OpenFilex.open(item.file.path);
      if (result.type != ResultType.done) {
        _message('Файл кушода нашуд: ${result.message}. Агар барнома барои ин навъи файл набошад, онро насб кун ё бо барномаи дигар кушо.');
      }
    } catch (e) {
      _message('Файл кушода нашуд: $e');
    }
  }

  Future<void> _copyToDownloads(LocalFile item) async {
    try {
      final dir = Directory('/storage/emulated/0/Download');
      await dir.create(recursive: true);
      var target = '${dir.path}/${item.name}';
      if (await File(target).exists()) {
        final dot = item.name.lastIndexOf('.');
        final base = dot > 0 ? item.name.substring(0, dot) : item.name;
        final ext = dot > 0 ? item.name.substring(dot) : '';
        target = '${dir.path}/${base}_copy_${DateTime.now().millisecondsSinceEpoch}$ext';
      }
      await item.file.copy(target);
      _message('Нусха ба Downloads сабт шуд');
    } catch (e) {
      _message('Сабт ба Downloads иҷро нашуд: $e');
    }
  }

  Future<void> _editCategory(FileKind kind) async {
    final name = TextEditingController(text: _names[kind]);
    final ext = TextEditingController(text: (_extraExtensions[kind] ?? {}).join(', '));
    await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
      title: Text('Танзими ${_names[kind]}'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, decoration: const InputDecoration(labelText: 'Номи категория')),
        TextField(controller: ext, decoration: const InputDecoration(labelText: 'Пасвандҳои иловагӣ', hintText: 'mkv, avi')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Бекор')),
        FilledButton(onPressed: () async {
          setState(() {
            if (name.text.trim().isNotEmpty) _names[kind] = name.text.trim();
            _extraExtensions[kind] = ext.text.split(',').map((e) => e.trim().toLowerCase().replaceAll('.', '')).where((e) => e.isNotEmpty).toSet();
          });
          await _savePreferences();
          if (ctx.mounted) Navigator.pop(ctx);
        }, child: const Text('Нигоҳ доштан')),
      ],
    ));
    name.dispose();
    ext.dispose();
  }

  Future<void> _rename(LocalFile item) async {
    final c = TextEditingController(text: item.name);
    final result = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Номивазкунӣ'),
      content: TextField(controller: c, autofocus: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Бекор')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Нигоҳ доштан')),
      ],
    ));
    if (result != null && result.isNotEmpty) {
      try {
        await item.file.rename('${item.file.parent.path}/$result');
        await _scan();
      } catch (e) { _message('Ном иваз нашуд: $e'); }
    }
    c.dispose();
  }

  Future<void> _copyMove(LocalFile item, bool move) async {
    final c = TextEditingController(text: '/storage/emulated/0/Download');
    final path = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: Text(move ? 'Кӯчондан' : 'Нусхабардорӣ'),
      content: TextField(controller: c, decoration: const InputDecoration(labelText: 'Роҳи ҷузвдони мақсад')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Бекор')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Иҷро')),
      ],
    ));
    if (path != null && path.isNotEmpty) {
      try {
        final dir = Directory(path);
        await dir.create(recursive: true);
        final target = '${dir.path}/${item.name}';
        if (move) { await item.file.rename(target); } else { await item.file.copy(target); }
        await _scan();
        _message(move ? 'Файл кӯчонда шуд' : 'Нусха сохта шуд');
      } catch (e) { _message('Амалиёт иҷро нашуд: $e'); }
    }
    c.dispose();
  }

  Future<void> _toTrash(LocalFile item) async {
    try {
      final dir = Directory('/storage/emulated/0/MyFiles/Trash');
      await dir.create(recursive: true);
      final target = '${dir.path}/${DateTime.now().microsecondsSinceEpoch}_${item.name}';
      await item.file.rename(target);
      _trash.add({'original': item.file.path, 'trash': target, 'name': item.name});
      await _savePreferences();
      await _scan();
      await _loadStorage();
      _message('Файл ба корзина гузошта шуд');
    } catch (e) { _message('Ба корзина гузошта нашуд: $e'); }
  }

  Future<void> _share(LocalFile item) async {
    try { await Share.shareXFiles([XFile(item.file.path)], text: item.name); }
    catch (e) { _message('Мубодила иҷро нашуд: $e'); }
  }

  Future<void> _createFolder() async {
    final c = TextEditingController();
    final name = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Сохтани ҷузвдон'),
      content: TextField(controller: c, decoration: const InputDecoration(labelText: 'Номи ҷузвдон')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Бекор')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Сохтан')),
      ],
    ));
    if (name != null && name.isNotEmpty) {
      try { await Directory('/storage/emulated/0/$name').create(recursive: true); await _scan(); }
      catch (e) { _message('Ҷузвдон сохта нашуд: $e'); }
    }
    c.dispose();
  }

  void _message(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _openSettings() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SettingsPage(
      names: _names,
      showHidden: _showHidden,
      onHiddenChanged: (v) async { setState(() => _showHidden = v); await _savePreferences(); await _scan(); },
      onEditCategory: _editCategory,
      onRefreshStorage: _loadStorage,
    )));
  }

  Future<void> _openTrash() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => TrashPage(
      items: List<Map<String,String>>.from(_trash),
      onChanged: (items) async {
        setState(() => _trash = items);
        await _savePreferences();
        await _scan();
        await _loadStorage();
      },
    )));
  }

  @override
  Widget build(BuildContext context) {
    final files = _visible;
    final used = _totalBytes - _freeBytes;
    return Scaffold(
      body: SafeArea(child: !_permission ? _accessView() : Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
          child: Row(children: [
            Container(width: 46, height: 46,
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(14),
                gradient: const LinearGradient(colors: [Color(0xFF0CCCEB), Color(0xFF2764D9)])),
              child: const Icon(Icons.folder_copy_rounded, color: Colors.white, size: 26)),
            const SizedBox(width: 10),
            const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('MyFiles', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
              Text('Менеҷери файлҳои шумо', style: TextStyle(color: Color(0xFF91A6BE), fontSize: 12)),
            ])),
            IconButton(tooltip: 'Ҷузвдони нав', onPressed: _createFolder, icon: const Icon(Icons.create_new_folder_outlined)),
            IconButton(tooltip: 'Корзина', onPressed: _openTrash, icon: const Icon(Icons.delete_outline_rounded)),
            IconButton(tooltip: 'Настройка', onPressed: _openSettings, icon: const Icon(Icons.settings_rounded)),
            IconButton(tooltip: 'Навсозӣ', onPressed: () { _scan(); _loadStorage(); }, icon: const Icon(Icons.refresh_rounded)),
          ]),
        ),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: TextField(
          controller: _search, onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: 'Ҷустуҷӯи файл...', prefixIcon: const Icon(Icons.search_rounded),
            filled: true, fillColor: const Color(0xFF101F32),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
          ),
        )),
        const SizedBox(height: 10),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(children: [
          Expanded(child: _stat('Файлҳо', '${_all.length}', Icons.folder_open_rounded)),
          const SizedBox(width: 8),
          Expanded(child: _stat('Ҳаҷми файлҳо', _size(_all.fold<int>(0,(a,b)=>a+b.size)), Icons.storage_rounded)),
        ])),
        if (_totalBytes > 0) Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 4), child: Material(
          color: const Color(0xFF101F32),
          borderRadius: BorderRadius.circular(15),
          child: InkWell(
            borderRadius: BorderRadius.circular(15),
            onTap: _openStorageDetails,
            child: Padding(padding: const EdgeInsets.all(13), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.phone_android_rounded, color: Color(0xFF4BD2E6)),
                const SizedBox(width: 8),
                const Expanded(child: Text('Хотираи телефон', style: TextStyle(fontWeight: FontWeight.w700))),
                Text('${(used / _totalBytes * 100).toStringAsFixed(1)}% пур', style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w800,
                  color: used / _totalBytes > .9 ? Colors.redAccent : const Color(0xFF55D7E8))),
                const Icon(Icons.chevron_right_rounded, color: Color(0xFF91A6BE)),
              ]),
              const SizedBox(height: 8),
              ClipRRect(borderRadius: BorderRadius.circular(8), child: LinearProgressIndicator(
                minHeight: 10, value: (used / _totalBytes).clamp(0.0, 1.0),
                backgroundColor: const Color(0xFF26374B),
                color: used / _totalBytes > .9 ? Colors.redAccent : const Color(0xFF39C8DE),
              )),
              const SizedBox(height: 6),
              Text('Истифода шудааст: ${_size(used)}  •  Холӣ: ${_size(_freeBytes)}',
                style: const TextStyle(fontSize: 11, color: Color(0xFF91A6BE))),
              const Align(alignment: Alignment.centerRight, child: Text('Барои тафсилот пахш кун ›',
                style: TextStyle(fontSize: 10, color: Color(0xFF55D7E8)))),
            ])),
          ),
        )),
        Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 5), child: Row(children: [
          const Expanded(child: Text('Категорияҳо', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          const Text('Барои танзим дароз пахш кун', style: TextStyle(fontSize: 10, color: Color(0xFF91A6BE))),
        ])),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: GridView.count(
          crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 10, mainAxisSpacing: 10, childAspectRatio: 2.7,
          children: FileKind.values.map((k) {
            final active = _selected.contains(k);
            return Material(
              color: active ? const Color(0xFF1B3445) : const Color(0xFF101F32),
              borderRadius: BorderRadius.circular(15),
              child: InkWell(
                borderRadius: BorderRadius.circular(15),
                onTap: () => setState(() { active ? _selected.remove(k) : _selected.add(k); }),
                onLongPress: () => _editCategory(k),
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 11),
                  child: Row(children: [
                    Icon(_icon(k), color: _color(k), size: 22),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_names[k] ?? k.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                    Icon(active ? Icons.check_circle : Icons.circle_outlined, size: 16, color: const Color(0xFF52D4E7)),
                  ]),
                ),
              ),
            );
          }).toList(),
        )),
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: Row(children: [
          const Text('Ҳаҷми аз', style: TextStyle(color: Color(0xFFB8C8D9))),
          const SizedBox(width: 8),
          SizedBox(width: 88, height: 40, child: TextField(
            controller: _minGb, keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(hintText: '0 GB', filled: true, fillColor: const Color(0xFF101F32),
              contentPadding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(11), borderSide: BorderSide.none)),
          )),
          const Spacer(),
          DropdownButton<String>(value: _sort, underline: const SizedBox(), items: const [
            DropdownMenuItem(value: 'date', child: Text('Сана')),
            DropdownMenuItem(value: 'size', child: Text('Ҳаҷм')),
            DropdownMenuItem(value: 'name', child: Text('Ном')),
          ], onChanged: (v) => setState(() => _sort = v ?? 'date')),
        ])),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 3), child: Row(children: [
          Text('Натиҷа: ${files.length} файл', style: const TextStyle(fontSize: 12, color: Color(0xFF91A6BE))),
          const Spacer(),
          if (_loading) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        ])),
        if (_error.isNotEmpty) Padding(padding: const EdgeInsets.all(8), child: Text(_error, style: const TextStyle(color: Colors.redAccent))),
        Expanded(child: files.isEmpty
          ? Center(child: Text(_loading ? 'Сканкунӣ...' : 'Файл ёфт нашуд', style: const TextStyle(color: Color(0xFF91A6BE))))
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
              itemCount: files.length,
              separatorBuilder: (_, __) => const SizedBox(height: 6),
              itemBuilder: (context, i) {
                final f = files[i];
                final kind = _kind(f);
                return Container(
                  decoration: BoxDecoration(color: const Color(0xFF101F32), borderRadius: BorderRadius.circular(14)),
                  child: ListTile(
                    onTap: () => _openFile(f),
                    leading: Container(width: 40, height: 40,
                      decoration: BoxDecoration(color: _color(kind).withOpacity(.15), borderRadius: BorderRadius.circular(11)),
                      child: Icon(_icon(kind), color: _color(kind))),
                    title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    subtitle: Text('${_names[kind]} • ${f.extension.toUpperCase()} • ${_date(f.modified)}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: Color(0xFF91A6BE))),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) {
                        if (v == 'rename') _rename(f);
                        if (v == 'copy') _copyMove(f, false);
                        if (v == 'move') _copyMove(f, true);
                        if (v == 'share') _share(f);
                        if (v == 'downloads') _copyToDownloads(f);
                        if (v == 'trash') _toTrash(f);
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'rename', child: Text('Номивазкунӣ')),
                        PopupMenuItem(value: 'copy', child: Text('Нусхабардорӣ')),
                        PopupMenuItem(value: 'move', child: Text('Кӯчондан')),
                        PopupMenuItem(value: 'share', child: Text('Мубодила')),
                        PopupMenuItem(value: 'downloads', child: Text('Нусха ба Downloads')),
                        PopupMenuItem(value: 'trash', child: Text('Ба корзина')),
                      ],
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Text(_size(f.size), style: const TextStyle(fontSize: 10, color: Color(0xFF55D7E8))),
                        const Icon(Icons.more_vert, size: 18),
                      ]),
                    ),
                  ),
                );
              },
            )),
      ])),
    );
  }

  Widget _stat(String title, String value, IconData icon) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: const Color(0xFF101F32), borderRadius: BorderRadius.circular(14)),
    child: Row(children: [
      Icon(icon, color: const Color(0xFF48D3E7), size: 21),
      const SizedBox(width: 8),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontSize: 10, color: Color(0xFF91A6BE))),
        const SizedBox(height: 3),
        Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
      ])),
    ]),
  );

  Widget _accessView() => Center(child: Padding(padding: const EdgeInsets.all(28), child: Column(
    mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.folder_special_rounded, size: 76, color: Color(0xFF36CBE7)),
      const SizedBox(height: 18),
      const Text('Иҷозати дастрасӣ лозим аст', textAlign: TextAlign.center,
        style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
      const SizedBox(height: 10),
      const Text('Барои скан кардани файлҳои хотираи телефон иҷозати All files access диҳед.',
        textAlign: TextAlign.center, style: TextStyle(color: Color(0xFF91A6BE), height: 1.5)),
      const SizedBox(height: 22),
      FilledButton.icon(onPressed: _requestAccess, icon: const Icon(Icons.lock_open_rounded), label: const Text('Додани иҷозат')),
    ],
  )));
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.names, required this.showHidden,
    required this.onHiddenChanged, required this.onEditCategory, required this.onRefreshStorage});
  final Map<FileKind, String> names;
  final bool showHidden;
  final ValueChanged<bool> onHiddenChanged;
  final Future<void> Function(FileKind) onEditCategory;
  final Future<void> Function() onRefreshStorage;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Настройка')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      const Text('УМУМӢ', style: TextStyle(color: Color(0xFF55D7E8), fontWeight: FontWeight.bold)),
      SwitchListTile(
        title: const Text('Нишон додани файлҳои пинҳонӣ'),
        value: showHidden, onChanged: onHiddenChanged,
      ),
      ListTile(
        leading: const Icon(Icons.storage_rounded),
        title: const Text('Навсозии маълумоти хотира'),
        onTap: onRefreshStorage,
      ),
      const SizedBox(height: 16),
      const Text('КАТЕГОРИЯҲО', style: TextStyle(color: Color(0xFF55D7E8), fontWeight: FontWeight.bold)),
      ...FileKind.values.map((k) => ListTile(
        leading: const Icon(Icons.category_outlined),
        title: Text(names[k] ?? k.name),
        subtitle: const Text('Тағйири ном ва пасвандҳои файл'),
        trailing: const Icon(Icons.edit_outlined),
        onTap: () => onEditCategory(k),
      )),
      const SizedBox(height: 12),
      const Text('Android дастрасиро ба баъзе ҷузвдонҳои системавӣ, аз ҷумла Android/data, маҳдуд мекунад.',
        style: TextStyle(fontSize: 12, color: Colors.white60)),
    ]),
  );
}

class TrashPage extends StatefulWidget {
  const TrashPage({super.key, required this.items, required this.onChanged});
  final List<Map<String, String>> items;
  final Future<void> Function(List<Map<String, String>>) onChanged;
  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  late List<Map<String, String>> _items;
  @override
  void initState() { super.initState(); _items = List<Map<String, String>>.from(widget.items); }

  Future<void> _restore(Map<String, String> item) async {
    try {
      final source = File(item['trash']!);
      final original = File(item['original']!);
      await original.parent.create(recursive: true);
      var target = original.path;
      if (await original.exists()) {
        target = '${original.parent.path}/restored_${DateTime.now().millisecondsSinceEpoch}_${original.uri.pathSegments.last}';
      }
      await source.rename(target);
      _items.remove(item);
      await widget.onChanged(_items);
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Барқарор нашуд: $e')));
    }
  }

  Future<void> _delete(Map<String, String> item) async {
    try {
      final file = File(item['trash']!);
      if (await file.exists()) await file.delete();
      _items.remove(item);
      await widget.onChanged(_items);
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Нест карда нашуд: $e')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Корзина')),
    body: _items.isEmpty
      ? const Center(child: Text('Корзина холӣ аст'))
      : ListView.builder(
          itemCount: _items.length,
          itemBuilder: (context, i) {
            final item = _items[i];
            return ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.orangeAccent),
              title: Text(item['name'] ?? 'Файл'),
              subtitle: Text(item['original'] ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: PopupMenuButton<String>(
                onSelected: (v) { if (v == 'restore') _restore(item); if (v == 'delete') _delete(item); },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'restore', child: Text('Барқарор кардан')),
                  PopupMenuItem(value: 'delete', child: Text('Несткунии доимӣ')),
                ],
              ),
            );
          },
        ),
  );
}

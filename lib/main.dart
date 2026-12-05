import 'dart:io';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:permission_handler/permission_handler.dart';

void main() => runApp(const MyFilesApp());

enum FileKind { video, audio, image, document, app, archive, other }

class LocalFile {
  const LocalFile(this.file, this.size, this.modified);
  final File file;
  final int size;
  final DateTime modified;
  String get name => file.uri.pathSegments.isEmpty ? file.path : file.uri.pathSegments.last;
  String get extension => name.contains('.') ? name.split('.').last.toLowerCase() : '';
  FileKind get kind {
    const video = {'mp4','mkv','avi','mov','webm','3gp','m4v','ts'};
    const audio = {'mp3','wav','flac','aac','ogg','m4a','opus','wma'};
    const image = {'jpg','jpeg','png','webp','gif','bmp','heic','svg','tiff'};
    const docs = {'pdf','doc','docx','xls','xlsx','ppt','pptx','txt','rtf','csv','odt'};
    const apps = {'apk','apks','xapk'};
    const archives = {'zip','rar','7z','tar','gz','bz2'};
    if (video.contains(extension)) return FileKind.video;
    if (audio.contains(extension)) return FileKind.audio;
    if (image.contains(extension)) return FileKind.image;
    if (docs.contains(extension)) return FileKind.document;
    if (apps.contains(extension)) return FileKind.app;
    if (archives.contains(extension)) return FileKind.archive;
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
      useMaterial3: true,
      brightness: Brightness.dark,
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
  final List<LocalFile> _all = [];
  final Set<FileKind> _selected = FileKind.values.toSet();
  final TextEditingController _search = TextEditingController();
  final TextEditingController _minGb = TextEditingController();
  bool _loading = false;
  bool _permission = false;
  String _sort = 'date';
  String _error = '';

  @override
  void initState() { super.initState(); _checkPermission(); }
  @override
  void dispose() { _search.dispose(); _minGb.dispose(); super.dispose(); }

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

  Future<void> _scan() async {
    if (_loading) return;
    setState(() { _loading = true; _error = ''; });
    final found = <LocalFile>[];
    try {
      final root = Directory('/storage/emulated/0');
      if (!await root.exists()) throw Exception('Хотираи дохилӣ ёфт нашуд');
      // Walk folders one by one. Android/data and Android/obb are restricted
      // by modern Android versions; skip them before trying to list their contents.
      final restricted = <String>{
        '${root.path}/Android/data',
        '${root.path}/Android/obb',
      };
      final pending = <Directory>[root];
      while (pending.isNotEmpty) {
        final directory = pending.removeLast();
        final dirPath = directory.path;
        if (restricted.any((p) => dirPath == p || dirPath.startsWith('$p/'))) continue;
        try {
          await for (final entity in directory.list(followLinks: false)) {
            final path = entity.path;
            final name = path.split('/').last;
            if (!_showHidden && name.startsWith('.')) continue;
            if (path.startsWith('/storage/emulated/0/MyFiles/Trash/')) continue;
            if (entity is Directory) {
              if (restricted.contains(path)) continue;
              pending.add(entity);
            } else if (entity is File) {
              try {
                final stat = await entity.stat();
                if (stat.type == FileSystemEntityType.file) {
                  found.add(LocalFile(entity, stat.size, stat.modified));
                }
              } catch (_) {
                // Ignore files that become unavailable while scanning.
              }
            }
          }
        } catch (_) {
          // Some Android/system folders cannot be listed. Skip that folder
          // and continue scanning the rest of the shared internal storage.
        }
      }
      found.sort((a,b) => b.modified.compareTo(a.modified));
      _all..clear()..addAll(found);
    } catch (e) { _error = 'Хатои хондани файлҳо: $e'; }
    if (mounted) setState(() => _loading = false);
  }

  List<LocalFile> get _visible {
    final q = _search.text.trim().toLowerCase();
    final gb = double.tryParse(_minGb.text.trim().replaceAll(',', '.')) ?? 0;
    final minBytes = (gb * 1024 * 1024 * 1024).round();
    final list = _all.where((f) => _selected.contains(f.kind) && f.size >= minBytes &&
      (q.isEmpty || f.name.toLowerCase().contains(q))).toList();
    switch (_sort) {
      case 'name': list.sort((a,b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())); break;
      case 'size': list.sort((a,b) => b.size.compareTo(a.size)); break;
      default: list.sort((a,b) => b.modified.compareTo(a.modified));
    }
    return list;
  }

  String _size(int bytes) {
    if (bytes >= 1024*1024*1024) return '${(bytes/(1024*1024*1024)).toStringAsFixed(2)} GB';
    if (bytes >= 1024*1024) return '${(bytes/(1024*1024)).toStringAsFixed(1)} MB';
    if (bytes >= 1024) return '${(bytes/1024).toStringAsFixed(1)} KB';
    return '$bytes B';
  }
  IconData _icon(FileKind k) => switch(k) {
    FileKind.video => Icons.play_circle_fill_rounded, FileKind.audio => Icons.music_note_rounded,
    FileKind.image => Icons.image_rounded, FileKind.document => Icons.description_rounded,
    FileKind.app => Icons.android_rounded, FileKind.archive => Icons.inventory_2_rounded,
    FileKind.other => Icons.insert_drive_file_rounded,
  };
  Color _color(FileKind k) => switch(k) {
    FileKind.video => const Color(0xFFB18CFF), FileKind.audio => const Color(0xFF47C7F2),
    FileKind.image => const Color(0xFF54D6A0), FileKind.document => const Color(0xFFFFC66D),
    FileKind.app => const Color(0xFF91D66B), FileKind.archive => const Color(0xFFFF8D9D),
    FileKind.other => const Color(0xFF9AAAC0),
  };
  String _label(FileKind k) => switch(k) {
    FileKind.video => 'Видео', FileKind.audio => 'Аудио', FileKind.image => 'Расмҳо',
    FileKind.document => 'Ҳуҷҷатҳо', FileKind.app => 'APK', FileKind.archive => 'Архивҳо',
    FileKind.other => 'Дигар',
  };
  String _date(DateTime d) => '${d.day.toString().padLeft(2,'0')}.${d.month.toString().padLeft(2,'0')}.${d.year}';

  @override
  Widget build(BuildContext context) {
    final files = _visible;
    final total = _all.fold<int>(0, (sum, f) => sum + f.size);
    return Scaffold(body: SafeArea(child: Column(children: [
      Padding(padding: const EdgeInsets.fromLTRB(20,16,20,12), child: Row(children: [
        Container(width:48,height:48,decoration:BoxDecoration(borderRadius:BorderRadius.circular(15),
          gradient:const LinearGradient(colors:[Color(0xFF0CCCEB),Color(0xFF2764D9)])),
          child:const Icon(Icons.folder_copy_rounded,color:Colors.white,size:28)),
        const SizedBox(width:12),
        const Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('MyFiles',style:TextStyle(fontSize:25,fontWeight:FontWeight.w800)),
          Text('Менеҷери файлҳои шумо',style:TextStyle(color:Color(0xFF91A6BE),fontSize:12)),
        ])),
        IconButton(tooltip:'Сохтани ҷузвдон',onPressed:_createFolder,icon:const Icon(Icons.create_new_folder_outlined)),
        IconButton(tooltip:'Корзина',onPressed:_openTrash,icon:const Icon(Icons.delete_outline_rounded)),
        IconButton(tooltip:'Настройка',onPressed:_openSettings,icon:const Icon(Icons.settings_rounded)),
        IconButton(onPressed:(){_scan();_loadStorage();},icon:const Icon(Icons.refresh_rounded)),
      ])),
      if (!_permission) Expanded(child:_accessCard()) else ...[
        Padding(padding:const EdgeInsets.symmetric(horizontal:16),child:TextField(
          controller:_search,onChanged:(_)=>setState((){}),
          decoration:InputDecoration(hintText:'Ҷустуҷӯи файл...',prefixIcon:const Icon(Icons.search_rounded),
            filled:true,fillColor:const Color(0xFF101F32),border:OutlineInputBorder(
              borderRadius:BorderRadius.circular(16),borderSide:BorderSide.none),
            suffixIcon:_search.text.isEmpty?null:IconButton(onPressed:(){_search.clear();setState((){});},icon:const Icon(Icons.close_rounded))),
        )),
        const SizedBox(height:12),
        Padding(padding:const EdgeInsets.symmetric(horizontal:16),child:Row(children:[
          Expanded(child:_statCard('Файлҳо','${_all.length}',Icons.folder_open_rounded)),
          const SizedBox(width:8),Expanded(child:_statCard('Ҳаҷми умумӣ',_size(total),Icons.storage_rounded)),
        ])),
        const SizedBox(height:10),

        if(_storageTotal>0) Padding(padding:const EdgeInsets.symmetric(horizontal:16),child:Container(
          padding:const EdgeInsets.all(14),
          decoration:BoxDecoration(color:const Color(0xFF101F32),borderRadius:BorderRadius.circular(16)),
          child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Row(children:[const Icon(Icons.phone_android_rounded,color:Color(0xFF4BD2E6)),const SizedBox(width:8),
              const Expanded(child:Text('Хотираи телефон',style:TextStyle(fontWeight:FontWeight.w700))),
              Text(_size(_storageTotal-_storageFree) + ' / ' + _size(_storageTotal),style:const TextStyle(fontSize:12))]),
            const SizedBox(height:9),
            ClipRRect(borderRadius:BorderRadius.circular(8),child:LinearProgressIndicator(
              minHeight:9,value:(_storageTotal-_storageFree)/_storageTotal,
              backgroundColor:const Color(0xFF26374B),color:(_storageTotal-_storageFree)/_storageTotal>.9?Colors.redAccent:const Color(0xFF39C8DE))),
            const SizedBox(height:7),
            Text('Истифода шудааст: ' + _size(_storageTotal-_storageFree) + '   •   Холӣ: ' + _size(_storageFree),
              style:const TextStyle(fontSize:11,color:Color(0xFF91A6BE))),
          ]))),
        const SizedBox(height:12),
        Padding(padding:const EdgeInsets.fromLTRB(16,10,16,8),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          const Text('Филтр аз рӯйи намуд',style:TextStyle(fontWeight:FontWeight.w700,fontSize:18)),
          const SizedBox(height:12),
          GridView.count(
            crossAxisCount:2,
            shrinkWrap:true,
            physics:const NeverScrollableScrollPhysics(),
            crossAxisSpacing:12,
            mainAxisSpacing:12,
            childAspectRatio:2.55,
            children:FileKind.values.map((k){
              final active = _selected.contains(k);
              return Material(
                color:active?const Color(0xFF1B3445):const Color(0xFF101F32),
                borderRadius:BorderRadius.circular(17),
                child:InkWell(
                  borderRadius:BorderRadius.circular(17),
                  onTap:()=>setState(()=>active?_selected.remove(k):_selected.add(k)),
                  onLongPress:()=>_editCategory(k),
                  child:Padding(
                    padding:const EdgeInsets.symmetric(horizontal:14,vertical:10),
                    child:Row(children:[
                      Container(width:38,height:38,
                        decoration:BoxDecoration(color:_color(k).withOpacity(.18),borderRadius:BorderRadius.circular(12)),
                        child:Icon(_icon(k),color:_color(k),size:22)),
                      const SizedBox(width:10),
                      Expanded(child:Text(_label(k),maxLines:2,overflow:TextOverflow.ellipsis,
                        style:const TextStyle(fontSize:14,fontWeight:FontWeight.w600))),
                      Icon(active?Icons.check_circle_rounded:Icons.circle_outlined,
                        size:18,color:active?const Color(0xFF52D4E7):const Color(0xFF71849B)),
                    ]),
                  ),
                ),
              );
            }).toList(),
          ),
        ])),
        Padding(padding:const EdgeInsets.fromLTRB(16,4,16,8),child:Row(children:[
          const Text('Ҳаҷми аз',style:TextStyle(color:Color(0xFFB8C8D9))),
          const SizedBox(width:8),
          SizedBox(width:86,height:42,child:TextField(controller:_minGb,
            keyboardType:const TextInputType.numberWithOptions(decimal:true),onChanged:(_)=>setState((){}),
            decoration:InputDecoration(hintText:'0',suffixText:'GB',filled:true,
              contentPadding:const EdgeInsets.symmetric(horizontal:10,vertical:8),fillColor:const Color(0xFF101F32),
              border:OutlineInputBorder(borderRadius:BorderRadius.circular(12),borderSide:BorderSide.none)))),
          const Spacer(),
          DropdownButton<String>(value:_sort,underline:const SizedBox(),items:const[
            DropdownMenuItem(value:'date',child:Text('Сана')),DropdownMenuItem(value:'size',child:Text('Ҳаҷм')),
            DropdownMenuItem(value:'name',child:Text('Ном'))],
            onChanged:(v)=>setState(()=>_sort=v??'date')),
        ])),
        Padding(padding:const EdgeInsets.symmetric(horizontal:20,vertical:2),child:Row(children:[
          Text('Натиҷа: ${files.length} файл',style:const TextStyle(color:Color(0xFF91A6BE),fontSize:12)),
          const Spacer(),if(_loading) const SizedBox(width:14,height:14,child:CircularProgressIndicator(strokeWidth:2)),
        ])),
        if(_error.isNotEmpty) Padding(padding:const EdgeInsets.all(12),child:Text(_error,style:const TextStyle(color:Colors.redAccent))),
        Expanded(child:_loading&&_all.isEmpty?const Center(child:CircularProgressIndicator()):
          files.isEmpty?Center(child:Text(_all.isEmpty?'Файлҳо ҳоло скан нашудаанд':'Файл ёфт нашуд',
            style:const TextStyle(color:Color(0xFF91A6BE)))):
          ListView.separated(padding:const EdgeInsets.fromLTRB(16,4,16,20),itemCount:files.length,
            separatorBuilder:(_,__)=>const SizedBox(height:7),
            itemBuilder:(context,i){
              final f=files[i];
              return Container(decoration:BoxDecoration(color:const Color(0xFF101F32),borderRadius:BorderRadius.circular(15)),
                child:ListTile(onTap:()=>OpenFilex.open(f.file.path),
                  leading:Container(width:43,height:43,decoration:BoxDecoration(
                    color:_color(f.kind).withOpacity(.13),borderRadius:BorderRadius.circular(12)),
                    child:Icon(_icon(_kindOf(f)),color:_color(_kindOf(f))),
                  title:Text(f.name,maxLines:1,overflow:TextOverflow.ellipsis,
                    style:const TextStyle(fontWeight:FontWeight.w600,fontSize:14)),
                  subtitle:Text('${_label(_kindOf(f))} • ${f.extension.toUpperCase()} • ${_date(f.modified)}',
                    maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:11,color:Color(0xFF91A6BE))),
                  trailing:PopupMenuButton<String>(
                    onSelected:(v){
                      if(v=='rename') _renameFile(f);
                      if(v=='copy') _copyOrMove(f,move:false);
                      if(v=='move') _copyOrMove(f,move:true);
                      if(v=='share') _shareFile(f);
                      if(v=='trash') _moveToTrash(f);
                    },
                    itemBuilder:(_)=>const [
                      PopupMenuItem(value:'rename',child:Text('Номро иваз кардан')),
                      PopupMenuItem(value:'copy',child:Text('Нусхабардорӣ')),
                      PopupMenuItem(value:'move',child:Text('Кӯчондан')),
                      PopupMenuItem(value:'share',child:Text('Мубодила кардан')),
                      PopupMenuItem(value:'trash',child:Text('Ба корзина')),
                    ],
                    child:Column(mainAxisAlignment:MainAxisAlignment.center,crossAxisAlignment:CrossAxisAlignment.end,children:[
                      Text(_size(f.size),style:const TextStyle(fontSize:11,fontWeight:FontWeight.w700,color:Color(0xFF55D7E8))),
                      const Icon(Icons.more_vert,size:18,color:Color(0xFF91A6BE)),
                    ])),
                ));
            })),
      ],
    ])));
  }

  Widget _statCard(String title,String value,IconData icon)=>Container(padding:const EdgeInsets.all(12),
    decoration:BoxDecoration(color:const Color(0xFF101F32),borderRadius:BorderRadius.circular(15)),
    child:Row(children:[Icon(icon,color:const Color(0xFF48D3E7),size:22),const SizedBox(width:9),
      Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(title,style:const TextStyle(fontSize:10,color:Color(0xFF91A6BE))),const SizedBox(height:3),
        Text(value,maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:16,fontWeight:FontWeight.w800)),
      ]))]));
  Widget _accessCard()=>Center(child:Padding(padding:const EdgeInsets.all(28),child:Column(mainAxisSize:MainAxisSize.min,children:[
    const Icon(Icons.folder_special_rounded,size:78,color:Color(0xFF36CBE7)),const SizedBox(height:18),
    const Text('Иҷозати дастрасӣ лозим аст',textAlign:TextAlign.center,style:TextStyle(fontSize:21,fontWeight:FontWeight.w800)),
    const SizedBox(height:10),
    const Text('Барои ёфтани видео, аудио, расмҳо ва дигар файлҳои хотираи телефон, ба MyFiles иҷозати “All files access” диҳед.',
      textAlign:TextAlign.center,style:TextStyle(color:Color(0xFF91A6BE),height:1.5)),
    const SizedBox(height:22),FilledButton.icon(onPressed:_requestAccess,icon:const Icon(Icons.lock_open_rounded),label:const Text('Додани иҷозат')),
  ])));
}


class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key,required this.showHidden,required this.onHiddenChanged,
    required this.onEditCategory,required this.categoryNames,required this.onRefreshStorage});
  final bool showHidden;
  final ValueChanged<bool> onHiddenChanged;
  final Future<void> Function(FileKind) onEditCategory;
  final Map<FileKind,String> categoryNames;
  final VoidCallback onRefreshStorage;
  @override
  Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const Text('Настройка')),
    body:ListView(padding:const EdgeInsets.all(16),children:[
      const Text('Умумӣ',style:TextStyle(fontWeight:FontWeight.bold,color:Color(0xFF55D7E8))),
      SwitchListTile(title:const Text('Нишон додани файлҳои пинҳонӣ'),
        subtitle:const Text('Файлҳо ва ҷузвдонҳое, ки номашон бо нуқта сар мешавад'),
        value:showHidden,onChanged:onHiddenChanged),
      ListTile(leading:const Icon(Icons.refresh),title:const Text('Навсозии маълумоти хотира'),
        onTap:onRefreshStorage),
      const SizedBox(height:18),
      const Text('Идоракунии категорияҳо',style:TextStyle(fontWeight:FontWeight.bold,color:Color(0xFF55D7E8))),
      const SizedBox(height:6),
      const Text('Категорияро интихоб кун, то ном ё пасвандҳои файлро тағйир диҳӣ.'),
      ...FileKind.values.map((k)=>ListTile(
        leading:const Icon(Icons.category_outlined),title:Text(categoryNames[k]??k.name),
        subtitle:const Text('Ном ва пасвандҳои файлро тағйир додан'),
        trailing:const Icon(Icons.edit_outlined),onTap:()=>onEditCategory(k))),
      const SizedBox(height:18),
      const Text('Эзоҳ: дастрасии ҷузвдонҳои муҳофизатшудаи Android аз ҷониби худи система маҳдуд мешавад.',
        style:TextStyle(color:Colors.white60,fontSize:12)),
    ]));
}

class TrashPage extends StatefulWidget {
  const TrashPage({super.key,required this.items,required this.onChanged});
  final List<Map<String,String>> items;
  final Future<void> Function(List<Map<String,String>>) onChanged;
  @override
  State<TrashPage> createState()=>_TrashPageState();
}
class _TrashPageState extends State<TrashPage> {
  late List<Map<String,String>> items;
  @override
  void initState(){super.initState();items=List<Map<String,String>>.from(widget.items);}
  Future<void> _restore(Map<String,String> item) async {
    try {
      final source=File(item['trash']!);
      final original=item['original']!;
      final parent=Directory(File(original).parent.path); await parent.create(recursive:true);
      var target=original;
      if(await File(target).exists()) {
        final f=File(original);
        target=f.parent.path + '/restored_' + DateTime.now().millisecondsSinceEpoch.toString() + '_' + f.uri.pathSegments.last;
      }
      await source.rename(target);
      items.remove(item); await widget.onChanged(items);
      if(mounted)setState((){});
    } catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Барқарор нашуд: $e')));}
  }
  Future<void> _delete(Map<String,String> item) async {
    try {
      final f=File(item['trash']!); if(await f.exists()) await f.delete();
      items.remove(item); await widget.onChanged(items); if(mounted)setState((){});
    } catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('Нест карда нашуд: $e')));}
  }
  @override
  Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('Корзина')),
    body:items.isEmpty?const Center(child:Text('Корзина холӣ аст')):ListView.builder(
      itemCount:items.length,itemBuilder:(ctx,i){
        final item=items[i];
        return ListTile(leading:const Icon(Icons.delete_outline,color:Colors.orangeAccent),
          title:Text(item['name']??'Файл'),subtitle:Text(item['original']??'',maxLines:1,overflow:TextOverflow.ellipsis),
          trailing:PopupMenuButton<String>(onSelected:(v)=>v=='restore'?_restore(item):_delete(item),
            itemBuilder:(_)=>const [PopupMenuItem(value:'restore',child:Text('Барқарор кардан')),
              PopupMenuItem(value:'delete',child:Text('Нест кардани доимӣ'))]));
      }));
}

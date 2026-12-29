import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../../features/image_studio/image_studio_engine.dart';
import '../../../features/image_studio/image_studio_raster.dart';
import 'comic_image_metadata.dart';
import 'comic_continuity.dart';

class _DescriptorDraft {
  _DescriptorDraft(ComicStateDescriptor value)
    : id = value.id, actor = value.castIndex,
      text = TextEditingController(text: value.description);
  final String id;
  final int? actor;
  final TextEditingController text;
  ComicStateDescriptor value() => ComicStateDescriptor(id, text.text.trim(), castIndex: actor);
}

class _PanelDraft {
  _PanelDraft(String action, ComicPanelState state)
    : action = TextEditingController(text: action),
      transition = TextEditingController(text: state.transition),
      location = state.locationId, props = state.propIds.toList(),
      wardrobe = state.wardrobeIds.toList();
  final TextEditingController action, transition;
  String location;
  final List<String> props, wardrobe;
  final List<int> angles = [];
  bool locationPhotoRemoved = false;
}

/// The story model proposes data; the owner reviews/edits it before the
/// existing illustration request. Location photos are entirely optional.
class ComicContinuityEditor extends StatefulWidget {
  const ComicContinuityEditor({super.key, required this.initial,
    required this.actions, required this.ownerLocation, required this.casts,
    required this.names, required this.translate, required this.preflight,
    this.capturePhoto, this.previousReview, this.recoveryNeedsReview = false,
    this.recoveryReason, this.recoveryPanel});
  final ComicContinuityPlan? initial;
  final List<String> actions, names;
  final String ownerLocation;
  final List<List<int>> casts;
  final String Function(String) translate;
  final void Function(ComicContinuityReview) preflight;
  final Future<XFile?> Function()? capturePhoto;
  final ComicContinuityReview? previousReview;
  final bool recoveryNeedsReview;
  final String? recoveryReason;
  final int? recoveryPanel;
  @override
  State<ComicContinuityEditor> createState() => _ComicContinuityEditorState();
}

class _ComicContinuityEditorState extends State<ComicContinuityEditor> {
  final locations = <_DescriptorDraft>[], props = <_DescriptorDraft>[],
      wardrobe = <_DescriptorDraft>[];
  final panels = <_PanelDraft>[];
  final photos = <String,List<Uint8List>>{};
  final thumbnails = <String,List<Uint8List>>{};
  bool picking = false;
  bool get needsPhotoReview => panels.any((panel) => panel.locationPhotoRemoved);
  String? error;
  String tr(String source) => widget.translate(source);
  bool get offersCamera => widget.capturePhoto != null ||
    (kIsWeb && (defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS));
  int get photoCount => photos.values.fold(0, (n, rows) => n + rows.length);
  int get photoBytes => photos.values.fold(0, (n, rows) =>
    n + rows.fold(0, (size, bytes) => size + bytes.length));

  @override
  void initState() {
    super.initState();
    final previous = widget.previousReview;
    final initial = previous?.plan ?? widget.initial;
    final actions = previous?.actions ?? widget.actions;
    if (initial == null) {
      // Only the owner's exact text seeds a legacy location. No guessed props.
      locations.add(_DescriptorDraft(ComicStateDescriptor('L1', widget.ownerLocation)));
      for (final action in actions) {
        panels.add(_PanelDraft(action, const ComicPanelState(locationId: 'L1',
          propIds: [], wardrobeIds: [], transition: '')));
      }
    } else {
      locations.addAll(initial.locations.map(_DescriptorDraft.new));
      props.addAll(initial.props.map(_DescriptorDraft.new));
      wardrobe.addAll(initial.wardrobe.map(_DescriptorDraft.new));
      for (var i = 0; i < actions.length; i++) {
        panels.add(_PanelDraft(actions[i], initial.panels[i]));
      }
    }
    if (previous != null && previous.plan != null) {
      photos.addAll(previous.locationPhotos.map((id, rows) => MapEntry(id, rows.toList())));
      thumbnails.addAll(previous.locationThumbnails.map((id, rows) => MapEntry(id, rows.toList())));
      for (var i = 0; i < panels.length; i++) {
        panels[i].angles.addAll(previous.angles[i]);
      }
    }
  }

  @override
  void dispose() {
    for (final row in [...locations, ...props, ...wardrobe]) { row.text.dispose(); }
    for (final panel in panels) { panel.action.dispose(); panel.transition.dispose(); }
    photos.clear(); thumbnails.clear();
    super.dispose();
  }

  Future<void> _pick(String location, {bool camera = false}) async {
    if (picking) return;
    final count = photos[location]?.length ?? 0;
    if (count >= 3 || photoCount >= 6) return;
    setState(() { picking = true; error = null; });
    try {
      final sources = <(int, Stream<List<int>>)>[];
      if (camera) {
        final capture = widget.capturePhoto;
        final photo = await (capture != null ? capture() : ImagePicker().pickImage(
          source: ImageSource.camera, preferredCameraDevice: CameraDevice.rear));
        if (photo == null || !mounted) return;
        sources.add((await photo.length(), photo.openRead()));
      } else {
        final selection = await FilePicker.platform.pickFiles(
          type: FileType.custom, allowedExtensions: ['jpg','jpeg','png','webp'],
          allowMultiple: true, withData: false, withReadStream: true);
        if (selection == null || !mounted) return;
        for (final file in selection.files) {
          if (file.readStream == null) throw const FormatException('Image unavailable');
          sources.add((file.size, file.readStream!));
        }
      }
      if (!mounted) return;
      if (sources.isEmpty || sources.length + count > 3 ||
          sources.length + photoCount > 6) throw const FormatException('Photo count');
      const limit = ImageStudioEngine.maxImageBytes;
      var remaining = limit - photoBytes; // aggregate original bytes, not just each file.
      final added = <Uint8List>[], previews = <Uint8List>[];
      for (final (size, stream) in sources) {
        if (size <= 0 || size > remaining) throw const FormatException('Photo budget');
        final contents = BytesBuilder(copy:false);
        await for (final chunk in stream) {
          if (!mounted) return;
          if (contents.length + chunk.length > size ||
              contents.length + chunk.length > remaining) throw const FormatException('Photo budget');
          contents.add(chunk);
        }
        final bytes = contents.takeBytes();
        if (bytes.length != size) throw const FormatException('Photo size');
        // Validate container dimensions BEFORE the decoder, sequentially.
        comicReferenceSize(bytes);
        final thumbnail = await ImageStudioRaster.apply(bytes,
          ImageStudioRasterOperation.resize, maxSide: 128);
        final (w, h) = comicIntrinsicSize(thumbnail);
        if (w > 128 || h > 128) throw const FormatException('Thumbnail size');
        if (!mounted) return;
        previews.add(thumbnail);
        added.add(bytes);
        remaining -= bytes.length;
      }
      if (mounted) setState(() {
        photos.putIfAbsent(location, () => []).addAll(added);
        thumbnails.putIfAbsent(location, () => []).addAll(previews);
      });
    } catch (failure) {
      if (mounted) setState(() => error = camera && failure is! FormatException
        ? 'Fotocamera non disponibile. Puoi scegliere una foto dalla galleria.'
        : 'Massimo 3 foto per luogo, 6 in totale, 20 MB complessivi e 4096 pixel per lato; JPG, PNG o WebP validi.');
    } finally { if (mounted) setState(() => picking = false); }
  }

  ComicContinuityReview _review({bool raw = false}) {
    final actions = List<String>.unmodifiable(panels.map((panel) => panel.action.text.trim()));
    final ComicContinuityPlan? plan = raw ? null : ComicContinuityPlan(
      locations: List<ComicStateDescriptor>.unmodifiable(locations.map((row) => row.value())),
      props: List<ComicStateDescriptor>.unmodifiable(props.map((row) => row.value())),
      wardrobe: List<ComicStateDescriptor>.unmodifiable(wardrobe.map((row) => row.value())),
      panels: List<ComicPanelState>.unmodifiable(panels.map((panel) => ComicPanelState(
        locationId: panel.location, propIds: List<String>.unmodifiable(panel.props),
        wardrobeIds: List<String>.unmodifiable(panel.wardrobe),
        transition: panel.transition.text.trim()))));
    return ComicContinuityReview(plan: plan, actions: actions,
      locationPhotos: raw ? const <String,List<Uint8List>>{} :
        Map<String,List<Uint8List>>.unmodifiable(photos.map((key, rows) =>
          MapEntry(key, List<Uint8List>.unmodifiable(rows)))),
      locationThumbnails: raw ? const <String,List<Uint8List>>{} :
        Map<String,List<Uint8List>>.unmodifiable(thumbnails.map((key, rows) =>
          MapEntry(key, List<Uint8List>.unmodifiable(rows)))),
      angles: List<List<int>>.unmodifiable(panels.map((panel) =>
        raw ? const <int>[] : List<int>.unmodifiable(panel.angles))));
  }

  void _confirm({bool raw = false}) {
    if (picking || needsPhotoReview || (widget.recoveryNeedsReview && raw)) return;
    try {
      final review = _review(raw: raw);
      if (widget.recoveryNeedsReview && review.plan == null) {
        throw StateError('Stato del fumetto non valido. Verifica luoghi, oggetti e transizioni.');
      }
      widget.preflight(review);
      Navigator.pop(context, review);
    } catch (_) {
      setState(() => error =
        'Verifica transizioni, personaggi, foto e limite del testo prima di generare.');
    }
  }

  Widget descriptor(_DescriptorDraft row, int max) => TextField(
    key: ValueKey('comic_state_${row.id}'), controller: row.text, maxLength: max,
    enabled: !picking, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: row.actor == null
      ? row.id : '${row.id} · C${row.actor! + 1} · ${widget.names[row.actor!]}'));

  void _removeLocationPhoto(String location, int index) {
    final rows = photos[location];
    if (picking || rows == null || index < 0 || index >= rows.length) return;
    setState(() {
      rows.removeAt(index);
      final previews = thumbnails[location];
      if (previews != null && index < previews.length) {
        previews.removeAt(index);
      }
      if (rows.isEmpty) {
        photos.remove(location);
        thumbnails.remove(location);
      }
      // Preserve the actual surviving images and their selection order.
      // Indices belong to this location only.
      for (final panel in panels.where((p) => p.location == location)) {
        if (panel.angles.contains(index)) panel.locationPhotoRemoved = true;
        final remaining = [
          for (final angle in panel.angles)
            if (angle != index) angle > index ? angle - 1 : angle,
        ];
        panel.angles
          ..clear()
          ..addAll(remaining);
      }
    });
  }

  Widget _location(_DescriptorDraft row) {
    final rows = photos[row.id] ?? const <Uint8List>[];
    final enabled = !picking && rows.length < 3 && photoCount < 6;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      descriptor(row, 80),
      Wrap(spacing: 8, runSpacing: 4, children: [
        if (offersCamera) OutlinedButton.icon(
          onPressed: enabled ? () => _pick(row.id, camera:true) : null,
          icon: const Icon(Icons.camera_alt_outlined), label: Text(tr('Scatta una foto'))),
        OutlinedButton.icon(onPressed: enabled ? () => _pick(row.id) : null,
          icon: const Icon(Icons.photo_library_outlined), label: Text(tr('Aggiungi foto del luogo'))),
        if (rows.isNotEmpty) TextButton(onPressed: picking ? null : () => setState(() {
          photos.remove(row.id); thumbnails.remove(row.id);
          for (final panel in panels.where((p) => p.location == row.id)) {
            if (panel.angles.isNotEmpty) panel.locationPhotoRemoved = true;
            panel.angles.clear();
          }
        }), child: Text(tr('Rimuovi foto del luogo'))),
      ]),
      Wrap(spacing: 8, children: [
        for (var i = 0; i < rows.length; i++)
          Column(mainAxisSize: MainAxisSize.min, children: [
            if (i < (thumbnails[row.id]?.length ?? 0))
              Image.memory(thumbnails[row.id]![i], width:84, height:64, fit:BoxFit.contain,
                errorBuilder: (_, __, ___) => Text(tr('Anteprima non disponibile.')))
            else Text(tr('Anteprima non disponibile.')),
            Text('${row.id} · ${tr('Foto')} ${i+1}'),
            IconButton(
              key: ValueKey('comic_location_remove_${row.id}_$i'),
              tooltip: '${tr('Rimuovi')} · ${row.id} ${tr('Foto')} ${i+1}',
              onPressed: picking ? null : () => _removeLocationPhoto(row.id, i),
              icon: const Icon(Icons.delete_outline)),
          ]),
      ]),
    ]);
  }

  String _selectedWardrobe(_PanelDraft panel, int actor) {
    for (final id in panel.wardrobe) {
      if (wardrobe.any((row) => row.id == id && row.actor == actor)) return id;
    }
    return '';
  }

  Widget _panel(int i) {
    final panel = panels[i], cast = widget.casts[i];
    final remaining = 4 - cast.length;
    final rows = photos[panel.location] ?? const <Uint8List>[];
    return Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${tr('Vignetta')} ${i+1} · ${cast.map((actor) => 'C${actor+1}').join(', ')}',
          style: Theme.of(context).textTheme.titleMedium),
        DropdownButtonFormField<String>(key: ValueKey('comic_place_$i'),
          initialValue:panel.location,isExpanded:true,
          decoration:InputDecoration(labelText:tr('Luogo')),
          items:[for(final row in locations) DropdownMenuItem(
            value:row.id,child:Text('${row.id} · ${row.text.text}',overflow:TextOverflow.ellipsis))],
          onChanged:picking?null:(value){if(value!=null)setState(() {
            if(panel.location!=value) {
               panel.location=value;panel.angles.clear();panel.locationPhotoRemoved=false;
             }
          });}),
        if (props.isNotEmpty) ...[
          Text(tr('Oggetti visibili')),
          Wrap(spacing:6, children:[for(final row in props) FilterChip(
            label:Text(row.id),selected:panel.props.contains(row.id),
            onSelected:picking?null:(selected)=>setState(() {
              if(selected) {panel.props.add(row.id);} else {panel.props.remove(row.id);}
            }))]),
        ],
        for(final actor in cast)
          if(wardrobe.any((row)=>row.actor==actor))
            DropdownButtonFormField<String>(
              key:ValueKey('comic_wardrobe_${i}_$actor'),
              initialValue:_selectedWardrobe(panel, actor),
              isExpanded:true,decoration:InputDecoration(labelText:'C${actor+1} · ${widget.names[actor]}'),
              items:[DropdownMenuItem(value:'',child:Text(tr('Come nel ritratto'))),
                for(final row in wardrobe.where((row)=>row.actor==actor))
                  DropdownMenuItem(value:row.id,child:Text('${row.id} · ${row.text.text}',overflow:TextOverflow.ellipsis))],
              onChanged:picking?null:(value){if(value!=null)setState(() {
                panel.wardrobe.removeWhere((id)=>wardrobe.any((row)=>row.id==id&&row.actor==actor));
                if(value.isNotEmpty)panel.wardrobe.add(value);
              });}),
        TextField(key:ValueKey('comic_action_$i'),controller:panel.action,
          maxLength:320,maxLines:3,enabled:!picking,decoration:InputDecoration(labelText:tr('Azione della vignetta'))),
        TextField(key:ValueKey('comic_transition_$i'),controller:panel.transition,
          maxLength:100,enabled:!picking,decoration:InputDecoration(labelText:tr('Motivo del cambiamento (se cambia lo stato)'))),
        Text('${tr('Foto del luogo facoltative')}: ${panel.angles.length}/$remaining'),
        if (panel.locationPhotoRemoved)
          Text(tr('Una foto selezionata è stata rimossa. Controlla le foto rimaste prima di confermare.')),
        if(rows.isNotEmpty)
          Wrap(spacing:6,children:[for(var n=0;n<rows.length;n++) FilterChip(
            key:ValueKey('comic_angle_${i}_$n'),label:Text('${tr('Foto')} ${n+1}'),
            selected:panel.angles.contains(n),
            onSelected:picking||(!panel.angles.contains(n)&&panel.angles.length>=remaining)
              ?null:(selected)=>setState(() {
                if(selected){panel.angles.add(n);}else{panel.angles.remove(n);}
              }))]),
      ],
    )));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title:Text(tr('Rivedi continuità del fumetto')),
    content:SizedBox(width:650,child:SingleChildScrollView(child:Column(
      crossAxisAlignment:CrossAxisAlignment.stretch,mainAxisSize:MainAxisSize.min,children:[
        Text(tr('Verifica i luoghi, gli oggetti e gli abiti. Modifica ogni descrizione una sola volta; resta uguale nelle vignette che la usano.')),
        Text(tr('Le foto del luogo sono facoltative. Restano locali fino alla conferma; invieremo solo quelle selezionate con la vignetta. Massimo 4 immagini totali, senza togliere personaggi.')),
        if(widget.recoveryNeedsReview) ...[
          Text(tr('Lo stato non valido generato dall’IA è stato scartato. Devi verificare e modificare luoghi, oggetti e abiti prima di confermare.')),
          if(widget.recoveryReason != null)
            Text('${tr('Codice diagnostico')}: ${widget.recoveryReason}'
              '${widget.recoveryPanel == null ? '' : ' · ${tr('Vignetta')} ${widget.recoveryPanel}/${widget.actions.length}'}',
              style: Theme.of(context).textTheme.bodySmall),
        ] else if(widget.initial==null)Text(tr('Storyboard senza stato verificabile: aggiungi descrizioni oppure scegli esplicitamente la modalità senza continuità.')),
        const Divider(),Text(tr('Luoghi')),
        for(final row in locations)_location(row),
        if(locations.length<4) TextButton(onPressed:picking?null:()=>setState(() {
          locations.add(_DescriptorDraft(ComicStateDescriptor('L${locations.length+1}','')));
        }),child:Text(tr('Aggiungi luogo'))),
        const Divider(),Text(tr('Oggetti')),
        for(final row in props)descriptor(row,50),
        if(props.length<6)TextButton(onPressed:picking?null:()=>setState(() {
          props.add(_DescriptorDraft(ComicStateDescriptor('P${props.length+1}','')));
        }),child:Text(tr('Aggiungi oggetto'))),
        const Divider(),Text(tr('Abiti')),
        for(final row in wardrobe)descriptor(row,50),
        if(wardrobe.length<8)Wrap(children:[for(var actor=0;actor<widget.names.length;actor++)
          TextButton(onPressed:picking?null:()=>setState(() {
            wardrobe.add(_DescriptorDraft(ComicStateDescriptor('W${wardrobe.length+1}','',castIndex:actor)));
          }),child:Text('${tr('Aggiungi abito')} C${actor+1}'))]),
        for(var i=0;i<panels.length;i++)_panel(i),
        if(picking)const LinearProgressIndicator(),
        if(error!=null)Text(tr(error!),style:const TextStyle(color:Colors.orange)),
      ],
    ))),
    actions:[
      TextButton(onPressed:picking?null:()=>Navigator.pop(context),child:Text(tr('Annulla'))),
      if (needsPhotoReview) TextButton(
        key: const Key('comic_ack_location_removal'),
        onPressed: picking ? null : () => setState(() {
          for (final panel in panels) { panel.locationPhotoRemoved = false; }
        }), child: Text(tr('Confermo le foto del luogo rimaste'))),
      if(widget.initial==null&&!widget.recoveryNeedsReview)TextButton(onPressed:picking||needsPhotoReview?null:()=>_confirm(raw:true),
        child:Text(tr('Genera senza stato né foto (continuità non verificata)'))),
      FilledButton(key:const Key('comic_confirm_continuity'),onPressed:picking||needsPhotoReview?null:()=>_confirm(),
        child:Text(tr('Conferma stato e genera'))),
    ],
  );
}

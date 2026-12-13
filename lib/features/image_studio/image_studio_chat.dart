import 'dart:io';
import 'dart:typed_data';

import 'package:ai_orchestrator/features/image_studio/image_studio_engine.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_local_runtime.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_raster.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_setup.dart';

enum ImageChatAction { create, edit, raster }

/// Conservative commands, not a classifier for arbitrary questions about art.
/// Local processing only; no provider credentials or image uploads here.
class ImageChatIntent {
  const ImageChatIntent(this.action, {this.raster});
  final ImageChatAction action;
  final ImageStudioRasterOperation? raster;

  static ImageChatIntent? parse(String prompt, {required bool hasReference}) {
    final s = prompt.trim().toLowerCase();
    if (s.isEmpty || s.endsWith('?')) return null;
    if (hasReference) {
      final operations = <RegExp, ImageStudioRasterOperation>{
        RegExp(r'^(ruota (?:la foto |l.immagine )?(?:a )?destra|rotate (?:the image )?right|tourne (?:la photo )?à droite|gira (?:la foto )?a la derecha)[.!]?$'): ImageStudioRasterOperation.rotateRight,
        RegExp(r'^(ruota (?:la foto |l.immagine )?(?:a )?sinistra|rotate (?:the image )?left|tourne (?:la photo )?à gauche|gira (?:la foto )?a la izquierda)[.!]?$'): ImageStudioRasterOperation.rotateLeft,
        RegExp(r'^(specchia(?: la foto| l.immagine)?|mirror(?: the image)?|flip horizontally|inverse horizontalement|voltea horizontalmente)[.!]?$'): ImageStudioRasterOperation.mirror,
        RegExp(r'^(aumenta (?:la )?(?:luminosità|esposizione)|schiarisci(?: la foto)?|brighten(?: the image)?|éclaircis(?: la photo)?|aclara(?: la foto)?)[.!]?$'): ImageStudioRasterOperation.brighten,
        RegExp(r'^(riduci (?:la )?(?:luminosità|esposizione)|scurisci(?: la foto)?|darken(?: the image)?|assombris(?: la photo)?|oscurece(?: la foto)?)[.!]?$'): ImageStudioRasterOperation.darken,
        RegExp(r'^(riduci (?:le )?dimensioni(?: della foto)?|resize(?: the image)?|redimensionne(?: la photo)?|reduce el tamaño)[.!]?$'): ImageStudioRasterOperation.resize,
      };
      for (final entry in operations.entries) {
        if (entry.key.hasMatch(s)) {
          return ImageChatIntent(ImageChatAction.raster, raster: entry.value);
        }
      }
    }
    final create = RegExp(r'^(crea|genera|disegna|realizza|create|generate|draw|crée|génère|dessine|crea|genera|dibuja)\s+(?:(?:un|una|uno|un.a|a|an|une|the|la|il|el)\s+)?(?:immagin[ei]|foto(?:grafia)?|illustrazione|ritratto|disegno|personaggio|sprite|icona|image|photo(?:graph)?|illustration|portrait|drawing|character|icon|dessin|personnage|illustration|imagen|fotografía|ilustración|retrato|personaje|icono)\b');
    if (create.hasMatch(s)) {
      return const ImageChatIntent(ImageChatAction.create);
    }
    final explicitEdit = RegExp(r'^(modifica|trasforma|ritocca|edit|transform|retouch|modifie|transforme|retouche|modifica|transforma|retoca)\s+(?:(?:questa|questo|la|il|l.|this|the|cette|ce|le|la|esta|este|el)\s*)?(?:foto|immagine|fotografia|disegno|image|photo|drawing|dessin|imagen|dibujo)\b');
    if (explicitEdit.hasMatch(s)) {
      return const ImageChatIntent(ImageChatAction.edit);
    }
    if (hasReference && RegExp(r'^(aggiungi|togli|rimuovi|cambia|add|remove|change|ajoute|enlève|añade|quita|cambia)\s+(?:(?:un|una|la|il|le|lo|i|a|an|the|une|les|el|las|los)\s+)?(?:barba|baffi|capelli|occhiali|sfondo|vestito|colore|beard|mustache|hair|glasses|background|dress|color|barbe|cheveux|lunettes|fond|couleur|pelo|gafas|fondo|ropa)\b').hasMatch(s)) {
      return const ImageChatIntent(ImageChatAction.edit);
    }
    return null;
  }
}

/// One operation per chat turn. Uses the same engines as Image Studio.
class ImageStudioChatJob {
  final _runtime = ImageStudioLocalRuntime();
  bool _closed = false;

  Future<Uint8List> run(ImageChatIntent intent, String prompt,
      {String? referencePath}) async {
    Uint8List? reference;
    if (intent.action != ImageChatAction.create) {
      if (referencePath == null) {
        throw StateError('Allega una foto o modifica una precedente immagine della chat.');
      }
      final file = File(referencePath);
      if (!await file.exists() ||
          await file.length() > ImageStudioEngine.maxImageBytes) {
        throw StateError('Immagine di riferimento non disponibile o troppo grande.');
      }
      reference = await file.readAsBytes();
      ImageStudioEngine.extension(reference);
    }
    if (_closed) throw StateError('Operazione annullata.');
    if (intent.action == ImageChatAction.raster) {
      ImageStudioRaster.registerLicense();
      return ImageStudioRaster.apply(reference!, intent.raster!);
    }
    final setup = ImageStudioSetup();
    try {
      final installed = await setup.discover();
      if (_closed) throw StateError('Operazione annullata.');
      if (installed == null) {
        throw StateError('Motore generativo locale non disponibile. Installa motore e modello in Image Studio su Windows. Su Android il motore generativo nativo non è ancora incluso.');
      }
      return await _runtime.generate(
        executable: installed.executable, model: installed.model,
        prompt: prompt, negativePrompt: '', photographic: false,
        width: 512, height: 512, strength: 0.55, source: reference,
      );
    } finally {
      setup.close();
    }
  }

  void close() {
    _closed = true;
    _runtime.close();
  }
}

import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// Un PDF choisi par l'utilisateur.
class PickedPdf {
  final String name;
  final Uint8List bytes;

  const PickedPdf(this.name, this.bytes);
}

/// Ouvre le sélecteur de fichiers (Windows, Web, Android...) et renvoie le PDF choisi,
/// ou null si l'utilisateur annule.
///
/// Seul ce fichier dépend du package file_picker : si son API change dans ta version,
/// c'est le seul endroit à adapter.
Future<PickedPdf?> pickPdf() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['pdf'],
    withData: true, // nécessaire sur Flutter Web ; pratique aussi sur Windows
  );
  if (result == null || result.files.isEmpty) return null;

  final file = result.files.single;
  final bytes = file.bytes;
  if (bytes == null) return null;
  return PickedPdf(file.name, bytes);
}

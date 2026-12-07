import 'package:flutter/foundation.dart';

/// Adresse du backend FastAPI.
/// Émulateur Android : 10.0.2.2 ; Windows / Web : 127.0.0.1.
/// Pour un téléphone réel, remplace par l'IP de ton PC (ex. http://192.168.1.20:8000).
String get apiBaseUrl =>
    (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
        ? 'http://10.0.2.2:8000'
        : 'http://127.0.0.1:8000';

/// Délégués de localisation de l'application.
///
/// Depuis Flutter 3.47, les bibliothèques de design sont déplacées hors du SDK
/// (`package:material_ui/material_ui.dart`, `package:cupertino_ui/cupertino_ui.dart`)
/// et les versions intégrées (`package:flutter/material.dart`) sont dépréciées.
/// Les délégués Material/Cupertino doivent donc venir des paquets autonomes :
/// ceux exportés par `flutter_localizations` fournissent les types de l'ancien
/// framework, que les widgets `material_ui` ne reconnaissent pas (erreur
/// « No MaterialLocalizations found »). Seul `GlobalWidgetsLocalizations`
/// n'existe que dans `flutter_localizations`.
///
/// C'est pourquoi on n'utilise pas `AppLocalizations.localizationsDelegates` :
/// cette liste est générée par `flutter gen-l10n` et son contenu (imports
/// `flutter_localizations` ou `material_ui`, selon la version du SDK) ne doit
/// pas décider du comportement de l'app. Les fichiers générés sont d'ailleurs
/// exclus de l'analyse (voir `analysis_options.yaml`) et ne s'éditent jamais à
/// la main : `gen-l10n` les réécrit au build suivant.
library;

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;

import 'app_localizations.dart';

/// Liste à passer à `MaterialApp.localizationsDelegates` (app et tests).
const List<LocalizationsDelegate<dynamic>> appLocalizationsDelegates =
    <LocalizationsDelegate<dynamic>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ];

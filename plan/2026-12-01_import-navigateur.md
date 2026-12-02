# Import des mots de passe enregistrés dans le navigateur

> Objectif : récupérer en une fois les mots de passe que Chrome/Edge/Brave,
> Firefox ou Safari gardent pour l'utilisateur, et les transformer en entrées
> MagicPassword — **sans pont temps réel** et sans que l'extension ait à écrire
> le coffre.
>
> Décision structurante : l'import se fait **dans l'app Flutter**, pas dans
> l'extension. Raison : seul le code Dart sait écrire un `.mpvault`
> (`core/lib/vault/vault_file.dart` + `core/kdbx`), et c'est le seul moyen
> d'ajouter masse d'entrées sans réimplémenter un sérialiseur KDBX4 en
> TypeScript (~2-3 jours + risque de corruption).
>
> **Statut : livré** — import (5 formats + générique) et export CSV navigateur.
> Écarts avec le plan ci-dessous : voir « Livré, état réel » en fin de document.

## Pourquoi CSV et pas la base du navigateur

| Voie | Verdict |
|---|---|
| Export CSV officiel du navigateur | ✅ format documenté, importable, stable depuis des années |
| Lire `Login Data` (Chrome, SQLite + DPAPI/kwallet) | ❌ pas de contrat stable, dépend du trousseau OS, casse à chaque changement |
| Lire `logins.json` + `key4.db` (Firefox) | ❌ dérivation NSS + key4.db, non supporté, fragile |
| Pont live via l'extension | ❌ inutile ici : l'import est un événement unique |

Formats constatés (colonnes réelles) :

- **Chrome / Edge / Brave / Vivaldi** : `name,url,username,password,note`
- **Firefox** : `url,username,password,httpRealm,formActionOrigin,guid,timeCreated,timeLastUsed,timePasswordChanged`
- **Safari** (Trousseau → exporter) : `Title,URL,Username,Password,Notes`
- Bonus, même parseur : **Bitwarden** (`folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp`), **KeePass** (`Account,Login Name,Password,Web Site,Comments`)

## Architecture proposée

```
app/lib/ui/import_screen.dart          écran : explication, fichier, récap, import
app/lib/state/import_controller.dart   orchestration : parse → conflits → addEntry + save
        │
        ▼
core/lib/import/browser_csv.dart       PUR DART, sans Flutter (testable seul)
  ├─ parseCsv()          RFC 4180 : "``""``", virgules et \n dans les champs, BOM, CRLF
  ├─ detectFormat()      score sur l'en-tête (5 formats + générique url/username/password)
  ├─ mapRow()            → ImportedEntry {title,url,username,password,notes,customFields}
  └─ planImport()        → {added, duplicates, conflicts} vs entrées existantes
```

Aucune dépendance nouvelle côté cœur ; côté app : `file_selector` (officiel
Flutter, GTK sous Linux, SAF sous Android, web).

## Étapes

### 1. Parseur CSV (`core/lib/import/browser_csv.dart`) — ½ j
- RFC 4180 complet : champs entre guillemets, `""` échappé, virgules et sauts
  de ligne **à l'intérieur** d'un champ (Firefox et Safari en produisent),
  CRLF/CR/LF, BOM UTF-8, lignes vides finales.
- Détection de format par l'en-tête (noms de colonnes normalisés : minuscules,
  espaces retirés), avec repli « générique » si `url` + `username` +
  `password` sont présents ; en-tête inconnu = erreur explicite, pas un import
  silencieusement faux.
- **Le mot de passe n'est jamais `trim()`é** (un espace en fin de mot de passe
  est significatif) ; seuls titre, URL et utilisateur le sont.
- Normalisation d'URL : schéma absent → `https://` ; `android://<hash>@app`
  (export Chrome Android) conservé tel quel, entrée typée `other`.
- Colonnes inconnues → `customFields` (rien n'est jeté).

### 2. Fusion avec le coffre — ½ j
Clé de comparaison : `(hôte sans « www. », utilisateur en minuscules)`.

| Cas | Action |
|---|---|
| aucun hôte+utilisateur existant | **ajout** |
| même hôte+utilisateur, même mot de passe | **doublon**, ignoré |
| même hôte+utilisateur, mot de passe différent | **conflit** → choix utilisateur (défaut : garder les deux, l'importé tagué `import`) |

Le calcul se fait **avant** toute écriture, sur le coffre déverrouillé : le récap
affiche N ajouts / Y doublons / Z conflits, et l'utilisateur décoche ce qu'il
veut.

### 3. Écran d'import (`app/lib/ui/import_screen.dart`) — ½ à 1 j
Réglages → **Données** → « Importer des mots de passe… » :

1. Rappel de l'export côté navigateur (Chrome : `chrome://password-manager/settings`
   → Exporter ; Firefox : `about:logins` → ⋯ → Exporter).
2. Choix du fichier : sélecteur `file_selector`, glisser-déposer sur desktop,
   ou chemin saisi à la main.
3. Récap : format détecté, compteurs, liste cochable (conflits décochés par
   défaut, mot de passe masqué, bouton « révéler » par ligne).
4. Groupe cible : nouveau groupe `Import navigateur AAAA-MM-JJ` (défaut) ou
   groupe existant ; tag `import`.
5. « Importer » → `addEntry(...)` en boucle, **un seul `save()`** à la fin,
   puis bandeau :

   > ⚠️ Supprime le fichier CSV exporté (dossier Téléchargements) : il contient
   > tous tes mots de passe en clair.

L'écran refuse d'ouvrir un fichier de plus de ~10 Mo ou plus de ~20 000 lignes
(erreur explicite) pour éviter de saturer la mémoire avec du clair.

### 4. i18n + tests — inclus
- Clés `import*` dans `app/lib/l10n/app_{fr,en,de}.arb` (l'app est déjà en 3
  langues, la CI ne l'exige pas pour `plan/` mais l'écran doit suivre).
- `core/test/browser_csv_test.dart` : les 5 formats, mot de passe avec virgule,
  guillemet et retour à la ligne, BOM, CRLF, colonne manquante, en-tête
  inconnu, `android://`, matrice de fusion (ajout / doublon / conflit).
- `app/test/import_screen_test.dart` : rendu du récap sur un CSV factice (3
  lignes synthétiques, jamais de vrai mot de passe dans le dépôt).

## Bonus possible (½ j) : l'export inverse
Même code de colonnes, sens inverse → « Exporter vers le navigateur (CSV) »,
puis import dans Chrome/Firefox. Ça donne une porte de sortie (pas
d'enfermement) et couvre le cas « je veux mes mots de passe dans Chrome ».

## Risques et parades

| Risque | Parade |
|---|---|
| CSV en clair sur le disque | bandeau de suppression + l'app ne le recopie pas et ne le loggue pas |
| Fichier énorme / 20 000 entrées | parse en flux, plafond explicite, un seul `save()` |
| Mauvais mapping (colonne renommée) | détection par nom de colonne + repli générique + récap avant écriture (rien n'est écrit sans validation) |
| Doublons à répétition d'un import précédent | dédup hôte+utilisateur+mot de passe, donc réimport idempotent |
| Export Chrome Android (`android://`) | conservé en URL, type `other`, pas d'échec |
| Nouvelle dépendance `file_selector` | officielle Flutter, pas de plugin tiers ; à défaut, saisie du chemin (déjà utilisé pour le `.mpvault`) |

## Estimation
- Parseur + fusion + tests cœur : **1 j**
- Écran + sélecteur + i18n + tests app : **1 j**
- Export inverse (option) : **½ j**

Total ≈ **2 j** pour l'import complet multi-navigateurs, sans toucher à
l'extension ni au format du coffre.

## Ce que ça ne fait pas
- Pas de synchronisation continue : un mot de passe enregistré ensuite dans le
  navigateur ne remonte pas (ce serait le « capture » côté extension, avec
  sérialiseur KDBX en TS — voir `plan/2026-11-30_phase5a-chrome-extension.md`).
- Pas de création d'usage des passkeys (voir `plan/2026-12-01_passkeys.md`).
  Précision vérifiée contre le code Chromium : **Chrome n'exporte pas les
  passkeys dans le CSV** (l'exporteur n'écrit que 5 colonnes) ; le transfert
  entre apps passe par l'API FIDO Credential Transfer. La source réelle des
  passkeys en CSV est le coffre KDBX (KeePassXC, Strongbox…) via les
  attributs `KPEX_PASSKEY_*` — conservés, affichés et repris à l'export
  (phase 1 du plan passkeys).

## Livré, état réel

| Pièce | Fichier |
|---|---|
| Parseur + export CSV (Dart pur) | `core/lib/import/password_csv.dart` |
| Fusion ajout / doublon / conflit | `core/lib/import/import_plan.dart` |
| Écriture en une passe | `VaultController.importEntries()` (un seul `save()`) |
| Export du coffre | `VaultController.exportCsv()` + `app/lib/ui/csv_export.dart` |
| Écran d'import | `app/lib/ui/import_screen.dart` |
| Lecture du fichier | `app/lib/ui/csv_import.dart` (UTF-8, repli latin-1) |
| Entrées | Réglages → Données → Importer / Exporter |
| Tests | `core/test/password_csv_test.dart` (23), `core/test/import_plan_test.dart` (5), `app/test/import_export_test.dart` |

Écarts assumés par rapport au plan :

- Un seul fichier cœur (`password_csv.dart`) au lieu de `browser_csv.dart` ;
  l'export y vit aussi, pour garantir l'aller-retour.
- Pas de glisser-déposer, pas de révélation du mot de passe par ligne, pas de
  plafond de taille explicite : le sélecteur `file_selector` suffit, le parseur
  est linéaire et l'aperçu n'affiche jamais de mot de passe.
- Conflits : le coffre **n'écrase jamais** ; cocher un conflit ajoute une
  seconde entrée (taguée `import`), décochée par défaut.
- L'export écrit **toutes** les entrées (corbeille exceptée), y compris celles
  sans mot de passe : le format Chrome n'a que 5 colonnes, donc carte, identité,
  champs personnalisés et OTP partent dans `note` (`clé: valeur`) — mieux qu'un
  export qui perd des lignes en silence.

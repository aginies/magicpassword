# MagicPassword — application Flutter

[English](README.md) · **Français**

L'interface de [MagicPassword](../README.fr.md) : gestionnaire de mots de passe
**100 % post-quantique au repos**, offline-first, dont le format interne est un
KDBX4 standard. Le cœur crypto et le modèle de données vivent dans le package
Dart pur [`../core`](../core) ; cette app est une couche Flutter fine au-dessus
(`VaultController` est la source de vérité de l'app).

## Fonctionnalités

- **Déverrouillage** : mot de passe maître + biométrie — `local_auth` sur
  Android/iOS/macOS/Windows, **fprintd** via D-Bus sur Linux. Pour le chemin
  biométrique, le mot de passe maître est mis en
  cache dans `flutter_secure_storage` (keystore de la plateforme / Secret
  Service) ; création du coffre au premier lancement.
- **Liste** : recherche plein texte, onglets *Tous / Favoris / Faibles /
  Réutilisés* (le coffre s'ouvre sur *Favoris* ; les favoris ne sont pas
  épinglés dans la liste), **URL cliquables** (ouvrent
  le navigateur, http/https uniquement), et un **filtre par type**
  à droite du champ de recherche (web, carte, identité, compte bancaire,
  serveur, base de données, clé API, autre — « tous les types » par défaut).
  L'onglet **Réutilisés** regroupe les entrées au même mot de passe, pour
  corriger un groupe d'un coup.
- **Vérification des fuites (opt-in)** : le filtre **« Compromis »** compare
  les mots de passe à la base « Pwned Passwords » (Have I Been Pwned) en
  **k-anonymat** — seuls les 5 premiers caractères du hachage SHA-1 quittent
  l'appareil, la comparaison se fait en local, le mot de passe lui-même ne
  voyage jamais. Désactivé par défaut : l'interrupteur vit dans
  **Réglages → Sécurité**, et aucune requête réseau n'est émise tant qu'il
  n'est pas activé *et* que le filtre n'est pas choisi. Le scan est
  incrémental, par lots de 10 requêtes : la liste se remplit au fil des
  résultats, avec une barre de progression ; une panne réseau en cours de scan
  conserve les lots déjà confirmés et signale la panne. Résultats effacés au
  verrouillage.
- **Détail / édition** : types d'entrée (serveur, carte bancaire, identité,
  web, clé API), générateur de mots de passe + mètre de force en direct,
  **codes TOTP** (2FA, compte à rebours en direct), URL ouverte dans le
  navigateur, champs passeport / CNI.
- **Ajout depuis un QR code 2FA** (smartphone uniquement) : le **bouton QR**
  au-dessus du « + » scanne le QR `otpauth://` affiché par un site quand on
  active la double authentification, et préremplit une entrée **web** —
  titre = émetteur, identifiant = compte, URL seulement quand elle est évidente
  (émetteur déjà un domaine, sinon compte e-mail sur un domaine d'entreprise —
  jamais une boîte publique type `gmail.com`), plus l'URI OTP. Le QR ne
  contient jamais le mot de passe : le formulaire s'ouvre pour vérification, on
  saisit le mot de passe et on enregistre. Masqué là où `mobile_scanner`
  n'existe pas (Linux, Windows), voir `lib/platform/camera.dart`.
- **Partage de secret par QR** (sans serveur) : `mobile_scanner` (caméra) +
  `qr_flutter`, repli « Coller » (base64) sans caméra.
- **Groupes de partage** (plats, v2) : un groupe est un coffre KDBX partagé
  via le même serveur de sync — un blob chiffré, une version, « le plus récent
  gagne ». La clé du groupe (`K_g`) est générée par le propriétaire et se
  transmet par **QR code / code MPG1** : elle ne passe jamais par le serveur,
  qui ne peut donc pas lire le groupe. Le coffre s'ouvre avec `hex(K_g)`
  (aucun mot de passe maître à partager) ; « Partager dans un groupe… » dans le
  menu d'une entrée **copie** l'entrée (titre, utilisateur, mot de passe, URL,
  notes, tags, TOTP, passkey, champs perso) et tague l'entrée personnelle
  `partagé:<groupe>`. Les membres s'ajoutent par e-mail (propriétaire
  uniquement) ; **révoquer** un membre fait tourner la clé : le coffre du
  groupe est re-chiffré avec le nouveau `K_g` et les membres restants scannent
  le nouveau QR. Une clé locale plus ancienne que `key_version` côté serveur
  refuse d'ouvrir le coffre et propose de rescanner. Gestion : **onglet
  Groupes de la barre du bas** (à côté du coffre ; la même liste reste
  accessible par **Réglages → Groupes de partage**). L'onglet indique quoi
  configurer quand aucun compte de sync n'est connecté. Une entrée se retire
  d'un groupe en la **glissant vers la gauche** dans le coffre du groupe (ou
  depuis sa feuille de détail) : la copie partagée est supprimée pour tous les
  membres, les entrées personnelles ne sont pas touchées.
- **Synchronisation E2E** : le blob chiffré (enveloppe MPQ1) est poussé/tiré
  vers le [`../server`](../server) — le serveur ne voit jamais le contenu
  (« le plus récent gagne », offline-first). Chaque sauvegarde locale pousse
  le blob **immédiatement** ; le coffre est aussi téléversé à la connexion
  quand le serveur n'a rien de plus récent. La barre du haut porte le logo et
  le **bouton Verrouiller** à gauche (les deux gestes de sortie côte à côte),
  et l'état du sync à droite : dernier sync (date + heure) et **bouton de
  synchronisation**. La synchro automatique
  (on/off + intervalle 1/2/5/10 min, réglable dans les Réglages) tire à
  l’ouverture, à intervalle régulier et au retour au premier plan — la
  minuterie ne fait que des pulls, jamais de push, mais un push échoué y est
  rejoué : aucune modification n'attend la prochaine édition. La synchro ne
  tourne que si le coffre est **déverrouillé** : pas de sync sur l’écran de
  déblocage (saisie du mot de passe maître). Un voile modal bloque l'UI
  pendant un pull / une connexion bloquants (un coffre déverrouillé est
  rechargé après un pull — jamais de données périmées). Quand la session
  expire, l'**indicateur « hors ligne »** de la barre supérieure est
  cliquable et ouvre le dialogue de reconnexion ; **Réglages → « Reconnexion
  par biométrie »** garde le mot de passe du *compte* dans le trousseau de
  l'appareil (jamais dans SharedPreferences) et le débloque par empreinte /
  Face ID : sur téléphone, il n'est saisi qu'une fois. Ce mot de passe est
  celui du compte de sync — il ne déchiffre rien, le mot de passe maître n'est
  toujours jamais stocké.
- **Historique du coffre** (serveur) : chaque push archive le blob chiffré
  côté serveur — append-only, dédupliqué par checksum, les 20 dernières
  versions par compte. **Réglages → Historique du coffre** liste les versions
  (date, numéro, taille) ; **Restaurer** — après confirmation destructive —
  en réinstalle une : le serveur réassigne un timestamp plus récent, les
  autres appareils tirent donc la version restaurée à leur prochain sync.
  Serveur ancien (route inconnue) → état « non pris en charge » plutôt qu'une
  erreur.
- **Vos appareils** (serveur) : les sessions du compte de sync sont listées
  sous un nom d'appareil envoyé à la connexion (Android : constructeur +
  modèle, Linux : nom de la distribution, sinon nom de la plateforme — voir
  `lib/platform/device_label.dart`), l'appareil courant badgeé. Chaque session
  se **renomme** pour l'identifier puis se **révoque** (avec confirmation).
  Serveur ancien → état « non pris en charge ».
- **Import / export CSV** : importe les exports de mots de passe des navigateurs
  (Chrome/Edge/Brave, Firefox, Safari, Bitwarden, KeePass) avec un plan de
  fusion ligne à ligne (ajout / doublon / conflit) ; exporte au format CSV de
  Chrome, réimportable par les navigateurs (avertissement « en clair » inclus).
- **Réglages** : biométrie, auto-verrouillage (inactivité + arrière-plan),
  thème (système / clair / sombre / **sombre AMOLED**), **taille du texte**
  (80–150 %, appliquée par-dessus l'échelle du système — dialogues et menus
  compris), langue (EN / FR / DE), compte de sync (historique du coffre, vos
  appareils), **vérification des fuites** (opt-in), changement du mot de passe
  maître, import/export, corbeille.
  Le verrouillage referme aussi tout
  dialogue / feuille modale ouvert (ils vivent sur le navigateur racine,
  au-dessus de l'écran de déverrouillage).
- **i18n** : français (gabarit), anglais, allemand.

## Arborescence

```
app/
├── lib/
│   ├── main.dart              # bootstrap (chemin du coffre, warm-up zxcvbn)
│   ├── app.dart               # MaterialApp, localisation, thème
│   ├── l10n/                  # ARB + fichiers générés (flutter gen-l10n)
│   │   └── delegates.dart     # délégués de localisation (material_ui / cupertino_ui)
│   ├── lock/auto_lock.dart    # minuterie d'inactivité + arrière-plan
│   ├── state/
│   │   ├── vault_controller.dart  # source de vérité : coffre, CRUD, filtre
│   │   ├── group_controller.dart  # groupes : K_g, coffre de groupe, rotation
│   │   └── settings.dart          # biométrie, auto-lock, thème, langue
│   ├── sync/
│   │   ├── sync_client.dart       # client REST du serveur de sync
│   │   ├── group_client.dart      # client REST des routes de groupes
│   │   ├── sync_service.dart      # orchestration push/pull (blob E2E)
│   │   ├── sync_credentials.dart  # mot de passe du compte dans le trousseau
│   │   └── sync_format.dart       # formatage des timestamps (i18n)
│   └── ui/
│       ├── unlock_screen.dart     # déverrouillage / création
│       ├── vault_screen.dart      # liste + onglets + recherche
│       ├── entry_detail_screen.dart   # détail (TOTP, partage, copie)
│       ├── entry_edit_screen.dart     # création / édition + générateur
│       ├── share_screen.dart          # partage QR (envoyer / recevoir)
│       ├── groups_screen.dart         # groupes : liste, création, adhésion
│       ├── group_detail_screen.dart   # coffre du groupe, membres, révocation
│       ├── share_in_group.dart        # « Partager dans un groupe… » (copie + tag)
│       ├── widgets/qr_scanner_screen.dart  # écran caméra (2FA + partage)
│       ├── import_screen.dart         # import CSV navigateur (plan + sélection)
│       ├── csv_import.dart            # sélecteur de fichier + décodage CSV
│       ├── csv_export.dart            # écriture du CSV (Enregistrer sous…)
│       ├── settings_screen.dart       # réglages
│       ├── about_screen.dart          # à propos
│       ├── mono_font.dart             # sonde chasse fixe ('monospace' = vide sous Linux)
│       ├── theme.dart                 # thèmes clair / sombre
│       └── widgets/                   # EntryTile, bouton filtre par type, …
└── test/                          # tests widget / unit (coffre, sync, import…)

linux/
├── icons/                         # icônes du lanceur, 16…256 px (scripts/gen-linux-icons.py)
├── runner/resources/icon.png      # icône de fenêtre, chargée au démarrage depuis le bundle
└── com.magicpassword.magicpassword.desktop
```

## Icônes

Trois icônes, trois rôles — l'absence de l'une se voit à un endroit différent :

| Fichier | Où elle apparaît |
|---|---|
| `icon.png` (racine du dépôt) | source de tout ce qui suit, plus `flutter_launcher_icons` (adaptative Android, Windows, macOS) |
| `linux/runner/resources/icon.png` | **icône de fenêtre** (barre de titre, barre des tâches) ; lue à côté de l'exécutable, donc embarquée dans le bundle |
| `linux/icons/<taille>x<taille>.png` | **icône du lanceur** (menu des applications, dock), installée dans un thème d'icônes |

Régénérer les icônes du lanceur après avoir modifié `icon.png` :

```sh
python3 scripts/gen-linux-icons.py   # nécessite ImageMagick
```

Installer l'icône du lanceur (menu + dock) est une étape côté système : le menu
des applications cherche l'icône **par nom** dans `XDG_DATA_DIRS`, pas à côté de
l'exécutable. Les commandes sont dans `INSTALL.fr.md` → *App (Android, Linux,
Windows)*.

## Build et test

```sh
flutter pub get
flutter analyze          # 0 diagnostic
flutter test             # tests widget / unit
flutter build linux --release
```

Le build multi-plateformes (linux / android) et le déploiement sur
smartphone (`deploy` : APK release + `adb install`) sont centralisés dans
[`../build.sh`](../build.sh). La CI (`.github/workflows/dart.yml`)
lance `flutter analyze` + `flutter test` + `flutter build` (linux + android) à
chaque push.

## Emplacement du coffre

Par défaut, le coffre vit dans le dossier de données de l'app
(`~/.local/share/magicpassword` sous Linux, conforme XDG ;
`%LOCALAPPDATA%\magicpassword` sous Windows). Pour le stocker
ailleurs — clé portable, disque chiffré dédié, instance de test — imposez le
chemin au lancement, ou via la variable d'environnement (même effet, pratique
pour les lanceurs `.desktop`) :

```sh
magicpassword --vault /mnt/usb/magicpassword.mpvault
MAGICPASSWORD_VAULT=/mnt/usb/magicpassword.mpvault magicpassword
```

`--vault <chemin>` et `--vault=<chemin>` sont tous deux acceptés ; `~` est
étendu. Le répertoire parent est créé si besoin ; si le fichier n'existe pas
encore, l'écran de déverrouillage propose de créer le coffre à cet
emplacement. Le CLI [`mpvault`](../cli/README.md) accepte la même option
`--vault`.

## Signature de release

Les builds release ne sont signés **que** si `android/key.properties` existe
(fichier git-ignoré ; modèle dans
[`android/key.properties.example`](android/key.properties.example)) :

```sh
cd android
keytool -genkeypair -v -keystore release.keystore -alias upload \
        -keyalg RSA -keysize 4096 -validity 10000
cp key.properties.example key.properties   # puis renseigner les deux mots de passe
```

Sans ce fichier, `flutter build apk --release` produit un artefact **non signé**
(`app-release-unsigned.apk`) et `build.sh android` échoue avec un message
explicite. Un build release ne retombe jamais tout seul sur la clé debug : son
mot de passe est public (`android`), donc un APK signé avec elle ne prouve rien
sur son auteur — n'importe qui peut en produire un de même identité — et il casse
la chaîne de mise à jour. Deux chemins l'utilisent quand même, explicitement et
en le disant : `android-debug` ci-dessous, et la CI quand aucun secret de
keystore n'est configuré.

### Installation de test sans keystore

`./build.sh android-debug` construit le même artefact release, mais signé avec la
clé debug, pour l'installer sur son propre téléphone. Il pose
`MAGICPASSWORD_DEBUG_SIGN=1` pour cette seule commande de build — la seule chose
qui autorise Gradle à revenir à la clé debug, et seulement si aucun
`key.properties` n'existe (un keystore configuré garde toujours la main). Toutes
les autres cibles (`android`, `android-aab`, `deploy`) l'ôtent explicitement de
l'environnement, pour qu'un `export` accidentel ne transforme pas un artefact de
release en APK signé debug.

Le DN du signataire est affiché : il dit quelle identité porte l'APK. Un APK
signé debug est signalé comme tel et ne doit pas être distribué.

### L'APK de la Release GitHub

Android exige une signature pour installer un APK — « sources inconnues » ne
dispense pas de signer — donc un APK non signé est un fichier que personne ne
peut ouvrir. La CI publie donc toujours un APK signé :

- avec `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`,
  `ANDROID_KEY_ALIAS` et `ANDROID_KEY_PASSWORD` renseignés, il est signé par
  votre keystore de release : identité stable, provenance réelle ;
- sans eux, il est signé par la **clé debug du runner**, générée pour le job.
  L'APK s'installe, mais deux conséquences sont assumées : le certificat est
  **différent à chaque release**, donc Android refuse une mise à jour par-dessus
  l'installation précédente (désinstaller d'abord), et cet APK ne prouve rien sur
  qui l'a produit.

Un APK non signé n'atteint jamais une Release : l'étape de packaging fait échouer
le job.

> **Si une release a déjà circulé signée avec la clé debug**, sa chaîne de mise
> à jour est rompue (Android n'accepte qu'une mise à jour signée avec la même
> clé). Les utilisateurs doivent alors désinstaller/réinstaller, et l'identité du
> certificat change — noter l'empreinte obtenue avec
> `keytool -list -v -keystore release.keystore` et conserver le keystore et ses
> mots de passe : les perdre, c'est perdre la possibilité de mettre l'app à jour.

## Déverrouillage biométrique sur Linux (fprintd)

Sur Linux, le lecteur d'empreintes est piloté par **fprintd** via D-Bus
(`net.reactivated.Fprint`), et non par `local_auth`. Deux paquets d'exécution
sont nécessaires (les dépendances de build sont dans
[`../INSTALL.fr.md`](../INSTALL.fr.md)) :

| Paquet | Rôle | Installation (openSUSE / SUSE) |
|---|---|---|
| `fprintd` | démon d'empreintes (activé par D-Bus) + `fprintd-enroll` | `sudo zypper install fprintd` |
| `gnome-keyring` (ou KWallet) | Secret Service derrière `flutter_secure_storage` | `sudo zypper install gnome-keyring` |

Puis **enregistrer une empreinte** dans les réglages du bureau (GNOME :
*Paramètres → Système → Utilisateurs → Empreinte* ; KDE : *Configuration du
système → Empreinte digitale*), ou en terminal avec `fprintd-enroll`. Un
lecteur + une empreinte enregistrée affichent le bouton de déblocage normal ;
avec un lecteur mais aucune empreinte, l'app affiche un indice « configurer
l'empreinte » (avec un bouton de revérification).

### Première utilisation

Le déblocage biométrique lit le mot de passe maître dans le Secret Service, il
doit donc y être mis en cache **une fois**. La première utilisation est :

1. **Réglages → Biométrie** → l'activer.
2. **Verrouiller** l'app (écran du coffre → *Verrouiller*).
3. Déverrouiller **avec le mot de passe maître** (pas l'empreinte) — cela
   enregistre le mot de passe dans le keyring.
4. **Verrouiller** à nouveau.
5. Tapper sur l'**empreinte** — ça fonctionne.

Chaque déblocage par mot de passe ultérieur rafraîchit le cache, donc un mot de
passe maître modifié est repris automatiquement.

> Le mot de passe maître mis en cache pour le chemin biométrique vit dans le
> Secret Service (GNOME Keyring / KWallet). S'il ne tourne pas, le déblocage
> biométrique échoue avec « aucun mot de passe stocké » — installer le keyring
> et se connecter une fois pour qu'il démarre et se déverrouille. Le cache est
> rafraîchi à chaque déblocage par mot de passe tant que la biométrie est
> activée.

> **Bibliothèques de design** : depuis Flutter 3.47 les widgets Material et
> Cupertino sont dans les paquets autonomes `material_ui` / `cupertino_ui`, et
> `package:flutter/material.dart` est déprécié. Tous les imports passent par
> `package:material_ui/material_ui.dart` (d'où le plancher SDK 3.47) et les
> délégués de localisation sont déclarés à la main dans
> [`lib/l10n/delegates.dart`](lib/l10n/delegates.dart) — et non repris de
> `AppLocalizations.localizationsDelegates`, dont le contenu dépend de la version
> du SDK. Les fichiers générés `lib/l10n/app_localizations*.dart` sont exclus de
> l'analyse et ne s'éditent jamais à la main (`gen-l10n` les réécrit au build
> suivant). Comme ils sont importés par `delegates.dart`, l'analyseur les visite
> quand même : le `header:` de [`l10n.yaml`](l10n.yaml) leur ajoute donc
> `// ignore_for_file: deprecated_member_use`, les SDK récents dépréciant les
> `Global*Localizations` que le générateur copie de `flutter_localizations` (sans
> quoi `flutter analyze` échoue en CI). Lancer
> `dart fix --apply --code=migrate_design_widgets` après l'ajout d'un fichier
> important encore la bibliothèque intégrée.

> **Version** : la version affichée dans l'app (écran *À propos*) est figée
> dans [`lib/app_version.dart`](lib/app_version.dart) ; un test
> (`test/app_version_test.dart`) vérifie qu'elle correspond à `pubspec.yaml`.

# MagicPassword — Installation

[English](INSTALL.md) · **Français**

Construire le serveur de sync, l'app (Android, Linux) et l'extension
navigateur depuis les sources.

## Prérequis

Lancez `./build.sh needed` pour vérifier tout cela sur votre machine : le
script coche ce qui est installé, affiche la commande d'installation de votre
distribution et n'installe rien. Flutter n'est pas empaqueté — installez-le à
la main ([installation manuelle](https://docs.flutter.dev/install/manual)).

| Composant | Requis pour |
|---|---|
| Flutter (stable) + Dart | app, serveur |
| Build Linux : `clang`, `cmake`, `ninja`, `pkg-config` | build Linux uniquement |
| En-têtes GTK 3, en-têtes Secret Service, liblzma — **openSUSE** : `gtk3-devel`, `libsecret-devel`, `liblzma5` ; **Debian/Ubuntu** : `libgtk-3-dev`, `libsecret-1-dev`, `liblzma-dev` | build Linux uniquement |
| JDK 17 + Android SDK (`ANDROID_HOME`) | build Android uniquement |
| Node 22 + npm | extension uniquement |

## 1. Serveur de sync

```sh
./build.sh server
# → server/bin/magicpassword-sync-server (binaire autonome)
```

Installation : copier le binaire sur l'hôte et le lancer :

```sh
PORT=8888 DB_PATH=/var/lib/magicpassword/magicpassword_server.db \
  ./magicpassword-sync-server
```

| Variable     | Défaut                      | Rôle |
|---|---|---|
| `PORT`       | `8888`                      | port d'écoute |
| `DB_PATH`    | `magicpassword_server.db`   | chemin de la base SQLite |
| `STALE_DAYS` | `360`                       | purger les comptes inactifs depuis plus de N jours (`0` désactive) |
| `REGISTRATION_TOKEN` | *(vide)*           | si défini, l'inscription exige ce jeton (ouverte sinon) — recommandé pour un serveur exposé sur internet |
| `TRUST_PROXY` | *(non défini)*           | `1` fait lire `X-Forwarded-For` au serveur pour son rate limiting par IP. **Uniquement** derrière un reverse proxy maîtrisé : sur un serveur joignable directement, l'en-tête est écrit par le client, qui pourrait donc changer de clé de rate limit à chaque requête |

Les mêmes réglages peuvent être passés en ligne de commande — `--db PATH`,
`--port N`, `--stale-days N` (voir `--help`) — et ils surchargent les
variables d'environnement.

L'outil de maintenance des comptes se compile depuis le même paquet :
`./build.sh admin` → `server/bin/magicpassword-admin` (lister les comptes,
purger par e-mail / par ancienneté / tout). Pratique sur un hôte sans SDK
Dart — voir [server/README.fr.md](server/README.fr.md#nettoyage-des-comptes).
Il est aussi dans les archives de publication
(`magicpassword-sync-<tag>-linux-x64.tar.gz`,
`magicpassword-sync-<tag>-windows-x64.zip`).

> **Production** : le serveur n'écoute que du HTTP en clair — le placer
> derrière un reverse proxy **TLS** (Caddy, nginx, …). Le blob du coffre est
> de plus chiffré de bout en bout (PQC) ; le serveur ne voit jamais le
> contenu.

### En service systemd (recommandé)

Une unité durcie est fournie :
[`server/systemd/magicpassword-sync.service`](server/systemd/magicpassword-sync.service)
— compte système dédié, `StateDirectory` pour la base, redémarrage sur échec
et bac à sable (`ProtectSystem=strict`, filtre d'appels système, …).

```sh
sudo useradd --system --no-create-home --shell /usr/sbin/nologin magicpassword
sudo install -m 0755 server/bin/magicpassword-sync-server /usr/local/bin/
sudo install -m 0644 server/systemd/magicpassword-sync.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now magicpassword-sync

systemctl status magicpassword-sync      # état
journalctl -u magicpassword-sync -f      # journaux (stdout → journal)
sudo systemd-analyze verify /etc/systemd/system/magicpassword-sync.service
```

La base vit dans `/var/lib/magicpassword/` (créé par systemd, mode `0700`,
propriété de `magicpassword`). Pour changer le port, le chemin de la base ou
`STALE_DAYS`, ne **pas** éditer l'unité — déposer une surcharge locale :

```sh
# /etc/default/magicpassword-sync
PORT=9000
DB_PATH=/var/lib/magicpassword/magicpassword_server.db
STALE_DAYS=0
```

Sauvegarder ce répertoire (service arrêté, ou via `.backup` de SQLite) : il
contient tous les comptes et tous les coffres chiffrés.

### Derrière un reverse proxy TLS (Apache)

Le serveur de sync ne parle qu'en HTTP en clair. Le blob du coffre est chiffré
de bout en bout, mais les mots de passe serveur, les jetons de session et les
e-mails circulent quand même sur le réseau : placer le serveur derrière un
reverse proxy **TLS** avant de l'exposer à internet.

Exemple Apache (arborescence openSUSE — les vhosts vivent dans
`/etc/httpd/conf/extra/httpd-vhosts.conf`, déjà inclus par `httpd.conf` ;
sous Debian/Ubuntu ce serait
`/etc/apache2/sites-available/magicpassword.conf`) :

```apache
<VirtualHost *:443>
    ServerName magicpassword.exemple.org
    SSLEngine on
    SSLCertificateFile      /etc/letsencrypt/live/magicpassword.exemple.org/fullchain.pem
    SSLCertificateKeyFile   /etc/letsencrypt/live/magicpassword.exemple.org/privkey.pem

    ProxyPreserveHost On
    ProxyPass        / http://127.0.0.1:8888/
    ProxyPassReverse / http://127.0.0.1:8888/
</VirtualHost>
```

Activer les modules nécessaires (`proxy`, `proxy_http`, `headers`, `ssl`),
puis recharger après un test de syntaxe :

```sh
sudo a2enmod proxy proxy_http headers ssl
sudo apachectl configtest && sudo systemctl reload apache2
```

Les certificats viennent de [Let's Encrypt] (`sudo certbot certonly --apache
-d magicpassword.exemple.org` les renouvelle automatiquement) ; adapter
`ServerName` et les chemins des certificats à votre domaine.

À noter :

- Proxifier vers `127.0.0.1`, pas vers `0.0.0.0` : le proxy tourne en général
  sur la même machine que le serveur, et `0.0.0.0` comme cible de proxy est
  une erreur.
- Si le serveur tourne sur l'hôte, **couper le port 8888 au pare-feu** (ou
  votre `PORT`) : si le port est joignable directement, les clients contournent
  le proxy — et le TLS — complètement.
- Derrière un proxy, mettre `TRUST_PROXY=1` dans
  `/etc/default/magicpassword-sync` (voir le tableau des variables plus haut)
  pour que le rate limiting clé sur l'IP réelle du client et non sur celle du
  proxy.
- Dans l'app et l'extension, saisir l'URL du proxy :
  `https://magicpassword.exemple.org`.
- Les autres proxies disent la même chose : Caddy tient en une ligne
  (`reverse_proxy 127.0.0.1:8888`, certificats automatiques), nginx avec un
  `proxy_pass http://127.0.0.1:8888;` dans le `location /` du vhost TLS.

[Let's Encrypt] : https://letsencrypt.org/

### Sous Windows

Une build Windows est publiée à chaque Release GitHub :
`magicpassword-sync-<tag>-windows-x64.zip`. La décompresser où l'on veut et
lancer `magicpassword-sync-server.exe` — garder `sqlite3.dll` (embarqué dans le
même zip) à côté de l'exécutable : `package:sqlite3` le charge par nom au
démarrage. Les options sont les mêmes que sur Linux (`--port`, `--db`,
`--stale-days`, `--help`). Le zip contient aussi `magicpassword-admin.exe`
(liste / purge des comptes, mêmes `--db` et `DB_PATH`), qui utilise la même
`sqlite3.dll`.

Pour en faire un service, envelopper l'exécutable console avec [NSSM] ou WinSW.
Pour la construire soi-même sur une machine Windows :
`dart compile exe bin/server.dart -o magicpassword-sync-server.exe` dans
`server/` (le job CI `server-windows`, `.github/workflows/dart.yml`, est la
référence — il fume aussi le binaire).

> **Windows** : décompresser le zip puis lancer l'exécutable. En cas d'erreur
> de DLL, installer le [Visual C++ Redistributable]. La `sqlite3.dll` embarquée
> provient du zip officiel SQLite :
> <https://sqlite.org/2025/sqlite-dll-win-x64-3500400.zip>.

[Visual C++ Redistributable] : https://aka.ms/vs/17/release/vc_redist.x64.exe
[NSSM] : https://nssm.cc/

Dans l'app (*Réglages → compte de sync*), saisir l'URL du serveur
(`http://<hôte>:8888`, ou l'URL HTTPS derrière le proxy), puis s'enregistrer.

> **Le mot de passe maître qui déverrouille le coffre est celui du coffre
> stocké sur le serveur.** À la connexion, un coffre déjà présent sur le
> serveur (plus récent) remplace le coffre local : le mot de passe qui ouvre
> ensuite l'app est donc le sien — y compris s'il a été changé depuis un autre
> appareil. Le mot de passe du compte serveur sert uniquement à ouvrir la
> session, il ne déchiffre rien. Notez le mot de passe maître avant de vous
> connecter : sans lui, personne ne peut récupérer le coffre, pas même le
> serveur.

## 2. App (Android, Linux, Windows)

```sh
./build.sh linux    # bundle desktop
./build.sh android       # APK release
./build.sh android-aab   # AAB pour le Play Store (à la demande)
./build.sh               # les deux plateformes, APK seul
```

- **Linux** : `app/build/linux/x64/release/bundle/magicpassword` — un bundle
  déplaçable, copier tout le dossier `bundle/` où l'on veut et le lancer.
  L'icône de **fenêtre** est embarquée (`bundle/resources/icon.png`) et chargée
  au démarrage : l'app en a une dès qu'elle est lancée depuis le bundle.
  L'icône du **menu / du dock** (« Afficher les applications », dash de GNOME)
  exige en plus le `.desktop` et les icônes installés sous un préfixe que le
  bureau parcourt réellement (`/usr`, ou un répertoire dans `XDG_DATA_DIRS`).
  `flutter build linux` produit déjà cette arborescence —
  `bundle/share/icons/hicolor/…` et `bundle/share/applications/…` — il la place
  simplement dans le répertoire de build. Installation une fois, bundle dans
  `/opt/magicpassword` :

  ```sh
  sudo mkdir -p /opt/magicpassword
  sudo cp -r app/build/linux/x64/release/bundle/. /opt/magicpassword/
  sudo cp -r app/build/linux/x64/release/bundle/share/. /usr/share/
  sudo gtk4-update-icon-cache -q -f -t /usr/share/icons/hicolor
  sudo update-desktop-database /usr/share/applications
  # L'app apparaît alors au menu et se lance de partout :
  sudo ln -sf /opt/magicpassword/magicpassword /usr/local/bin/magicpassword
  ```

  `app/linux/CMakeLists.txt` installe la même arborescence ; `cmake --install`
  avec `CMAKE_INSTALL_PREFIX=/usr` fait tout d'un coup si tu préfères.

  Sans l'une ni l'autre, l'app fonctionne et garde son icône de fenêtre — elle
  n'a tout simplement aucune tuile au menu des applications.
- **Android** :
  - `app/build/app/outputs/flutter-apk/app-release.apk` — installation directe
    (`adb install` ou copie sur le téléphone) ;
  - `app/build/app/outputs/bundle/release/app-release.aab` — pour le store,
    construit à la demande avec `./build.sh android-aab` (pas par le build par
    défaut : il exige une signature de store et coûte quelques minutes Gradle).
- **Windows** : `magicpassword-<tag>-windows-x64.zip` depuis la Release GitHub.
  Le décompresser où l'on veut et lancer `magicpassword.exe` ; pas d'installeur,
  rien à installer avant. Pour le construire soi-même :
  `flutter build windows --release` dans `app/`, sur une machine Windows avec
  Visual Studio 2022 et la charge de travail *Développement desktop en C++* —
  `build.sh` n'a pas de cible `windows`, le job CI `app-windows`
  (`.github/workflows/dart.yml`) est la référence. Sortie :
  `app/build/windows/x64/runner/Release/`, garder le `.exe`, les DLL et `data/`
  ensemble.

> **Déverrouillage biométrique sur Linux** : deux paquets d'exécution sont
> nécessaires, en plus des dépendances de build ci-dessus : `fprintd` (démon
> d'empreintes + `fprintd-enroll`) et un Secret Service tel que `gnome-keyring`
> (derrière `flutter_secure_storage`). Voir
> [`app/README.fr.md`](app/README.fr.md) → *Déverrouillage biométrique sur
> Linux (fprintd)*.

### Où est le fichier du coffre ?

Le coffre est un fichier unique, **`magicpassword.mpvault`**, dans le
répertoire de données de l'app :

| Plateforme | Emplacement |
|---|---|
| Linux | `~/.local/share/magicpassword/magicpassword.mpvault` (`$XDG_DATA_HOME`) |
| Android | `/storage/emulated/0/Android/data/com.magicpassword.magicpassword/files/magicpassword.mpvault` |
| Windows | `%LOCALAPPDATA%\magicpassword\magicpassword.mpvault` |
| macOS | `~/Documents/magicpassword.mpvault` |

Un coffre resté à un ancien emplacement y est déplacé automatiquement au
démarrage suivant : sous Linux (0.9.5 et antérieurs) hors de `~/Documents` vers
le dossier de données XDG, et sous Windows hors de `Documents` (redirection
OneDrive comprise) vers `%LOCALAPPDATA%`. L'ancien fichier disparaît, le
nouveau apparaît ; un fichier déjà présent au nouvel emplacement n'est jamais
écrasé.

> **macOS utilise encore `Documents`.** C'est le comportement historique de
> l'app là-bas (`path_provider` → le dossier *Documents*), conservé par
> compatibilité. Linux et Windows ne le font plus : `Documents` est un dossier
> *utilisateur* — synchronisé vers un cloud (OneDrive), sauvegardé, partagé —
> où un blob chiffré n'a rien à faire ; sous Windows il est en outre soumis à
> l'*accès contrôlé aux dossiers*, qui bloque l'écriture des applis non
> listées. Pointez `MAGICPASSWORD_VAULT` vers un emplacement que vous contrôlez
> si cela vous dérange ; l'app et le CLI l'honorent tous deux.

Sauvegarde : copier ce fichier. Restauration : le remettre en place.
L'extension navigateur ouvre le même fichier (section 4).

## 3. CLI (`mpvault`)

Une interface en ligne de commande en Dart pur sur le même coffre : lister les
entrées, afficher un mot de passe ou le code TOTP courant.

| Plateforme | Téléchargement | Le compiler soi-même |
|---|---|---|
| Linux | `magicpassword-mpvault-<tag>-linux-x64.tar.gz` | `dart compile exe bin/mpvault.dart -o mpvault` dans `cli/` |
| Windows | `magicpassword-mpvault-<tag>-windows-x64.zip` | la même commande, sur une machine Windows (job CI `cli-windows`) |

Les deux sont autonomes : ni SDK Dart, ni Flutter, ni runtime à installer.

```sh
./mpvault list              # liste numérotée
./mpvault get GitHub        # mot de passe sur stdout, invite masquée sur stderr
```

Le mot de passe maître est lu sur l'entrée **standard**, jamais en argument de
ligne de commande (un argument finirait dans l'historique du shell). Les codes
de sortie sont adaptés aux scripts : `0` succès, `1` erreur du coffre (mot de
passe faux, fichier illisible), `2` erreur d'usage (entrée absente, coffre
introuvable).

Il cherche le coffre dans `--vault`, puis `MAGICPASSWORD_VAULT`, puis aux
mêmes emplacements que le tableau ci-dessus — voir
[`cli/README.md`](cli/README.md) pour le comportement complet et les scripts
d'auto-complétion.

## 4. Extension navigateur

```sh
cd extension
npm install
npm run build        # → extension/dist/firefox/
npm run build:chrome # → extension/dist/chrome/
```

Chaque navigateur a son **propre répertoire de sortie**, les deux manifestes
étant incompatibles (le build Firefox retire la permission Chrome `offscreen`
et `background.service_worker` ; un build Firefox chargé dans Chrome n'aurait
même aucun background).

La charger en mode développeur :

- **Chrome / Edge / Brave** : ouvrir `chrome://extensions` → activer le
  **Mode développeur** → **Charger l'extension non empaquetée** → sélectionner
  `extension/dist/chrome/`.
- **Firefox ≥ 142** : ouvrir `about:debugging#/runtime/this-firefox` →
  **Charger un module temporaire…** → sélectionner `dist/firefox/manifest.json`
  (temporaire jusqu'à la fermeture du navigateur ; pour une installation
  permanente, utiliser le `.xpi` ci-dessous).

Paquets store :

```sh
npm run package:chrome   # → dist-artifacts/magicpassword-<ver>-chrome.zip
npm run package:firefox  # → dist-artifacts/magicpassword-<ver>-firefox.xpi
npm run package:source   # → dist-artifacts/magicpassword-<ver>-extension-source.tar.gz
npm run package          # les trois
```

Depuis la racine du dépôt, les mêmes paquets s'obtiennent avec une cible
chacune :

```sh
./build.sh extension         # dist/firefox/ + dist/chrome/ + .zip Chrome + .xpi Firefox + archive source
./build.sh chrome            # .zip Chrome seul
./build.sh firefox           # .xpi Firefox seul
./build.sh extension-source  # archive source propre seule
```

L'archive source est le fichier à remettre à un store qui relit le code
(addons.mozilla.org, par exemple) : le paquet livré est minifié, donc illisible.
Elle contient les sources, le lockfile et un `SOURCE.txt` avec la recette de
reconstruction (`npm ci && npm run build:chrome`) — sans `node_modules/` ni
`dist/`.

### Utiliser l'extension

Le popup lit le coffre depuis l'une de deux **sources** (⚙️ *Configuration*,
qui ouvre la page de réglages) :

| Source | D'où vient le coffre |
|---|---|
| **Fichier local (.mpvault)** | Une copie du fichier de coffre que vous choisissez — rien ne quitte la machine. |
| **Serveur en ligne** | Le serveur de sync de la section 1, avec le même compte que l'app. Lecture seule : l'extension ne fait que **tirer**, jamais de push. |

#### Fichier local

1. Cliquer sur l'icône de la barre d'outils → **« 🔓 Ouvrir un coffre… »** :
   le fichier se choisit dans une fenêtre dédiée (le sélecteur natif refermerait
   le popup et ferait perdre le fichier), avec le mot de passe maître.
2. Sur une page de connexion, un **badge** apparaît en bas à droite (uniquement
   si la page contient un champ mot de passe). Le cliquer, choisir une entrée,
   c'est fait — le formulaire est rempli.

Le fichier n'est **pas** conservé d'une session à l'autre : chaque nouvelle
session du navigateur le redemande (le mot de passe maître n'est jamais
stocké).

#### Serveur en ligne (mode sync)

1. Côté app : connecter l'app au serveur et lui faire pousser le coffre une
   fois (section 1) — l'extension ne crée pas de coffre sur le serveur.
2. Dans l'extension : ⚙️ **Configuration** → *Source du coffre* : **Serveur en
   ligne**, puis l'**adresse du serveur** (`https://…` ; `http://` n'est
   accepté que sur `localhost`) et l'**email** du compte de l'app.
3. De retour dans le popup, l'onglet *Serveur en ligne* affiche cette adresse
   et cet email (en lecture seule) : saisir le **mot de passe serveur** et le
   **mot de passe maître**, puis **🔓 Se connecter**. Le mot de passe serveur
   n'est demandé qu'à la première connexion de la session : le **jeton de
   session** est ensuite conservé (TTL 24 h côté serveur, révoqué par un
   changement de mot de passe, effacé si le serveur ou l'email change) et un
   déverrouillage ultérieur ne demande plus que le mot de passe maître.
4. Le coffre est récupéré **en lecture seule** ; les modifications se font dans
   l'app, l'extension les récupère au pull suivant. Hors ligne, le dernier blob
   tiré dans la session est réutilisé — le mot de passe maître reste nécessaire
   pour le déchiffrer, et un jeton refusé (401) redemande toujours le mot de
   passe serveur.

> **Note (permission du navigateur)** : le mode en ligne a besoin que le
> navigateur autorise l'extension à joindre votre serveur. La permission est
> demandée **par serveur** : à l'enregistrement de l'adresse dans ⚙️
> Configuration, le navigateur affiche une invite — acceptez-la. Sans elle, le
> navigateur bloque silencieusement la requête (le serveur n'envoie pas
> d'en-têtes CORS) ; l'extension détecte ce cas et affiche un message
> « autorisation requise » explicite plutôt que « serveur injoignable ». Si
> vous l'avez refusée : réenregistrez l'adresse (ou accordez la permission
> dans le gestionnaire de compléments → MagicPassword → Permissions) et
> reconnectez-vous.

#### Dans les deux modes

- **Remplissage automatique au chargement** (case dans le popup) remplit le
  formulaire automatiquement si l'entrée correspondante existe et que les deux
  champs sont vides.
- `Ctrl+Shift+L` / `Cmd+Shift+L` remplit avec la dernière entrée utilisée sur
  ce site.
- Le popup liste toutes les entrées (recherche + copie utilisateur/mot de
  passe) ; le presse-papiers est effacé 45 s après la copie.

Le mot de passe maître n'est jamais stocké et les entrées déchiffrées vivent en
mémoire (auto-lock 5 min). Seule la source **serveur en ligne** parle au
réseau, et uniquement au serveur configuré (HTTPS obligatoire, `http` toléré
seulement sur `localhost`) ; en mode **fichier local**, rien ne quitte le
navigateur.

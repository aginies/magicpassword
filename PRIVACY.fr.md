# Politique de confidentialité

**MagicPassword** — gestionnaire de mots de passe et extension de navigateur
Version du logiciel couverte : **0.9.x** · Politique mise à jour le : **2026-12-08**

[English](PRIVACY.md) · **Français**

---

## 1. En résumé

MagicPassword est un gestionnaire de mots de passe **local-first, chiffré de bout
en bout**.

- **Nous ne collectons, ne transmettons, ne vendons et ne partageons aucune
  donnée personnelle.**
- **Aucune mesure d'audience, aucune télémétrie, aucun rapport de plantage,
  aucune publicité et aucun suivi** — dans l'application, l'extension ni le
  serveur de synchronisation.
- Votre coffre est chiffré **sur votre appareil**, avant même d'atteindre le
  disque ou le réseau. Le **mot de passe maître ne quitte jamais votre appareil**.
- La synchronisation est **facultative** et ne parle qu'à un serveur de
  synchronisation **que vous hébergez vous-même**. Le projet n'exploite aucun
  serveur et ne reçoit rien.
- La seule exception facultative est la **« vérification des fuites »**,
  **désactivée par défaut**, qui interroge un tiers en mode k-anonymat (§ 6).

---

## 2. Périmètre

Cette politique couvre le projet MagicPassword : l'application Flutter (`app/`),
l'extension de navigateur pour Chrome et Firefox (`extension/`), le noyau Dart
pur (`core/`) et le serveur de synchronisation auto-hébergé facultatif
(`server/`).

**MagicPassword est un logiciel libre (GPL-3.0-or-later).** Chacune des affirmations
ci-dessous est vérifiable dans le code source, qui reste la description faisant
foi de ce comportement.

---

## 3. Données que nous ne collectons **pas**

| Non collecté | Précisions |
|---|---|
| Mesure d'audience, télémétrie, statistiques | Aucun SDK, aucun signal, aucun contact à l'installation |
| Rapports de plantage / diagnostics | Rien n'est envoyé en cas d'échec |
| Publicité ou suivi inter-sites | Aucun SDK publicitaire, aucune empreinte |
| Votre mot de passe maître | Jamais envoyé hors de l'appareil, quel que soit le mode |
| Le contenu de votre coffre en clair | Le serveur ne stocke que du chiffré |
| Votre historique de navigation | L'extension confronte les identifiants localement, site par site |
| Contacts, fichiers, localisation, caméra, microphone | Aucune de ces permissions n'est demandée |

La version Firefox déclare `data_collection_permissions: none` dans son
manifeste, ce qui est l'expression formelle, par la plateforme, du même fait.

---

## 4. Données stockées **sur votre appareil**

Rien dans cette section ne quitte votre appareil.

### 4.1 Application (Android, iOS, macOS, Linux, Windows)

| Donnée | Où | Rôle |
|---|---|---|
| Le fichier de coffre choisi (`.mpvault`) | L'emplacement que vous choisissez | Vos mots de passe chiffrés |
| Copie du mot de passe maître pour le déverrouillage biométrique | Trousseau de la plateforme (Keychain / Keystore / Secret Service / DPAPI) | **Facultatif uniquement**, révocable dans les réglages |
| Mot de passe du compte de synchro (pour la reconnexion biométrique) | Trousseau de la plateforme | Seulement si la reconnexion biométrique est activée |
| Jeton de session de synchro | Trousseau de la plateforme | Restaure la session au lancement suivant ; expire côté serveur au bout de 24 h |
| Réglages : thème, mode AMOLED, langue, échelle de texte, délai de verrouillage, interrupteurs de fonctions | Préférences de l'application | Préférences d'interface non sensibles |
| Dernière URL de serveur et adresse du compte | Préférences de l'application | Pré-remplit la boîte de dialogue de connexion après une déconnexion |

Le fichier de coffre est chiffré avec Argon2d + un KEM post-quantique hybride
(ML-KEM-768 + X25519) + AES-256-GCM, enveloppant un fichier KDBX4 standard. Sans
votre mot de passe maître, le fichier est opaque.

### 4.2 Extension de navigateur (Chrome, Firefox)

| Donnée | Où | Durée de vie |
|---|---|---|
| Réglages non sensibles : source du coffre, délai de verrouillage, remplissage automatique, position du badge, URL du serveur, adresse du compte, horodatage de la dernière synchro | `storage.local` | Jusqu'à ce que vous les effaciez |
| Dernière entrée utilisée par site (URL de l'entrée + identifiant, plafonné à 200 sites) | `storage.local` | Jusqu'à éviction ou effacement |
| Coffre déchiffré, jeton de session, chiffré mis en cache, matériel de clé | `storage.session` | **Mémoire uniquement — effacé à la fermeture du navigateur** |
| Contenu du presse-papiers que vous copiez | Presse-papiers système | **Effacé 45 secondes après la copie** |

L'extension n'a pas de « se souvenir de moi » : le jeton de session n'est jamais
écrit sur un stockage persistant, il doit donc être ressaisi une fois par session
de navigateur.

Une version antérieure de l'application stockait le jeton de session dans des
préférences en clair ; la version actuelle le migre vers le trousseau de la
plateforme et **supprime la copie en clair**.

---

## 5. Le serveur de synchronisation facultatif (auto-hébergé)

La synchronisation est **désactivée tant que vous ne la configurez pas**, et ne
se connecte qu'au serveur **que vous** désignez. HTTPS est imposé par le code
(`http` n'est toléré que sur localhost), car le mot de passe du compte et le
jeton de session transitent par cette connexion.

Le serveur est une petite API REST au-dessus de SQLite. Il stocke :

| Donnée | Précisions |
|---|---|
| Adresse e-mail du compte | Identifie le compte |
| Empreinte du mot de passe du compte + sel | **Argon2id**, salée. Le mot de passe en clair n'est jamais stocké, et le **mot de passe maître du coffre est un secret distinct que le serveur ne voit jamais** |
| Date de création du compte, date du dernier accès | Sert uniquement à la purge des comptes inactifs (§ 8) |
| Le bloc du coffre | **Chiffré opaque.** Le serveur ne peut pas le déchiffrer |
| Historique des versions du coffre | Jusqu'à 20 versions chiffrées précédentes par compte, en ajout seulement, pour restauration |
| Groupes partagés | Nom du groupe, adhésions, et clé de groupe scellée de chaque membre — tout est opaque au serveur |
| Sessions | Un **hash SHA-256** du jeton (jamais le jeton lui-même), un libellé d'appareil que vous choisissez, date de création et d'expiration. Expiration à 24 h, au plus 5 sessions simultanées par compte |

**Journaux d'exploitation.** Le serveur écrit une ligne d'audit sur sa sortie
standard pour chaque action : horodatage, action, adresse du compte, et un détail
bref (code de statut, version, somme de contrôle). Lorsqu'une limite de débit est
atteinte, l'adresse IP du client est incluse dans cette ligne. Les adresses IP
sont aussi retenues **en mémoire uniquement** pour la limitation de débit, dans
une table de taille bornée purgée en continu ; elles ne sont jamais écrites dans
la base de données. La conservation des journaux relève entièrement de celui qui
exploite le serveur.

**Qui est responsable de traitement ?** Comme vous hébergez le serveur, **c'est
vous** le responsable de traitement des données qu'il contient, et la
juridiction ainsi que la politique de votre hébergement lui sont applicables. Le
projet MagicPassword n'y a aucun accès.

---

## 6. Service tiers : vérification des fuites (facultative, désactivée par défaut)

L'application peut signaler si un mot de passe figure dans une fuite de données
connue.

- **Désactivée par défaut.** Il faut l'activer dans les réglages *et* sélectionner
  le filtre « Compromis ».
- Elle utilise l'API publique **Have I Been Pwned — « Pwned Passwords »** en mode
  **k-anonymat** : pour chaque mot de passe, seuls les **5 premiers caractères
  hexadécimaux de son SHA-1** sont envoyés. Le mot de passe lui-même et son hash
  complet **ne quittent pas l'appareil** ; la comparaison est terminée localement.
- Conséquence : l'exploitant de l'API (Have I Been Pwned) voit la requête et,
  comme pour toute requête HTTP, votre adresse IP. Il ne peut pas déterminer quel
  mot de passe vous avez interrogé — un préfixe de 5 caractères correspond à
  environ 600 000 hash candidats.
- Les réponses sont mises en cache en mémoire pour la session et effacées au
  verrouillage du coffre.

Aucun autre tiers n'est contacté. En particulier, l'extension et l'application
n'effectuent **aucune recherche de mise à jour, aucun contrôle de licence et
aucun « phone home »**.

---

## 7. Spécificités de l'extension de navigateur

- **Permissions.** `storage`, `activeTab`, `clipboardWrite`, `alarms`,
  `offscreen`. Les permissions d'hôte sont **optionnelles** et ne sont demandées
  que pour l'origine du serveur de synchronisation que vous saisissez — jamais
  accordées à l'installation.
- **Script de contenu.** Il s'exécute sur les pages pour que le panneau de
  remplissage automatique et le badge puissent apparaître. Il confronte vos
  entrées de coffre **localement au site courant** et ne remplit le formulaire que
  si vous le lui demandez. Il ne lit, ne stocke ni ne transmet le contenu des
  pages, ni vers nous ni vers qui que ce soit d'autre.
- **Capture.** L'enregistrement d'un identifiant détecté dans le coffre n'a lieu
  que sur une action explicite de votre part.
- **Presse-papiers.** Un secret copié est écrasé au bout de 45 secondes afin de ne
  pas traîner dans l'historique du presse-papiers.
- **Code distant.** Aucun. Les pages de l'extension sont verrouillées par une
  politique de sécurité du contenu (`script-src 'self'`), et aucun contenu distant
  n'est chargé.

---

## 8. Conservation et suppression

**Sur votre appareil :** supprimer l'application ou l'extension, ou vider son
stockage, retire tout ce qui figure au § 4. Supprimer le fichier de coffre retire
vos mots de passe.

**Sur le serveur de synchronisation :**

- **Supprimer votre compte** — l'application peut le supprimer
  (`DELETE /api/account`) : le compte, son coffre, son historique, ses sessions et
  ses adhésions à des groupes partent en une seule opération. L'extension
  n'expose pas encore cette action.
- **Comptes inactifs** — le serveur peut purger les comptes sans activité depuis
  plus de *N* jours. Le défaut est de **360 jours** ; il est configurable par
  l'exploitant et peut être désactivé entièrement (`--stale-days 0`). La purge
  s'exécute au démarrage puis une fois par jour.
- **Sessions** — elles expirent au bout de 24 heures et peuvent être révoquées une
  à une depuis « Vos appareils » à tout moment.
- **Historique du coffre** — plafonné à 20 versions par compte ; les versions plus
  anciennes sont écartées automatiquement.

Comme le bloc stocké est du chiffré, ce sont les lignes supprimées qui comptent :
il ne reste aucun résidu lisible sur le serveur.

---

## 9. Vos contrôles

| Vous pouvez | Où |
|---|---|
| Utiliser le gestionnaire **sans aucun compte** | Coffre local uniquement |
| Couper la synchronisation **à tout moment** | Réglages de l'app / de l'extension |
| Activer ou désactiver le **déverrouillage biométrique** | Réglages de l'app (facultatif, révocable) |
| Activer ou désactiver la **vérification des fuites** | Réglages de l'app (désactivée par défaut) |
| Révoquer un **appareil / une session** | « Vos appareils » |
| **Restaurer** une version précédente du coffre, **supprimer votre compte** | App : historique du coffre / réglages |
| Vider le **presse-papiers** plus tôt | Copiez autre chose, ou verrouillez le coffre |

---

## 10. Notes de sécurité — lissons les faits

Aucun gestionnaire de mots de passe n'est incassable. Limites connues, énoncées
franchement :

- Le **mot de passe maître est présent en RAM** tant que l'application est
  déverrouillée (nécessaire pour recharger le coffre après une synchro). Il est
  remis à zéro au verrouillage et jamais écrit sur disque par le contrôleur.
- Le **composant X25519 du KEM hybride est une implémentation maison, non à temps
  constant**. Elle convient à son usage actuel (une clé dérivée localement depuis
  le mot de passe maître, sans canal hostile), mais devrait être remplacée par une
  implémentation éprouvée avant d'être utilisée pour un échange réseau. Elle n'est
  pas employée ainsi aujourd'hui.
- Les **champs personnalisés sont stockés en clair dans le XML** du fichier KDBX4
  (seuls le mot de passe standard et la clé d'API sont des valeurs protégées). Le
  fichier entier étant chiffré, l'impact au repos est nul.
- Le serveur de synchronisation **ne termine pas lui-même le TLS** : placez-le
  derrière un reverse proxy que vous maîtrisez.
- Perdre votre mot de passe maître signifie **perdre le coffre**. Il n'existe
  aucun moyen de récupération, par conception.

---

## 11. Enfants

MagicPassword est un outil à destination du grand public et ne s'adresse pas aux
enfants. Il ne collecte aucune donnée auprès de quiconque, de quelque âge que ce
soit.

---

## 12. Évolution de cette politique

Le logiciel étant open source, les évolutions de comportement sont visibles dans
l'historique des commits du dépôt public. La date en haut de cette page reflète la
dernière révision du texte de la politique. Les changements substantiels seront
annoncés dans les notes de version du dépôt.

---

## 13. Contact

Pour toute question sur cette politique : **antoine@ginies.org**.
Code source et suivi des incidents : le dépôt public du projet.

---

*Ce document décrit le logiciel tel qu'il est implémenté. Il ne constitue pas un
conseil juridique.*
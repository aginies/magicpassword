# MagicPassword — serveur de synchronisation

[English](README.md) · **Français**

Serveur REST simple (Dart, `shelf`) sur **SQLite** (`sqlite3`). Il ne stocke
que le coffre **chiffré** (E2E) : ni mot de passe maître, ni contenu en clair,
ni clé de déchiffrement. Le blob est le coffre déjà encapsulé PQC côté client.

## Mots de passe de compte

Le mot de passe **de compte** (authentification REST) est distinct du mot de
passe maître du coffre, qui n'est jamais transmis (chiffrement de bout en bout).
Il est stocké salé (16 o) et haché en **Argon2id** (RFC 9106) : 64 MiB,
3 itérations, 1 lane, 32 o de sortie ; les calculs sont sérialisés par un
sémaphore (64 Mo de RAM par calcul).

Les comptes créés avec l'ancienne variante **Argon2d** restent valables : la
vérification tente Argon2id puis Argon2d, et un hash Argon2d est réhaché en
Argon2id à la première connexion réussie (tracé dans le journal d'audit :
« upgraded password hash to Argon2id »). Les hachés de compte ne sont **pas**
dans le coffre : changer le mot de passe maître ne les touche pas, et
inversement.

## Démarrer

```sh
dart pub get
PORT=8888 DB_PATH=./magicpassword_server.db dart run bin/server.dart
```

Options (lignes de commande, surchargent les variables d'environnement) :

| Option         | Variable     | Défaut                      | Rôle |
|---|---|---|---|
| `--db PATH`    | `DB_PATH`    | `magicpassword_server.db` | chemin de la base SQLite |
| `--port N`     | `PORT`       | `8888`                    | port d'écoute |
| `--stale-days N` | `STALE_DAYS` | `360`                   | purger les comptes inactifs depuis plus de N jours (`0` désactive) |
| `--session-ttl-days N` | `SESSION_TTL_DAYS` | `4` | durée de vie des sessions en jours (les jetons d'authentification expirent après N jours) |
| `--registration-token T` | `REGISTRATION_TOKEN` | *(vide)* | si défini, `POST /api/register` exige ce jeton ; sinon inscription ouverte |
| `--trust-proxy` | `TRUST_PROXY` (`1`/`true`/`yes`/`on`) | désactivé | lit `X-Forwarded-For` pour l'IP cliente (rate limiting) ; **uniquement** derrière un reverse proxy maîtrisé |

`-h` / `--help` affiche l'aide. Si la base ne peut pas être ouverte
(répertoire absent ou non accessible en écriture), le serveur s'arrête avec
une erreur lisible plutôt qu'une trace de pile.

Limites anti-abus : body limité à 50 Mo sur les endpoints de contrôle, à
24 Mo sur `PUT /api/vault` et à 12 Mo sur `PUT /api/groups/:id/vault` (le blob
y voyage en base64), blob du coffre plafonné à 16 Mio et blob de groupe à
8 Mio une fois décodés ; longueurs de champ plafonnées (email 254 / mot de
passe 256 caractères) ; au plus 5 sessions vivantes par utilisateur. Pour un
serveur exposé sur internet, définir un jeton d'inscription et ajouter un rate
limiting par IP au reverse proxy TLS sur `/api/login` et `/api/register`.

Derrière un proxy, l'IP cliente utilisée pour le rate limiting est celle de la
connexion TCP tant que `--trust-proxy` (ou `TRUST_PROXY=1`) n'est pas activé. Ne
pas l'activer sur un serveur joignable directement : `X-Forwarded-For` est écrit
par le client, qui choisirait alors sa propre clé de rate limit (inscriptions et
tentatives de login illimitées). Une fois activé, c'est la **dernière** entrée de
l'en-tête qui est retenue — celle que le proxy ajoute
(`$proxy_add_x_forwarded_for`), les précédentes étant fournies par le client.

Les jetons de session sont stockés sous forme d'empreinte (`sessions.token_hash`
= `sha256(jeton)`), jamais en clair : un dump de la base ou une sauvegarde volée
ne donne aucune session utilisable. Une base existante est migrée
automatiquement au démarrage (les sessions vivantes restent valides).

Durabilité : la base SQLite tourne en mode WAL avec `synchronous = NORMAL`
(un fsync par point de contrôle au lieu d'un par transaction) et
`busy_timeout = 5000`. Un crash du processus ou de la machine ne perd rien ;
seule une coupure d'alimentation peut emporter les dernières transactions, et
le client renvoie alors son état complet à la version suivante. Le suivi
d'activité (`users.last_access_at`, utilisé par la purge des comptes
orphelins) n'est écrit qu'une fois par heure et par utilisateur, pas à chaque
requête authentifiée.

> **Production** : le serveur n'écoute que du HTTP en clair. Le placer derrière
> un reverse proxy **TLS** (Apache, Caddy, nginx, …) — voir la section
> *Derrière un reverse proxy TLS* de INSTALL.fr.md pour un exemple complet.
> Le chiffrement du canal est assuré par TLS ; le blob est de plus chiffré de
> bout en bout (PQC).

## systemd

[`systemd/magicpassword-sync.service`](systemd/magicpassword-sync.service) est
une unité durcie prête à installer : compte système `magicpassword` dédié,
`StateDirectory=/var/lib/magicpassword` pour la base, redémarrage sur échec et
bac à sable (`ProtectSystem=strict`, filtre d'appels système, aucun privilège).

Les étapes d'installation sont dans [INSTALL.fr.md](../INSTALL.fr.md). Les
réglages propres à la machine vont dans `/etc/default/magicpassword-sync`
(mêmes variables `PORT`, `DB_PATH`, `STALE_DAYS`) plutôt que dans l'unité, pour
que les mises à jour ne les écrasent jamais.

## API

Toutes les réponses sont JSON. L'auth utilise `Authorization: Bearer <token>`.

| Méthode | Chemin            | Corps                                        | Réponse |
|---|---|---|---|
| POST | `/api/register` | `{email, password}` | `{token}` (409 si email pris) |
| POST | `/api/login`    | `{email, password}` | `{token}` (401 si mauvais) |
| GET  | `/api/vault`    | — (auth) | `{blob, version, timestamp, checksum}` (404 si vide) |
| PUT  | `/api/vault`    | `{blob, version[, timestamp], checksum}` (auth) | `{stored:true, version, timestamp, checksum}` |
| POST | `/api/vault/lock` | — (auth) | `{locked:true, expires_at}` — 423 `{error, locked_by, expires_at}` si un autre verrou est tenu |
| DELETE | `/api/vault/lock` | — (auth) | `{released:true}` (idempotent) |
| DELETE | `/api/account` | — (auth) | 204 |
| DELETE | `/api/session` | — (auth) | `{revoked:true}` (401 sans jeton valide) |
| GET | `/api/vault/history` | — (auth) | `{entries:[{id, version, timestamp, checksum, size}]}` (plus récent d'abord, sans blob) |
| GET | `/api/vault/history/{id}` | — (auth) | `{blob, version, timestamp, checksum}` (404 si inconnu) |
| PUT | `/api/vault/history/{id}/restore` | — (auth) | `{restored:true, version, timestamp, checksum}` (404 si inconnu) |
| GET | `/api/sessions` | — (auth) | `{sessions:[{id, label, created_at, expires_at, current}]}` |
| PUT | `/api/sessions/{id}` | — (auth) | `{renamed:true, label}` — corps `{label}` (404 si ce n'est pas votre session) |
| DELETE | `/api/sessions/{id}` | — (auth) | `{revoked:true}` (404 si ce n'est pas votre session) |

`POST /api/register` et `POST /api/login` acceptent aussi un `deviceLabel`
facultatif (≤ 64 caractères) stocké avec la session et affiché par « Vos
appareils » (`GET /api/sessions`) ; `PUT /api/sessions/{id}` en renomme un
après coup pour reconnaître un appareil avant de le révoquer. L'historique
du coffre est append-only :
chaque push archive le blob précédent, en conservant les 20 dernières
versions par compte (`Db.maxVaultHistoryPerUser`) ; les plus anciennes sont
élaguées. `PUT …/restore` réassigne un timestamp monotone neuf : les autres
appareils tirent la version restaurée à leur prochain sync.

**Verrou de push.** Les clients qui écrivent se coordonnent via un verrou par
coffre (`lock → pull → push → unlock`) : `POST /api/vault/lock` l'acquiert
pour la session appelante, TTL 60 s (re-`POST` le renouvelle ; verrou expiré
ou propre à la session → reacquisition ; verrou d'une **autre** session vivante
→ **423** avec `locked_by` — le label de session — pour nommer l'appareil).
Tant qu'un verrou d'une autre session est vivant, `PUT /api/vault` et
`PUT …/restore` sont refusés avec 423 **à tous les autres aussi** (règle
stricte : les vieux clients qui poussent sans le protocole rejouent simplement
au tick suivant — l'écriture est refusée, jamais écrasée en silence). Un
`PUT /api/vault` ou une restauration réussis **libèrent le verrou du porteur
automatiquement** ; `DELETE /api/vault/lock` le libère explicitement
(idempotent, p. ex. après un push en échec).

`blob` est en base64. `timestamp` est en millisecondes. Les mots de passe font
au moins 8 caractères à la **création** (inscription, changement) ; le login
n'est pas borné par le bas, les comptes créés avant la règle restent utilisables.

### Groupes de partage

Un groupe est un second blob KDBX *partagé*, avec sa propre version et un
`key_version`. Le serveur stocke et arbitre ; la clé du groupe (`K_g`, code
MPG1) s'échange hors ligne (QR code), le contenu du groupe reste donc
illisible pour le serveur.

Pour qu'un membre n'ait pas à scanner ce QR sur **chaque** appareil, il peut
déposer une copie **scellée** de `K_g` (`GET`/`PUT …/key`). Le blob est scellé
côté client avec la clé de son coffre personnel (`GroupKeySeal`, HKDF +
AES-256-GCM, 118 octets) : opaque ici, lisible uniquement par ses autres
appareils — ceux qui savent ouvrir ce coffre. Une ligne par (groupe, membre),
avec la `key_version` pour laquelle le sceau a été produit.

| Méthode | Chemin | Corps | Réponse |
|---|---|---|---|
| GET | `/api/groups` | — | `[{id, name, key_version, role}]` |
| POST | `/api/groups` | `{name}` | `{id}` (201 ; l'appelant devient `owner`) |
| GET | `/api/groups/{id}` | — | `{id, name, key_version, role, members:[{user_id, email, role}]}` |
| POST | `/api/groups/{id}/members` | `{email}` | 204 (propriétaire seulement, sinon 403) |
| DELETE | `/api/groups/{id}/members/{userId}` | — | 204 ; `key_version++` |
| GET | `/api/groups/{id}/vault` | — | `{blob, version, timestamp, checksum}` (404 si vide) |
| PUT | `/api/groups/{id}/vault` | `{blob, version[, timestamp], checksum}` | `{stored:true, version, timestamp, checksum}` |
| GET | `/api/groups/{id}/vault/meta` | — | `{version, timestamp, checksum, size}` (404 si vide) |
| GET | `/api/groups/{id}/key` | — | `{key_version, sealed_key}` (404 si absent, ou scellé pour une `key_version` antérieure) |
| PUT | `/api/groups/{id}/key` | `{key_version, sealed_key}` | `{stored:true, key_version}` (409 si `key_version` périmée, 413 au-delà de 4 Ko) |

`403` signifie « pas membre de ce groupe » (ou « pas propriétaire » sur la
gestion des membres) — ce n'est pas un échec d'authentification, lequel est
`401`. Chaque révocation incrémente `key_version` : le client re-chiffre le
coffre du groupe avec un nouveau `K_g`, et un membre dont la clé locale est plus
ancienne doit obtenir la nouvelle (le QR du propriétaire, ou un sceau redéposé
par un de ses propres appareils). Une rotation purge aussi tous les sceaux du
groupe — ils décrivent l'ancienne `K_g`. Retirer le dernier membre d'un groupe
supprime le groupe, son blob et ses sceaux (cascade).

Le sceau d'un membre n'est jamais servi à un autre : chacun ne lit que sa propre
ligne (et ne saurait de toute façon pas desceller celle des autres).

## Conflits

« Le dernier push reçu gagne, ordonné par le serveur » : tout `PUT` est
stocké, et le serveur assigne lui-même le timestamp (son propre horodatage,
monotone — `max(now, stocké + 1)`, il ne recule jamais). Le champ `timestamp`
client est accepté pour la rétrocompatibilité mais **ignoré**.

Pourquoi ne pas faire confiance à l'horloge du client ? Un appareil dont
l'horloge est en retard sur le timestamp déjà stocké (posé par un autre
appareil à l'heure juste) se voyait rejeter son push (`409`), et l'app
supprimait alors le changement en silence — une suppression faite sur un
téléphone en retard n'atteignait jamais le serveur, alors que la même
suppression depuis un poste à l'heure juste fonctionnait.

## Journal d'audit (debug sync)

Chaque opération écrit une ligne horodatée sur stdout — **qui** (email),
**quoi** (action, version du coffre, taille, résultat), **quand** (ISO-8601) :

```
2026-12-01T10:15:03.412 REGISTER user@example.com ok
2026-12-01T10:15:40.017 LOGIN user@example.com ok
2026-12-01T10:16:02.511 PUSH user@example.com v=12 ts=1764583962511 size=98304B stored
2026-12-01T10:17:10.208 PUSH user@example.com v=12 ts=1764583800000 REJECTED (server has v=13 ts=1764583999999)
2026-12-01T10:18:44.900 PULL user@example.com v=13 ts=1764583999999 size=98304B
2026-12-01T10:19:01.303 DELETE user@example.com account + vault
```

Aucun secret n'y figure jamais (ni mot de passe, ni jeton, ni blob). Pour
vérifier d'un coup d'œil si un appareil pousse bien ses données :
`dart run bin/admin.dart list` affiche la version du coffre stocké et la date
du dernier push de chaque compte.

## Nettoyage des comptes

Chaque compte est suivi par son **dernier accès** (login / pull / push). Pour
garder la base à l'abri des comptes orphelins (app désinstallée, données
locales effacées, …), le serveur purge les comptes inactifs depuis plus de
`STALE_DAYS` jours (défaut **360**) au démarrage et une fois par jour.

On peut aussi gérer les comptes **manuellement** avec l'outil d'admin :

```sh
# Lister tous les comptes (id, email, création, dernier accès, version du coffre + dernier push)
dart run bin/admin.dart list

# Purger un compte précis (par email)
dart run bin/admin.dart purge --email user@example.com

# Purger les comptes inactifs depuis plus de N jours
dart run bin/admin.dart purge --stale 365

# Purger TOUS les comptes (danger)
dart run bin/admin.dart purge --all

# Utiliser une autre base
dart run bin/admin.dart list --db /chemin/vers/autre.db
```

Sur un hôte sans SDK Dart, utiliser le binaire précompilé — il est dans les
archives de publication (`magicpassword-sync-<tag>-linux-x64.tar.gz`,
`magicpassword-sync-<tag>-windows-x64.zip`, sous le nom
`magicpassword-admin.exe`) — ou le compiler une fois et le copier :

```sh
./build.sh admin            # → server/bin/magicpassword-admin (autonome)
magicpassword-admin list --db /var/lib/magicpassword/magicpassword_server.db
```

Mêmes sous-commandes, mêmes options. Sans `--db` (ni `DB_PATH`), il ouvre
`magicpassword_server.db` **dans le répertoire courant** : passer `--db` sauf à
le lancer depuis le répertoire de données du serveur.

## Accès direct à la base

Pour l'inspection bas niveau, un wrapper shell autour de `sqlite3` (aucun build
Dart) : `scripts/db.sh`. Les commandes de lecture n'écrivent jamais et ne créent
pas de fichier WAL ; les commandes d'écriture demandent confirmation (`--yes`
pour l'éviter).

```sh
scripts/db.sh                   # vue d'ensemble : taille, schéma, compteurs
scripts/db.sh users             # comptes + état du coffre
scripts/db.sh users --stale 30  # seulement les comptes inactifs depuis 30 j
scripts/db.sh vaults            # blobs des coffres (taille, version, push)
scripts/db.sh sessions          # sessions, avec l'état actif/expiré
scripts/db.sh groups            # groupes de partage + membres
scripts/db.sh sql "SELECT …"    # requête libre (connexion en lecture seule)
scripts/db.sh backup            # copie cohérente `.backup`, horodatée
scripts/db.sh purge-sessions    # supprime les sessions expirées
scripts/db.sh vacuum            # compacte et tronque le WAL
```

La base traitée est `--db CHEMIN`, sinon `$DB_PATH`, sinon
`server/magicpassword_server.db`. Le cycle de vie des comptes (purge par
e-mail, par ancienneté, totale) reste dans `bin/admin.dart`.

## Tests

```sh
dart test
```

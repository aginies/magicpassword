# Partage entre utilisateurs — version simple (v2)

> Statut : **livré** (2026-12-02) · Remplace `partage-groupes` v1 (trop lourde).
> Implémentation : `server` (routes `/api/groups`), `core` (`GroupKeyCode` MPG1),
> `app` (`GroupController`, `groups_screen`, `group_detail_screen`, `share_in_group`).
> Principe directeur : **réutiliser ce qui existe** (coffre KDBX + `VaultFile` + sync blob),
> **zéro nouveau format cryptographique**.

## 1. Principe

Un groupe **est un coffre KDBX partagé**, exactement comme le coffre personnel : un seul blob
chiffré, une version, un checksum. La clé du groupe (`K_g`, 32 octets aléatoires) est transmise
au membre par **QR / code** au moment où il rejoint le groupe.

```
coffre perso (KDBX + enveloppe MPQ1)          coffre de groupe (KDBX + enveloppe MPQ1)
   mot de passe maître                           "mot de passe" = hex(K_g)

        partager une entrée  ──copie──▶  entrée dans le coffre du groupe
```

Conséquences (toutes bonnes) :

- Entrées du groupe = vrais `Entry` → **TOTP, passkeys, champs perso, corbeille, recherche,
  force du mot de passe** fonctionnent sans une ligne de code supplémentaire.
- Rien à ajouter côté crypto : `VaultFile.create/open/save` + `changePassword` (rotation) suffisent.
- Sync = le pattern existant : `version` + `timestamp` + `checksum`, `409` + « pull puis retry ».

## 2. Vérifications faites dans le code

| Hypothèse du plan v1 | Réalité vérifiée | Conséquence |
|---|---|---|
| Il faut un format d'item + `Entry ⇄ JSON` | `Entry` n'a **ni** `toJson` **ni** `fromJson` (`core/lib/vault/entry.dart`) | **Supprimé** : le blob du groupe est un KDBX, pas du JSON |
| Endpoints par item + `rev` + tombstones | Le serveur ne connaît qu'un blob/version/checksum (`vaults`, `_putVault`) | **Supprimé** : même modèle pour le groupe |
| Résolution de conflits dédiée | `SyncService` fait déjà « pull d'abord, push ensuite » (`_pullThenRetryPush`, `onLocalReplaced`) | **Supprimé** : on réutilise |
| `HybridKem` + `AesGcm` pour envelopper `K_g` par membre | Existent (`encapsulate/decapsulate`, AAD supporté) | **Reporté en option** (§9), pas nécessaire en v1 |
| `AesGcm` avec AAD | ✔ supporté (`aes_gcm.dart`, `aad` optionnel) | inutile ici |
| Besoin d'`uuid` pour les ids | `pubspec.yaml` n'a **pas** de package `uuid` | ids du groupe = id serveur `INTEGER`, aucun id client |
| Helpers serveur à créer | `_requireAuth`, `_body`, `_json`, `_ApiError`, `_audit`, cap 50 Mo existent ; **pas** de `_memberOf` | 1 helper à ajouter |
| Migration DB risquée | `_migrate()` idempotent (`CREATE TABLE IF NOT EXISTS`) | ajout de 3 tables direct |
| Stockage local de secrets | `flutter_secure_storage` déjà utilisé (unlock/main/settings) | `K_g` y est rangée |
| Rotation de clé | `UnlockedVault.changePassword(String)` existe | réutilisée telle quelle |
| Tests serveur | `server/test/server_test.dart` (16,7 Ko) existe | on étend |

## 3. Ce que la v2 ne fait pas (assumé)

- pas de permission par entrée : un membre du groupe voit **toutes** les entrées du groupe ;
- pas de sync par entrée : un blob par groupe, « dernier écrivain gagne » (comme le coffre perso
  aujourd'hui) ;
- pas d'invitation par email : rejoindre = scanner un QR fourni par le propriétaire ;
- pas de rôles : `owner` (peut tout) / `member` (lit et écrit les entrées) ;
- la révocation n'est **pas rétroactive** (le membre révoqué garde ce qu'il a déjà téléchargé).

## 4. Modèle de données serveur (`server/lib/src/db.dart`)

```sql
CREATE TABLE IF NOT EXISTS groups (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  name        TEXT NOT NULL,
  key_version INTEGER NOT NULL DEFAULT 1,   -- incrémenté à chaque rotation
  created_by  INTEGER REFERENCES users(id) ON DELETE SET NULL,
  created_at  INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS group_members (
  group_id INTEGER NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
  user_id  INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  role     TEXT NOT NULL,                   -- 'owner' | 'member'
  added_at INTEGER NOT NULL,
  PRIMARY KEY (group_id, user_id)
);

-- Miroir exact de `vaults`
CREATE TABLE IF NOT EXISTS group_vaults (
  group_id   INTEGER PRIMARY KEY REFERENCES groups(id) ON DELETE CASCADE,
  blob       BLOB NOT NULL,
  version    INTEGER NOT NULL,
  timestamp  INTEGER NOT NULL,
  checksum   TEXT NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_members_user ON group_members(user_id);
```

## 5. API (7 routes, toutes derrière `_requireAuth`)

| Méthode | Route | Corps | Réponse |
|---|---|---|---|
| `GET` | `api/groups` | — | `[{id,name,role,key_version}]` |
| `POST` | `api/groups` | `{name}` | `{id}` — créateur = `owner`, blob initial poussé par le client |
| `GET` | `api/groups/{id}` | — | `{id,name,key_version,role,members:[{email,role}]}` |
| `POST` | `api/groups/{id}/members` | `{email}` | `204` — `owner` uniquement (le membre a déjà `K_g` via QR) |
| `DELETE` | `api/groups/{id}/members/{uid}` | — | `204` + `key_version++` — `owner` |
| `GET` | `api/groups/{id}/vault` | — | `{blob,version,timestamp,checksum}` · `404` si vide |
| `PUT` | `api/groups/{id}/vault` | `{blob,version,timestamp,checksum}` | `{stored:true}` · **`409`** avec l'état serveur (comme `_putVault`) |

Règles :

- helper `_requireMember(Request, int groupId)` → `(userId, role)` ; `403` si non membre, `404` si
  groupe inexistant (anti-énumération) ;
- `name` ≤ 64 cars, `blob` ≤ 8 Mio (un groupe est petit), `checksum` ≤ 128 cars ;
- audit : `GROUP_CREATE`, `GROUP_JOIN`, `GROUP_LEAVE`, `GROUP_REMOVE`, `GROUP_PUSH` (sans contenu) ;
- quitter : `DELETE api/groups/{id}/members/{self}` autorisé au membre non-`owner` ;
- un groupe sans membre est supprimé (cascade), ainsi que son blob ;
- purge : mêmes `--stale-days` que les comptes (inactivité du groupe).

## 6. Clé de groupe et QR

Format du code de partage (petit, QR-friendly) :

```
MPG1 | group_id(big-endian 4) | key_version(1) | K_g(32)   → base32, ~66 cars
```

- Le propriétaire affiche le QR (`qr_flutter` déjà utilisé dans `share_screen.dart`) + le code en
  texte pour copier/coller.
- Le destinataire : *Réglages → Groupes → Rejoindre* → scan → `K_g` stockée dans
  `flutter_secure_storage` (`group.<id>.key`), puis `POST api/groups/{id}/members {email}`.
- `K_g` reste **en mémoire** quand un groupe est ouvert, jamais dans un fichier en clair.
- Le blob du groupe est ouvert via `VaultFile.open(bytes, hex(K_g))`, sauvegardé via
  `VaultFile.save(vault)`.

## 7. Application

| Fichier | Rôle |
|---|---|
| `app/lib/sync/group_client.dart` (nouveau) | 7 appels HTTP, miroir de `sync_client.dart` (mêmes exceptions : `SyncAuthException`, `SyncNetworkException`, `SyncConflictException`) |
| `app/lib/state/group_controller.dart` (nouveau) | groupes, `K_g` en mémoire, ouverture/fermeture du `UnlockedVault` du groupe, push/pull du blob |
| `app/lib/ui/groups_screen.dart` (nouveau) | liste, créer, rejoindre (QR/code), quitter, révoquer, régénérer le QR |
| `app/lib/ui/group_detail_screen.dart` (nouveau) | entrées du groupe : réutilise `EntryTile` et l'écran d'édition existant |
| `app/lib/ui/settings_screen.dart` | entrée **Groupes de partage** (section Données) |
| `app/lib/ui/vault_screen.dart` | menu d'entrée → **Partager dans un groupe…** |
| l10n EN/FR/DE | ~12 clés (`groups`, `groupCreate`, `groupJoin`, `groupLeave`, `groupRevoke`, `shareInGroup`, `sharedIn`, `shareContainsTotp`,…), `scripts/check-i18n.sh` vert |

Partage = **copie** : `createEntry()` dans le coffre du groupe, champs copiés (titre, user, pass,
url, notes, tags, TOTP, passkey, champs perso) ; l'entrée perso reçoit un **tag**
`partagé:<groupe>` (aucun nouveau stockage). Avertissement si l'entrée contient un TOTP.

Rotation (révocation d'un membre) :

1. `owner` : `DELETE members/{uid}` → serveur `key_version++` ;
2. `owner` ouvre le coffre du groupe (ancienne `K_g`), `changePassword(hex(K_g'))`, `save` ;
3. `PUT api/groups/{id}/vault` ;
4. `owner` re-affiche le QR ; les membres restants re-scannent et re-poussent.

Blocage simple : si le blob serveur a `key_version` supérieure à la clé locale, le client refuse
d'ouvrir et propose **Rejoindre à nouveau** (scan du QR).

## 8. Tests

| Niveau | Fichier | Cas |
|---|---|---|
| core | `core/test/group_vault_test.dart` | KDBX créé avec `hex(K_g)` ouvert/sauvegardé, `changePassword` + relecture avec la nouvelle clé, ancienne clé refusée |
| serveur | `server/test/group_test.dart` | création, `POST members` (403 si non owner), `403` hors groupe, `409` sur push obsolète, `key_version++` à la révocation, cascade |
| app | `app/test/group_client_test.dart` | mapping HTTP → exceptions, corps des requêtes |
| app | `app/test/group_controller_test.dart` | `K_g` en mémoire uniquement, pull avant push, `key_version` périmée → erreur explicite |
| app | `app/test/group_share_widget_test.dart` | partager une entrée → présente dans le groupe + tag local, rejoindre via code |
| CI | `flutter analyze` / `flutter test` / `dart test` (core, server) / `scripts/check-i18n.sh` | |

## 9. Option « niveau 1 » (plus tard, si besoin)

Remplacer le QR par une **invitation par email** : chaque compte publie une clé publique hybride
(`PUT api/keys`) et le propriétaire enveloppe `K_g` avec `HybridKem.encapsulate` (format `MPGK`,
1,1 Ko par membre). Le blob du groupe **ne change pas** — seule la transport de `K_g` évolue.
S'ajoute alors `POST api/groups/{id}/members {email, wrapped_key}` + `GET api/keys/{email}` (rate-limité).
Coût : ~+1 jour. À faire seulement si « scanner un QR » devient gênant.

## 10. Effort

| Lot | Estimation |
|---|---|
| Serveur (3 tables, 7 routes, tests) | ~0,5 j |
| `GroupController` + `group_client` + tests | ~0,5 j |
| UI (groupes, détail, partage, QR, l10n) | ~1 j |
| **Total v1 simple** | **~2 j** (contre 4–5 j pour la v1 du plan) |

## 11. Décisions prises (livraison)

1. **Partage = copie** et non référence, avec tag local `partagé:<groupe>` — retenu : la
   suppression du tag ne casse rien, et l'entrée perso reste autonome.
2. **Rejoindre par code MPG1 / QR seulement** (pas d'invitation email) — l'option « niveau 1 »
   (§9) reste ouverte si le scan devient gênant.
3. Marquage « Partagé » = **tag** sur l'entrée perso (visible, cherchable, exporté en CSV).
4. Le partage se déclenche depuis le menu de l'**écran de détail** d'une entrée (la liste n'a pas
   de menu par ligne) ; les groupes se gèrent dans **Réglages → Groupes de partage**.
5. Révocation : `key_version++` côté serveur, re-chiffrement du coffre du groupe avec un nouveau
   `K_g` côté propriétaire, rescénarisation demandée aux membres restants.

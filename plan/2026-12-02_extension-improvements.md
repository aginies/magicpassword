# Extension — pistes d'amélioration

> Revue du code de l'extension (`extension/src/`) le 2026-12-02, après la
> 0.6.0 (2FA TOTP, shadow DOM, champs cachés). Classé par valeur/effort.
> Rien ici n'est décidé : c'est une liste de travail, pas un engagement.

## 1. Le grand écart : pas de synchro

L'extension est un **client en lecture seule d'un fichier `.mpvault` local**.
L'app a la synchro serveur (E2E, blobs PQC) — l'extension non. Conséquences :

- le coffre devient périmé dès qu'il change sur le téléphone ; la copie du
  « coffre mémorisé » pourrit (le bouton « Actualiser » re-choisit le fichier
  à la main) ;
- le serveur a déjà tout ce qu'il faut (REST, jeton d'inscription, limites
  anti-abus).

**Pull au déverrouillage** (récupérer le dernier blob → rouvrir avec le mot de
passe en mémoire) ferait de l'extension un client à part entière, et c'est le
prérequis pour l'édition plus tard. C'est l'item à plus forte valeur de cette
liste.

## 2. Trade-offs sécurité à revoir

- **« Mémoriser » stocke le mot de passe maître en clair** dans
  `storage.local` (`popup.ts` → `RememberedVault.password`). C'est opt-in et
  documenté, mais c'est le seul endroit où l'invariant « le mot de passe maître
  n'est jamais persisté » casse. Options : avertissement plus marqué, ou
  réorganisation autour de la synchro (il ne resterait alors que les
  identifiants serveur + un pull).
- **Pas de purge du presse-papiers** après copie d'identifiant/mot de passe
  depuis le popup — standard dans les gestionnaires (purger après ~20 s).
- **Auto-lock codé en dur à 5 min** (`LOCK_MS` dans `background.ts`) — le
  rendre configurable (1/5/15/30).

## 3. Parité fonctionnelle avec l'app

- **Tableau de bord TOTP dans le popup** : lister les codes courants (avec
  compte à rebours) de **toutes** les entrées portant un secret. Aujourd'hui
  le code n'apparaît qu'en page, quand le site a un champ de code. `totp.ts`
  existe déjà — peu coûteux, forte valeur au quotidien.
- **Générateur de mots de passe** : `core` en a un, l'extension non. Proposer
  « générer + remplir » dans les champs `new-password` — le complément naturel
  du refus (correct) d'y verser un mot de passe existant.
- **Dernière entrée utilisée par site** : `lastUsed` est une entrée unique
  globale et `pickAutofill` prend `matched[0]`. Avec plusieurs comptes sur un
  même site, le remplissage auto choisit toujours le premier. Stocker
  URL → identifiant et préférer le plus récent pour ce site.
- **Type d'entrée + favori dans le panneau** : l'écran de détail de l'app
  affiche maintenant le type ; le panneau en page pourrait afficher la même
  icône/étoile par entrée (parité visuelle peu coûteuse).

## 4. UX

- **Position du badge** : coin inférieur droit fixe — entre en collision avec
  les bannières de cookies et les widgets de chat. Le rendre déplaçable, ou
  ajouter un réglage de position.
- **Glisser-déposer du `.mpvault`** dans la fenêtre de déverrouillage
  (aujourd'hui uniquement un sélecteur de fichier).
- **Chemin de groupe en deuxième ligne** dans la liste du popup (la recherche
  le matche déjà, il n'est juste pas affiché).

## 5. Ingénierie

- **E2E dans un vrai navigateur** : `content_dom.test.ts` exécute le vrai
  bundle dans **linkedom, qui n'a pas de layout** — la logique honeypot/
  visibilité (`isRendered`, `checkVisibility`, `getClientRects`) n'est donc
  jamais exercée avec un rendu réel. Une suite Playwright (Chromium réel,
  `dist/` chargé, pages de test avec honeypot + SPA + formulaire en shadow
  DOM) garantirait la proposition de valeur centrale.
- **`content.ts` fait ~1 300 lignes** : la logique pure est bien extraite
  (`autofill.ts`, `search.ts`, `totp.ts`, `url_match.ts`), mais les helpers de
  détection DOM (`findLoginForm`, `findOtpField`, `isPasswordLike`…) pourraient
  rejoindre un module dédié, testable directement.
- **Coquilles doc** : le README dit que le TOTP supporte « 6–8 chiffres,
  période 30–60 s » alors que `totp.ts` accepte 4–10 chiffres et 1–3600 s.

## 6. Gros tickets (planifiés ou bloqués)

- **Passkeys phase 2** (voir `plan/2026-12-01_passkeys.md`) : réellement dur —
  aucun navigateur n'expose l'interception WebAuthn aux extensions, donc
  *utiliser* une passkey stockée depuis l'extension nécessite une étude de
  faisabilité avant tout travail.
- **Édition d'entrées** dans l'extension : bloquée tant que la synchro n'existe
  pas (réécrire signifie soit un téléchargement de fichier, soit un push
  serveur).
- **Safari** : modèle d'extensions différent, ce serait un build à part —
  probablement hors périmètre.

## Ordre suggéré

Si on en choisit : **tableau de bord TOTP → générateur → dernière entrée par
site → synchro (pull) → purge presse-papiers / réglage de lock → E2E
Playwright**.

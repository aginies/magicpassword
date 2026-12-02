# Phase 5a — Extension navigateur Chrome + Firefox (MVP)

> Objectif : extension MV3 (TypeScript) qui lit le coffre MagicPassword
> (enveloppe PQC + KDBX4) et remplit les formulaires de connexion.
> Une seule codebase, couche d'adaptation `chrome.*` / `browser.*`.
>
> **Statut : MVP terminé** (jalons 1→6 faits et vérifiés). Ce qui reste relève
> de la publication en store — voir « Reste à faire » en fin de page. Le fork
> `core/kdbx/` (Dart) sert de source de vérité pour le format.

## Contrainte clé
L'extension **ne peut pas importer de package Dart**. Elle réimplémente le
nécessaire en TypeScript : WebCrypto + libs JS PQC. Le format de fichier doit
rester **bit-à-bit compatible** avec le cœur Dart (test d'interop obligatoire,
sur une fixture générée en Dart : `test/fixtures/fixture.mpvault`).

## Stack crypto JS (réelle, dans `extension/package.json`)
| Primitive | Lib | Note |
|---|---|---|
| ML-KEM-768 (keygen seed + decaps) | `@noble/post-quantum` (ml-kem) | FIPS 203, ACVP-testé |
| X25519 (paire + DH) | `@stablelib/x25519` | WebCrypto ne couvre pas X25519 partout |
| Argon2d (KDF externe) | `argon2-browser` | **WASM** (`argon2.wasm`), pas de pur JS : ~10× plus rapide ; glue UMD Node stubbée par un plugin esbuild |
| AES-256-CBC (coffre KDBX4) | `@noble/ciphers` (aes) | IV en clair dans le header KDBX |
| ChaCha20 / Salsa20 (inner stream + ProtectedString) | `@noble/ciphers` | variante lue dans le header KDBX |
| AES-256-GCM (enveloppe) | WebCrypto `crypto.subtle` | natif |
| SHA-256 / SHA-512 / HMAC / HKDF | WebCrypto `crypto.subtle` | natif |
| gzip (bloc compressé KDBX4) | `DecompressionStream` natif | aucun fallback nécessaire (SW + content script) |
| XML (KDBX `<KeePassFile>`) | `DOMParser` natif, `@xmldom/xmldom` en Node | le service worker n'a pas de DOM |
| API navigateur multi-navigateurs | `webextension-polyfill` | `browser.*` promisifié |

## Correspondance avec le cœur Dart (interop)
- KDF : `SHA-256(SHA-256(UTF-8(pwd)))` → Argon2d(salt=outerSalt, mem, it, par, ver) → 32 o
- KEM : `seed64 = HKDF(argon, salt=32×0, info="mpq1-kem-seed", 64)` ;
  `(ek,dk) = ML-KEM-768.KeyGen(seed64)` ;
  `xsk = HKDF(argon, salt=32×0, info="mpq1-x25519", 32)` ; `xpk = X25519(xsk)`
- Décaps : `k1 = ML-KEM.Decaps(dk, ctKem)` ; `k2 = X25519(xsk, epk)` ;
  `ss = HKDF(k1||k2, salt=epk, info="magicpassword-hybrid-kem-v1", 32)`
- GCM : `inner = AES-256-GCM(ss, nonce, ct, aad)`
- KDBX4 interne : clé KDF en cache (pas de 2ᵉ KDF)

## Jalon 1 — Squelette + build
- [x] `extension/manifest.json` (MV3, double `background.scripts` + `service_worker`)
- [x] `extension/package.json`, `tsconfig.json`, `esbuild.config.mjs`
- [x] `popup.html` + `src/popup.ts`, `src/background.ts`, `src/content.ts`
- [x] script de build (esbuild, IIFE, sourcemaps en dev, minifié en prod)

## Jalon 2 — Couche crypto (le plus risqué)
- [x] `src/crypto/envelope.ts` — parse du conteneur `.mpvault` (MP21)
- [x] `src/crypto/kdf.ts` — Argon2d (WASM) + HKDF
- [x] `src/crypto/hybrid_kem.ts` — ML-KEM-768 + X25519
- [x] `src/crypto/aes_gcm.ts` — wrapper WebCrypto
- [x] `src/crypto/vault_open.ts` — orchestration
- [x] **Test d'interop** : ouvrir un coffre généré par Dart (`test/interop.test.ts`)

## Jalon 3 — Parseur KDBX4
- [x] header binaire (signatures, champs variantes, `AesKdf`/`Argon2d`)
- [x] `src/kdbx/parser.ts` — décompression gzip + HMAC-SHA-256 + déchiffrement AES-CBC + XML
- [x] déchiffrement des ProtectedString (Salsa20/ChaCha20 sur le key Hash)
- [x] **Test d'interop** : lire les entrées d'un coffre Dart (titre/utilisateur/URL/mdp/groupes/tags)

## Jalon 4 — Modèle vault + UI popup
- [x] entrées typées (`src/kdbx/parser.ts` → `KdbxEntry`)
- [x] popup : fichier + mot de passe, liste, recherche, copie utilisateur/mdp
- [x] background : OPEN_VAULT / GET_STATE / GET_ENTRIES / LOCK, `storage.session`, auto-lock 5 min

## Jalon 5 — Autofill
- [x] `src/content.ts` — détection des formulaires (champ mot de passe + champ utilisateur le plus proche)
- [x] matching par domaine/URL (`src/url_match.ts`, testé)
- [x] injection username/password via le setter natif (compatible React/Vue/Angular)
- [x] badge flottant + panneau en Shadow DOM, ré-observation du DOM (SPA, MutationObserver throttlé 150 ms)

## Jalon 6 — Adaptation layer + Firefox
- [x] `src/browser.ts` — `webextension-polyfill` (natif dans Firefox, enveloppe `chrome.*` ailleurs)
- [x] `browser_specific_settings.gecko` : id, `strict_min_version: 142.0`, `data_collection_permissions: { required: ["none"] }`
- [x] paquet `.xpi` via `web-ext build` (warning `BACKGROUND_SERVICE_WORKER_IGNORED` attendu et documenté : clé Chrome ignorée par Firefox)

## Qualité / distribution
- [x] icônes 16/32/48/128 (`icons/icon.svg` → `npm run icons`), `icons` + `action.default_icon` du manifeste
- [x] i18n UI : `_locales/fr` (défaut), `en`, `de` ; `__MSG_…__` dans le manifeste, `data-i18n*` dans le popup, `t()` dans le TS ; `test/i18n.test.ts` (parité des clés)
- [x] `npm run typecheck` (0 erreur), `npm test` (url_match + i18n + interop), `npm run lint:firefox` (0 erreur, 1 warning assumé)
- [x] paquets `dist-artifacts/magicpassword-<ver>-{chrome.zip,firefox.xpi}`

## Reste à faire (hors MVP, publication)
- [ ] Comptes développeur Chrome Web Store / AMO, captures d'écran, fiche store
- [ ] Politique de confidentialité publiée (URL publique exigée par le CWS)
- [ ] Justification des permissions à la soumission (`host_permissions` + `scripting`)
- [ ] Test automatisé du content script (DOM simulé : `vitest` + `happy-dom`)
- [ ] TOTP, capture « nouveau mot de passe », menu contextuel, raccourci clavier
- [ ] Signature/versionnage des `.xpi` (AMO signe à la soumission ; auto-signé en local impossible sur Firefox stable)

## Vérification
- Test d'interop Dart→JS (ouvrir un coffre Dart dans JS) : **obligatoire** — fait
- Build esbuild propre, `tsc --noEmit` sans erreur — fait
- Remplissage manuel sur un site de test : **à faire** (pas encore exécuté dans un
  navigateur ; le content script n'a pas de test automatisé — voir « Reste à faire »)

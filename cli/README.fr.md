# mpvault — CLI MagicPassword

[English](README.md) · **Français**

CLI en **Dart** pur (zéro Flutter) au-dessus de `magicpassword_core` : liste
les entrées du coffre, affiche un mot de passe ou le code TOTP courant.

```bash
cd cli
dart pub get
dart compile exe bin/mpvault.dart -o mpvault   # binaire autonome
```

## Utilisation

```
mpvault list [requête]        # liste numérotée : titre · identifiant · URL
mpvault get <requête>         # mot de passe en clair sur stdout
mpvault apikey <requête>      # clé API de l'entrée sur stdout (alias : key)
mpvault code <requête>        # code TOTP courant (erreur si pas de 2FA)
mpvault show <requête>        # détails de l'entrée (mot de passe/2FA masqués ;
                              #   notes affichées telles quelles)
mpvault shell                 # mode interactif (voir plus bas)
mpvault completion <shell>    # affiche un script d'auto-complétion (bash, zsh, fish)
mpvault about                 # licence et mentions de copyright

Options :
-v, --vault <chemin>          # fichier du coffre (par défaut : MAGICPASSWORD_VAULT,
                              #   puis l'emplacement de la plateforme — voir plus bas)
-h, --help
```

### Où le coffre est-il cherché ?

Dans cet ordre — le premier trouvé gagne :

1. `--vault <chemin>` (un `~` initial est étendu avec `$HOME`) ;
2. `MAGICPASSWORD_VAULT` — la même variable que l'app honore, donc un seul
   réglage couvre les deux ;
3. l'emplacement par défaut de la plateforme, ci-dessous.

| Plateforme | Emplacement par défaut |
|---|---|
| Linux | `$XDG_DATA_HOME/magicpassword/`, sinon `~/.local/share/magicpassword/` |
| Windows | `%LOCALAPPDATA%\magicpassword\`, puis `%USERPROFILE%\Documents\`, puis un `Documents\` redirigé par OneDrive |
| macOS | `~/Documents/`, puis `~/Library/Application Support/magicpassword/` |

Tous contiennent `magicpassword.mpvault`. Quand plusieurs existent, le premier
est utilisé et les autres sont **nommés sur stderr** au lieu d'être cachés.

> **Les lignes Windows/macOS sont une approximation, et une approximation
> annoncée.** Sous Windows l'app dépose désormais le coffre dans
> `%LOCALAPPDATA%\magicpassword\` (une CLI en Dart pur lit la même variable :
> son premier candidat correspond donc exactement à l'app). Les entrées
> `Documents` couvrent les coffres restés à l'ancien emplacement : l'app résout
> ce dossier via `path_provider`, qui demande à l'OS le vrai dossier
> *Documents* connu du système, mais une CLI en Dart pur ne peut que
> l'approximer avec `%USERPROFILE%\Documents` — ce qui manque quand Documents
> est redirigé d'une façon que la variable `ONEDRIVE` ne décrit pas. Si
> `mpvault` répond *coffre introuvable* alors que l'app en ouvre manifestement
> un, réglez `MAGICPASSWORD_VAULT` (ou passez `--vault`). Un coffre absent sort
> en **2** et affiche tous les chemins essayés.

Le **mot de passe maître est lu sur l'entrée standard** (jamais en argument de
ligne de commande — il finirait dans l'historique du shell). Sur un terminal,
l'invite « Master password: » s'affiche sur stderr et la saisie est **masquée**
(pas d'écho, comme `sudo` / `gpg` : rien ne s'affiche, pas même des `*` — la
longueur ne fuit pas). Dans le shell, l'avis de licence GPL s'affiche juste
au-dessus, sur le même flux : les deux ne peuvent pas s'entrelacer. Sur un
tube, la ligne est lue telle quelle :

```bash
./mpvault get GitHub                          # invite + saisie masquée
read -rs PW && echo "$PW" | ./mpvault get GitHub   # ou via un tube
```

La requête est d'abord comparée **exactement aux titres**, puis à la recherche
multi-champs du coffre ; une requête ambiguë liste les candidats numérotés
(code de sortie 3).

**Sélection numérotée** : `list` affiche chaque entrée avec un numéro, et
`get` / `apikey` / `code` / `show` acceptent ce numéro — pratique quand les
titres sont longs ou proches :

```
$ ./mpvault list git
1. GitHub   · alice · https://github.com
2. GitLab   · bob   · https://gitlab.com
$ ./mpvault code 2        # TOTP de GitLab
123456
```

Dans le shell interactif, les numéros renvoient à la **dernière liste
affichée** (`list git` puis `code 2` fonctionne donc) ; hors du shell ils
renvoient à la liste complète du coffre (même ordre qu'un `list` nu).

## Mode interactif (`shell`)

Déverrouille le coffre **une seule fois**, puis exécute les commandes jusqu'à
`quit` (ou Ctrl-D) — le coffre est verrouillé à la sortie :

```
$ ./mpvault --vault vault.mpvault         # aucune commande, sur un terminal :
Copyright (C) 2025-2026  Antoine Ginies   #   avis de licence d'abord,
This program comes with ABSOLUTELY NO WARRANTY; for details type 'about'.
...
Master password: ********                 #   puis le coffre est déverrouillé
Vault unlocked — 42 entries. Type help for commands, about for license, quit to exit.
mpvault> list
1. GitHub   · alice · https://github.com
2. GitLab   · bob   · https://gitlab.com
mpvault> get 1
S3cr3t!
mpvault> code 2
123456
mpvault> show GitHub
Title:    GitHub
Username: alice
URL:      https://github.com
Password: set
2FA:      yes
API key:  none
Passkey:  none
mpvault> quit
Vault locked. Bye.
```

Commandes du shell : `list` / `ls` / `find` / `search` [filtre],
`get <requête>`, `apikey <requête>`, `code <requête>`, `show <requête>`
(requête = numéro de la dernière liste, titre exact ou terme de recherche),
`help`, `about`, `quit` / `exit` / `q`. Lancez `./mpvault shell` explicitement,
ou simplement `./mpvault` (ou `./mpvault --vault …`) sur un terminal : le mode
interactif démarre sans commande.

Sur un terminal, **TAB** complète dans le shell : les noms de commandes du
shell, et les titres des entrées déjà présentes dans le coffre (une fois
déverrouillé). S'il y a plusieurs correspondances, TAB insère ce qui est commun
et les affiche ; appuyer sur TAB à nouveau passe à la suivante. L'éditeur de
ligne gère aussi les flèches, Début/Fin, `Ctrl`+`Gauche` /
`Ctrl`+`Droite` mot à mot, `Ctrl`+`U` / `Ctrl`+`K` / `Ctrl`+`W`, et
`Haut` / `Bas` dans l'historique. Les titres ne sont complétés que si le coffre
est déjà déverrouillé : le shell ne demande jamais le mot de passe maître en
pleine ligne.

`show` signale aussi une **passkey**, par relying party uniquement :
`Passkey: yes (example.com)` si l'entrée en porte une complète (identifiant de
credential + clé privée), `Passkey: partial (example.com)` si elle porte des
attributs sans cette paire. La clé privée au format PEM n'est **jamais**
imprimée — ni l'identifiant de credential, ni le user handle. `list` marque la
même distinction avec un suffixe `[passkey]` / `[passkey?]`.

Rappel : une passkey y est *conservée*, pas *utilisée* — MagicPassword n'effectue
aucune cérémonie WebAuthn/FIDO2, il stocke les attributs (convention
`KPEX_PASSKEY_*` de KeePassXC) pour qu'un autre outil puisse les employer.

Sur un terminal, la sortie est légèrement stylée (titres en gras, URLs en
gris, code TOTP en vert, erreurs en rouge) ; le style est désactivé quand
stdout n'est pas un tty ou que `NO_COLOR` est défini. Les mots de passe
affichés par `get` ne sont **jamais** stylés (sûr à copier-coller).

## Auto-complétion (ligne de commande)

Pour un usage *hors* du shell — taper `mpvault <TAB>` dans votre terminal —
`mpvault completion <shell>` affiche un script d'auto-complétion pour **bash**,
**zsh** ou **fish** : commandes, options, et chemins de fichiers pour `--vault`.
Les titres d'entrée n'y sont pas complétés — cela exigerait de déverrouiller
le coffre (mot de passe maître) à chaque TAB. Dans le shell, en revanche, ils
le sont (voir ci-dessus) :

```bash
mpvault completion bash > ~/.local/share/bash-completion/completions/mpvault
mpvault completion zsh  > "${fpath[1]}/_mpvault"   # un répertoire de $fpath
mpvault completion fish > ~/.config/fish/completions/mpvault.fish
```

## Codes de sortie

| code | signification |
|------|---------------|
| 0 | succès |
| 1 | erreur du coffre (mot de passe faux, fichier illisible) |
| 2 | usage (commande/requête manquante, coffre introuvable) |
| 3 | requête ambiguë (candidats sur stderr) |
| 4 | entrée introuvable |
| 5 | secret absent (pas de mot de passe / pas de 2FA) |

## Sécurité

- processus **éphémère** : la clé dérivée est verrouillée (remise à zéro) à la
  sortie, y compris en cas d'erreur ;
- aucun mot de passe n'est écrit sur le disque ni envoyé sur le réseau ;
- `get` affiche le mot de passe sur stdout : redirigez avec soin (pas de tty →
  pas d'historique du shell, mais un tube reste lisible).

## Tests

```bash
dart test
```
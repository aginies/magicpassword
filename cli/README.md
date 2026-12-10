# mpvault — CLI MagicPassword

CLI **Dart pur** (zéro Flutter) au-dessus de `magicpassword_core` : liste les
entrées du coffre, affiche un mot de passe ou le code TOTP courant.

```bash
cd cli
dart pub get
dart compile exe bin/mpvault.dart -o mpvault   # binaire autonome
```

## Usage

```
mpvault list [requête]        # titre · utilisateur · URL (une ligne par entrée)
mpvault get <requête>         # mot de passe en clair sur stdout
mpvault code <requête>        # code TOTP courant (entrée sans 2FA : erreur)
mpvault shell                 # mode interactif (voir ci-dessous)

Options :
-v, --vault <chemin>          # fichier de coffre (défaut : emplacement XDG
                              # de l'app, ~/.local/share/magicpassword/)
-h, --help
```

Le **mot de passe maître est lu sur stdin** (jamais en argument — il resterait
dans l'historique du shell). Sur un terminal, l'invite « Mot de passe : » est
affichée sur stderr et la saisie est **masquée** (pas d'écho, comme `sudo` /
`gpg` : rien ne s'affiche, même des `*` — le nombre de caractères ne fuit
pas). Sur un pipe, la ligne est lue telle quelle :

```bash
./mpvault get GitHub                    # invite + saisie masquée
read -rs PW && echo "$PW" | ./mpvault get GitHub   # ou via un pipe
```

La requête est d'abord comparée **exactement au titre**, puis à la recherche
multi-champs du coffre ; une requête ambiguë liste les candidats (code 3).

## Mode interactif (`shell`)

Déverrouille le coffre **une seule fois**, puis enchaîne les commandes
jusqu'à `quit` (ou Ctrl-D) — le coffre est verrouillé à la sortie :

```
$ ./mpvault --vault coffre.mpvault          # sans commande, sur un terminal :
Mot de passe : ********                      #   le shell démarre directement
Coffre déverrouillé — commandes : list [filtre] · get <titre> · code <titre> · help · quit
mpvault> list
GitHub · alice · https://github.com
mpvault> get GitHub
S3cr3t!
mpvault> code GitHub
123456
mpvault> quit
```

Commandes du shell : `list` / `ls` [filtre], `get <titre>`, `code <titre>`,
`help`, `quit` / `exit` / `q`. Lances `./mpvault shell` explicitement, ou
simplement `./mpvault` (ou `./mpvault --vault …`) sur un terminal : le mode
interactif s'enclenche sans commande.

## Codes de retour

| code | signification |
|------|---------------|
| 0 | succès |
| 1 | erreur du coffre (mot de passe incorrect, fichier illisible) |
| 2 | usage (commande/requête manquante, coffre introuvable) |
| 3 | requête ambiguë (candidats sur stderr) |
| 4 | entrée introuvable |
| 5 | secret absent (pas de mot de passe / pas de 2FA) |

## Sécurité

- process **éphémère** : la clé dérivée est verrouillée (mise à zéro) à la
  sortie, même en cas d'erreur ;
- aucun mot de passe jamais écrit sur disque ni envoyé sur le réseau ;
- `get` imprime le mot de passe sur stdout : à rediriger avec discernement
  (pas de tty → pas d'historique shell, mais un pipe reste lisible).

## Tests

```bash
dart test
```
# mpvault — MagicPassword CLI

**English** · [Français](README.fr.md)

Pure **Dart** CLI (zero Flutter) on top of `magicpassword_core`: lists vault
entries, prints a password or the current TOTP code.

```bash
cd cli
dart pub get
dart compile exe bin/mpvault.dart -o mpvault   # standalone binary
```

## Usage

```
mpvault list [query]          # numbered list: title · username · URL
mpvault get <query>           # plaintext password on stdout
mpvault apikey <query>        # entry's API key on stdout (alias: key)
mpvault code <query>          # current TOTP code (error if no 2FA)
mpvault show <query>          # entry details (password/2FA masked; notes shown verbatim)
mpvault shell                 # interactive mode (see below)
mpvault completion <shell>    # print a completion script (bash, zsh, fish)
mpvault about                 # license and copyright details

Options:
-v, --vault <path>            # vault file (default: MAGICPASSWORD_VAULT,
                              # then the platform default — see below)
-h, --help
```

### Where the vault is looked up

In this order — the first hit wins:

1. `--vault <path>` (a leading `~` is expanded with `$HOME`);
2. `MAGICPASSWORD_VAULT` — the same variable the app honours, so one setting
   covers both;
3. the platform default, below.

| Platform | Default location |
|---|---|
| Linux | `$XDG_DATA_HOME/magicpassword/`, else `~/.local/share/magicpassword/` |
| Windows | `%LOCALAPPDATA%\magicpassword\`, then `%USERPROFILE%\Documents\`, then a OneDrive-redirected `Documents\` |
| macOS | `~/Documents/`, then `~/Library/Application Support/magicpassword/` |

All of them hold `magicpassword.mpvault`. When several exist, the first is used
and the others are named on stderr rather than hidden.

> **Windows/macOS are a guess, and a disclosed one.** On Windows the app now
> puts the vault in `%LOCALAPPDATA%\magicpassword\` (a pure-Dart CLI reads the
> same variable, so its first candidate matches the app exactly). The
> `Documents` entries cover vaults left at the older location: the app resolves
> that folder through `path_provider`, which on Windows asks the OS for the
> real *Documents* known folder, but a pure-Dart CLI can only approximate with
> `%USERPROFILE%\Documents` — which misses when Documents is redirected in a
> way the `ONEDRIVE` variable does not describe. If `mpvault` reports *vault
> not found* while the app clearly opens one, set `MAGICPASSWORD_VAULT` (or
> pass `--vault`). A missing vault exits **2** and prints every path it tried.

The **master password is read from stdin** (never as an argument — it would
end up in the shell history). On a terminal, the "Master password:" prompt is
shown on stderr and the input is **masked** (no echo, like `sudo` / `gpg`:
nothing is displayed, not even `*` — the length does not leak). In the shell
the GPL notice is printed just above it, on the same stream so the two cannot
interleave. On a pipe, the line is read as-is:

```bash
./mpvault get GitHub                          # prompt + masked input
read -rs PW && echo "$PW" | ./mpvault get GitHub   # or via a pipe
```

The query is first matched **exactly against titles**, then against the
vault's multi-field search; an ambiguous query lists the numbered
candidates (exit code 3).

**Numbered selection**: `list` prints each entry with a number, and
`get` / `apikey` / `code` / `show` accept that number — handy when titles are long or
similar:

```
$ ./mpvault list git
1. GitHub   · alice · https://github.com
2. GitLab   · bob   · https://gitlab.com
$ ./mpvault code 2        # TOTP of GitLab
123456
```

In the interactive shell, numbers refer to the **last displayed list** (so
`list git` then `code 2` works); outside the shell they refer to the full
vault listing (same order as plain `list`).

## Interactive mode (`shell`)

Unlocks the vault **once**, then runs commands until `quit` (or Ctrl-D) —
the vault is locked on exit:

```
$ ./mpvault --vault vault.mpvault         # no command, on a terminal:
Copyright (C) 2025-2026  Antoine Ginies   #   license notice first,
This program comes with ABSOLUTELY NO WARRANTY; for details type 'about'.
...
Master password: ********                 #   then the vault is unlocked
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

Shell commands: `list` / `ls` / `find` / `search` [filter], `get <query>`,
`apikey <query>`, `code <query>`, `show <query>` (query = number from the last list, exact
title, or search term), `help`, `about`, `quit` / `exit` / `q`. Run
`./mpvault shell` explicitly, or just `./mpvault` (or `./mpvault --vault …`)
on a terminal: interactive mode kicks in without a command.

On a terminal, **TAB** completes in the shell: shell command names, and the
titles of entries already in the vault (once unlocked). With several matches,
TAB fills in what they all share and lists them; pressing TAB again cycles to
the next one. The line editor also handles arrow keys, Home/End,
word-wise `Ctrl`+`Left`/`Ctrl`+`Right`, `Ctrl`+`U`/`Ctrl`+`K`/`Ctrl`+`W`, and
`Up`/`Down` through history. Entry titles are only completed when the vault is
already unlocked — the shell never prompts for the master password mid-line.

## Shell completion (command line)

For use *outside* the shell — typing `mpvault <TAB>` in your own terminal —
`mpvault completion <shell>` prints a completion script for **bash**, **zsh**

`show` also reports a **passkey**, by relying party only:
`Passkey: yes (example.com)` when the entry carries a complete one (credential
ID + private key), `Passkey: partial (example.com)` when it carries some
attributes but not that pair. The private key PEM is **never** printed — nor is
the credential ID or the user handle. `list` marks the same distinction with a
`[passkey]` / `[passkey?]` suffix.

Note that a passkey here is *stored*, not *used*: MagicPassword performs no
WebAuthn/FIDO2 ceremony, it keeps the attributes (KeePassXC's `KPEX_PASSKEY_*`
convention) so another tool can use them.

On a terminal, output is lightly styled (bold titles, dim URLs, green TOTP
code, red errors); styling is disabled when stdout is not a tty or when
`NO_COLOR` is set. Passwords printed by `get` are **never** styled (safe to
copy-paste).

## Shell completion

`mpvault completion <shell>` prints a completion script for **bash**, **zsh**
or **fish**: commands, options, and file paths for `--vault`. Entry titles are
not completed there — that would require unlocking the vault (master password)
on every TAB press. Inside the shell they *are* completed (see above):

```bash
mpvault completion bash > ~/.local/share/bash-completion/completions/mpvault
mpvault completion zsh  > "${fpath[1]}/_mpvault"   # a directory in $fpath
mpvault completion fish > ~/.config/fish/completions/mpvault.fish
```

## Exit codes

| code | meaning |
|------|---------|
| 0 | success |
| 1 | vault error (wrong password, unreadable file) |
| 2 | usage (missing command/query, vault not found) |
| 3 | ambiguous query (candidates on stderr) |
| 4 | entry not found |
| 5 | secret absent (no password / no 2FA) |

## Security

- **ephemeral** process: the derived key is locked (zeroed) on exit, even on
  error;
- no password is ever written to disk or sent over the network;
- `get` prints the password on stdout: redirect with care (no tty → no shell
  history, but a pipe remains readable).

## Tests

```bash
dart test
```
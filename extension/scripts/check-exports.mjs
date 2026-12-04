#!/usr/bin/env node
// Garde-fou : aucun export mort dans `src/`.
//
// `tsconfig.json` passe en `strict` + `noUnusedLocals` + `noUnusedParameters`,
// mais ces règles ne voient PAS un export mort : exporté = « utilisé », donc
// jamais signalé. C'est exactement l'angle mort qui a laissé traîner
// `aesGcmEncrypt` (`src/crypto/aes_gcm.ts`) : déclarée, exportée, jamais
// appelée par personne — ni son propre fichier, ni un test, ni le build.
//
// Un export est donc considéré **mort** quand :
//   1. aucun autre fichier ne l'importe par son nom (src/, test/, scripts/,
//      esbuild.config.mjs — résolution des spécificateurs relatifs, `.js` →
//      `.ts`, imports par défaut, de namespace, dynamiques et réexports), **et**
//   2. il n'est référencé nulle part dans son propre fichier au-delà de sa
//      déclaration.
//
// Le point 2 est volontaire : un `interface` de protocole exporté pour la
// lisibilité mais consommé par l'union du même fichier (`OpenVaultMsg` dans
// `RequestMsg`) n'est pas du code mort — il est seulement trop exporté, ce
// que `noUnusedLocals` couvre déjà. Seul le cas « personne ne l'atteint »
// bloque.
//
// Échappement : `// check-exports:allow` sur la ligne de l'export ou juste
// au-dessus, pour un export volontairement non consommé (parité avec le cœur
// Dart, API réservée, etc.).
//
// Usage : node scripts/check-exports.mjs [--verbose]

import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import ts from 'typescript';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const VERBOSE = process.argv.includes('--verbose');

/**
 * Liste récursive des fichiers d'un répertoire.
 *
 * @param {string} dir Répertoire à parcourir.
 * @param {string[]} [exts] Extensions retenues (toutes sinon).
 * @returns {string[]} Chemins absolus, triés.
 */
function walk(dir, exts) {
  if (!existsSync(dir)) return [];
  const out = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) out.push(...walk(full, exts));
    else if (!exts || exts.some((ext) => entry.name.endsWith(ext))) out.push(full);
  }
  return out.sort();
}

const CODE = ['.ts', '.mts', '.mjs'];
const srcFiles = walk(join(ROOT, 'src'));
const srcSet = new Set(srcFiles);

// Les exports vivent dans `src/` ; les consommateurs peuvent être partout
// ailleurs dans le paquet (tests, scripts de build, config esbuild).
const consumerFiles = [...srcFiles, ...walk(join(ROOT, 'test')), ...walk(join(ROOT, 'scripts'))];
for (const extra of ['esbuild.config.mjs']) {
  if (existsSync(join(ROOT, extra))) consumerFiles.push(join(ROOT, extra));
}

/**
 * Résout un spécificateur d'import vers un fichier du dépôt.
 *
 * Les modules du projet sont importés avec l'extension `.js` (TypeScript en
 * ESM émet `.js` pour les `.ts`) ; on retombe sur `.ts`/`.mts`/`index.ts`. Les
 * paquets npm renvoient `null`.
 *
 * @param {string} spec Spécificateur (`./x.js`, `../y.js`, `@noble/hashes`).
 * @param {string} fromFile Fichier qui importe.
 * @returns {string|null} Chemin absolu, ou `null` si ce n'est pas un module du projet.
 */
function resolveSpec(spec, fromFile) {
  if (!spec.startsWith('.')) return null;
  const base = resolve(dirname(fromFile), spec);
  const stem = base.replace(/\.(js|mjs)$/, '');
  for (const candidate of [base, `${stem}.ts`, `${stem}.mts`, join(stem, 'index.ts')]) {
    if (existsSync(candidate) && statSync(candidate).isFile()) return candidate;
  }
  return null;
}

/**
 * Parse un fichier : ses exports, ce qu'il importe, et les identifiants qu'il
 * référence réellement.
 *
 * @param {string} file Chemin du fichier.
 * @returns {{exports: Map<string, boolean>, hasDefault: boolean,
 *            imports: Array<{spec: string, clause: string}>, bare: string[],
 *            refs: Set<string>}}
 *   `exports` mappe le nom exporté → « marqueur d'allow présent » ; `refs`
 *   liste les identifiants référencés hors déclaration, hors clause d'import
 *   et hors nom de propriété.
 */
function analyze(file) {
  const text = readFileSync(file, 'utf8');
  const sf = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);
  const lines = text.split('\n');

  /** Vrai si un `// check-exports:allow` figure sur la ligne ou la précédente. */
  const allowNear = (node) => {
    const line = sf.getLineAndCharacterOfPosition(node.getStart(sf)).line;
    return /check-exports:allow/.test(lines[line] ?? '') || /check-exports:allow/.test(lines[line - 1] ?? '');
  };

  const exports = new Map();
  const imports = [];
  const bare = [];
  const refs = new Set();
  let hasDefault = false;

  /** Positions à ignorer : noms de déclarations et clauses d'import/export. */
  const skip = new Set();

  const markDeclName = (name) => {
    if (name) skip.add(name.getStart(sf));
  };

  for (const stmt of sf.statements) {
    if (
      ts.isVariableStatement(stmt) ||
      ts.isFunctionDeclaration(stmt) ||
      ts.isClassDeclaration(stmt) ||
      ts.isInterfaceDeclaration(stmt) ||
      ts.isTypeAliasDeclaration(stmt) ||
      ts.isEnumDeclaration(stmt)
    ) {
      const exported = stmt.modifiers?.some((m) => m.kind === ts.SyntaxKind.ExportKeyword);
      if (ts.isVariableStatement(stmt)) {
        for (const decl of stmt.declarationList.declarations) markDeclName(decl.name);
        if (exported) {
          for (const decl of stmt.declarationList.declarations) {
            if (ts.isIdentifier(decl.name)) exports.set(decl.name.text, allowNear(stmt));
          }
        }
      } else {
        markDeclName(stmt.name);
        if (exported && stmt.name) exports.set(stmt.name.text, allowNear(stmt));
      }
      continue;
    }

    if (ts.isExportAssignment(stmt)) {
      hasDefault = true;
      continue;
    }

    if (!ts.isExportDeclaration(stmt)) continue;

    const spec = stmt.moduleSpecifier?.text;
    for (const el of stmt.exportClause?.elements ?? []) {
      skip.add(el.getStart(sf));
      // `export { a as b } from './x.js'` : consommation de `a` dans le cible.
      if (spec && el.propertyName) {
        imports.push({ spec, clause: `{ ${el.propertyName.getText(sf)} }` });
      } else if (!spec && ts.isIdentifier(el.name)) {
        exports.set(el.propertyName?.getText(sf) ?? el.name.text, allowNear(stmt));
      }
    }
    if (spec && !(stmt.exportClause?.elements ?? []).length) {
      // `export * from './x.js'`.
      imports.push({ spec, clause: '*' });
    }
  }

  const visit = (node) => {
    if (ts.isImportDeclaration(node)) {
      const spec = node.moduleSpecifier?.text;
      const clause = node.importClause;
      if (clause?.name) skip.add(clause.name.getStart(sf));
      for (const el of clause?.namedBindings?.elements ?? []) skip.add(el.name.getStart(sf));
      if (spec && clause) {
        const parts = [];
        if (clause.name) parts.push('default');
        if (clause.namedBindings) {
          parts.push(
            ts.isNamespaceImport(clause.namedBindings)
              ? '*'
              : `{ ${clause.namedBindings.elements.map((e) => e.name.text).join(', ')} }`,
          );
        }
        imports.push({ spec, clause: parts.join(', ') || '*' });
      } else if (spec) {
        bare.push(spec);
      }
    }

    // Import dynamique : `import('./x.js')` — consommation globale.
    if (
      ts.isCallExpression(node) &&
      node.expression.kind === ts.SyntaxKind.ImportKeyword &&
      ts.isStringLiteral(node.arguments[0] ?? {})
    ) {
      imports.push({ spec: node.arguments[0].text, clause: '*' });
    }

    if (ts.isIdentifier(node) && !skip.has(node.getStart(sf))) refs.add(node.text);

    ts.forEachChild(node, visit);
  };
  visit(sf);

  return { exports, hasDefault, imports, bare, refs };
}

const parsed = new Map(consumerFiles.map((file) => [file, analyze(file)]));

// ── Carte de consommation : fichier → ce que les autres y importent ────────
const consumed = new Map();
const touch = (file) => {
  if (!consumed.has(file)) consumed.set(file, { default: false, named: new Set(), all: false });
  return consumed.get(file);
};

const record = (file, clause) => {
  const entry = touch(file);
  const text = clause.trim();
  if (text === '*') {
    entry.all = true;
    return;
  }
  for (const group of text.match(/\{[^}]*\}/g) ?? []) {
    for (const name of group.slice(1, -1).split(',')) {
      const clean = name.trim().replace(/^type\s+/, '');
      if (clean) entry.named.add(clean);
    }
  }
  for (const part of text.replace(/\{[^}]*\}/g, ' ').split(',')) {
    const trimmed = part.trim();
    if (trimmed === 'default') entry.default = true;
    else if (trimmed === '*') entry.all = true;
  }
};

for (const file of consumerFiles) {
  const { imports, bare } = parsed.get(file);
  for (const spec of bare) {
    const target = resolveSpec(spec, file);
    if (target && srcSet.has(target)) touch(target).all = true;
  }
  for (const { spec, clause } of imports) {
    const target = resolveSpec(spec, file);
    if (target && srcSet.has(target)) record(target, clause);
  }
}

// ── Rapport ────────────────────────────────────────────────────────────────
const dead = [];
for (const file of srcFiles) {
  const rel = file.slice(ROOT.length + 1);
  const { exports, hasDefault, refs } = parsed.get(file);
  const entry = consumed.get(file) ?? { default: false, named: new Set(), all: false };

  if (hasDefault && !entry.default && !entry.all && !refs.has('default')) {
    dead.push({ rel, name: 'default' });
  }
  for (const [name, allowed] of exports) {
    if (allowed || entry.all || entry.named.has(name) || refs.has(name)) continue;
    dead.push({ rel, name });
  }
}

if (VERBOSE) {
  for (const file of srcFiles) {
    const { exports, hasDefault } = parsed.get(file);
    const names = [...exports.keys()];
    if (hasDefault) names.push('default');
    if (names.length) console.log(`${file.slice(ROOT.length + 1)}: ${names.join(', ')}`);
  }
}

if (dead.length) {
  console.error(
    `\n✗ ${dead.length} export(s) mort(s) dans src/ — importé par personne et ` +
      `référencé nulle part ailleurs :\n` +
      dead.map((d) => `    ${d.rel}  →  ${d.name}`).join('\n') +
      '\n\n  Supprimer l\'export (et le mot-clé `export`) — c\'est du code mort.\n' +
      '  Export volontairement public : annoter la ligne d\'un `// check-exports:allow`.\n',
  );
  process.exit(1);
}

console.log(`✓ aucun export mort dans src/ (${srcFiles.length} fichiers analysés)`);
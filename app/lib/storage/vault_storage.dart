export 'vault_storage_base.dart';

import 'vault_storage_base.dart';
// Choisi à la compilation : web (`localStorage`) ou IO (`dart:io`).
import 'vault_storage_io.dart'
    if (dart.library.js_interop) 'vault_storage_web.dart' as impl;

/// Implémentation de stockage du coffre pour la plateforme courante.
final VaultStorage vaultStorage = impl.createVaultStorage();

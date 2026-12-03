export 'vault_storage_base.dart';

import 'vault_storage_base.dart';
import 'vault_storage_io.dart' as impl;

/// Implémentation de stockage du coffre : un fichier sur disque.
final VaultStorage vaultStorage = impl.createVaultStorage();

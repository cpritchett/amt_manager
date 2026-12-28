import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/storage_service.dart';

/// Provider for the storage service singleton
final storageProvider = Provider<StorageService>((ref) => StorageService());

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/ingestion.dart';
import 'session_controller.dart';

class UtilitiesState {
  final DuplicateScanResult? scanResult;
  final bool isScanning;
  final bool isMerging;
  final String? errorMessage;
  final String? lastNotice;

  const UtilitiesState({
    this.scanResult,
    this.isScanning = false,
    this.isMerging = false,
    this.errorMessage,
    this.lastNotice,
  });

  UtilitiesState copyWith({
    DuplicateScanResult? scanResult,
    bool? isScanning,
    bool? isMerging,
    String? errorMessage,
    bool clearError = false,
    String? lastNotice,
    bool clearNotice = false,
  }) {
    return UtilitiesState(
      scanResult: scanResult ?? this.scanResult,
      isScanning: isScanning ?? this.isScanning,
      isMerging: isMerging ?? this.isMerging,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      lastNotice: clearNotice ? null : (lastNotice ?? this.lastNotice),
    );
  }
}

class UtilitiesController extends Notifier<UtilitiesState> {
  @override
  UtilitiesState build() {
    ref.watch(activeScopeKeyProvider);
    return const UtilitiesState();
  }

  Future<void> scanDuplicates() async {
    if (!ref.mounted) return;
    state = state.copyWith(isScanning: true, clearError: true, clearNotice: true);
    try {
      final result = await ref.read(activityApiProvider).findDuplicates();
      if (!ref.mounted) return;
      state = UtilitiesState(scanResult: result, isScanning: false);
    } catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(isScanning: false, errorMessage: e.toString());
    }
  }

  Future<void> mergeGroup({
    required String primaryBookId,
    required List<String> duplicateBookIds,
    required MergeOptions options,
  }) async {
    if (!ref.mounted) return;
    state = state.copyWith(isMerging: true, clearError: true, clearNotice: true);
    try {
      await ref.read(activityApiProvider).mergeBooks(
            primaryBookId: primaryBookId,
            duplicateBookIds: duplicateBookIds,
            options: options,
          );
      if (!ref.mounted) return;
      state = state.copyWith(
        isMerging: false,
        lastNotice: 'Merged ${duplicateBookIds.length} duplicate book(s).',
      );
      await scanDuplicates();
    } catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(isMerging: false, errorMessage: e.toString());
    }
  }
}

final utilitiesControllerProvider =
    NotifierProvider<UtilitiesController, UtilitiesState>(
  UtilitiesController.new,
);

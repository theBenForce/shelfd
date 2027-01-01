enum AudioPlaybackStatus {
  idle,
  loading,
  ready,
  playing,
  paused,
  completed,
  error,
}

enum AudioPlaybackMode {
  audiobook,
  readalong,
}

enum SleepTimerOption {
  none,
  min5,
  min10,
  min15,
  min30,
  min45,
  min60,
  endOfChapter;

  String get label => switch (this) {
        SleepTimerOption.none => 'Off',
        SleepTimerOption.min5 => '5 minutes',
        SleepTimerOption.min10 => '10 minutes',
        SleepTimerOption.min15 => '15 minutes',
        SleepTimerOption.min30 => '30 minutes',
        SleepTimerOption.min45 => '45 minutes',
        SleepTimerOption.min60 => '60 minutes',
        SleepTimerOption.endOfChapter => 'End of chapter',
      };

  Duration? get duration => switch (this) {
        SleepTimerOption.none || SleepTimerOption.endOfChapter => null,
        SleepTimerOption.min5 => const Duration(minutes: 5),
        SleepTimerOption.min10 => const Duration(minutes: 10),
        SleepTimerOption.min15 => const Duration(minutes: 15),
        SleepTimerOption.min30 => const Duration(minutes: 30),
        SleepTimerOption.min45 => const Duration(minutes: 45),
        SleepTimerOption.min60 => const Duration(minutes: 60),
      };
}

class SleepTimerSpec {
  final SleepTimerOption option;
  final Duration? remaining;
  final double preFadeVolume;

  const SleepTimerSpec({
    this.option = SleepTimerOption.none,
    this.remaining,
    this.preFadeVolume = 1.0,
  });

  bool get isActive => option != SleepTimerOption.none;

  SleepTimerSpec copyWith({
    SleepTimerOption? option,
    Duration? remaining,
    bool clearRemaining = false,
    double? preFadeVolume,
  }) {
    return SleepTimerSpec(
      option: option ?? this.option,
      remaining: clearRemaining ? null : (remaining ?? this.remaining),
      preFadeVolume: preFadeVolume ?? this.preFadeVolume,
    );
  }
}

bool isPlaybackPositionAtEnd(Duration position, Duration duration) {
  if (duration <= Duration.zero) return false;
  if (position >= duration) return true;
  final fivePercentMs = (duration.inMilliseconds * 0.05).round();
  final thresholdMs = fivePercentMs.clamp(250, 2000);
  return position.inMilliseconds >= duration.inMilliseconds - thresholdMs;
}

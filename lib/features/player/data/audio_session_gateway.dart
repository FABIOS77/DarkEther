import 'package:audio_session/audio_session.dart';

/// Abstraction over `audio_session`'s [AudioSession] for configuring music
/// focus, observing audio interruptions (calls, GPS ducking), and reacting to
/// `becomingNoisy` events (Bluetooth / wired headphone disconnect).
abstract interface class AudioSessionGateway {
  /// Configures the underlying audio session with [configuration].
  Future<void> configure(AudioSessionConfiguration configuration);

  /// Requests or abandons audio focus with the OS.
  Future<bool> setActive(bool active);

  /// Stream of OS audio interruption events (pause, duck, unknown).
  Stream<AudioInterruptionEvent> get interruptionEventStream;

  /// Stream firing whenever audio output becomes noisy (headphones/Bluetooth disconnected).
  Stream<void> get becomingNoisyEventStream;
}

/// Production [AudioSessionGateway] wrapping [AudioSession.instance].
class SystemAudioSessionGateway implements AudioSessionGateway {
  SystemAudioSessionGateway._(this._session);

  final AudioSession _session;

  /// Obtains the platform [AudioSession] singleton and configures it for music.
  static Future<SystemAudioSessionGateway> create({
    AudioSessionConfiguration configuration =
        const AudioSessionConfiguration.music(),
  }) async {
    final session = await AudioSession.instance;
    final gateway = SystemAudioSessionGateway._(session);
    await gateway.configure(configuration);
    return gateway;
  }

  @override
  Future<void> configure(AudioSessionConfiguration configuration) =>
      _session.configure(configuration);

  @override
  Future<bool> setActive(bool active) => _session.setActive(active);

  @override
  Stream<AudioInterruptionEvent> get interruptionEventStream =>
      _session.interruptionEventStream;

  @override
  Stream<void> get becomingNoisyEventStream =>
      _session.becomingNoisyEventStream;
}

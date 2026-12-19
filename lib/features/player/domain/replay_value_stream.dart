import 'dart:async';

/// Lightweight, zero-dependency value-replaying broadcast stream controller.
///
/// Replays the latest emitted [value] to every new subscriber (matching
/// `BehaviorSubject` semantics for Riverpod `StreamProvider`s) without pulling
/// in `rxdart` as a direct package dependency.
class ReplayValueSubject<T> {
  ReplayValueSubject(this._value);

  final StreamController<T> _controller = StreamController<T>.broadcast();
  T _value;
  bool _isClosed = false;

  /// Current latest value stored in this subject.
  T get value => _value;

  /// Whether this subject has been closed.
  bool get isClosed => _isClosed;

  /// Broadcast stream that immediately emits the latest [value] on listen and
  /// forwards all subsequent updates until [close] is called.
  Stream<T> get stream {
    return Stream<T>.multi(
      (StreamController<T> multi) {
        if (_isClosed) {
          multi.add(_value);
          multi.close();
          return;
        }

        multi.add(_value);
        final subscription = _controller.stream.listen(
          multi.add,
          onError: multi.addError,
          onDone: multi.close,
        );
        multi.onCancel = subscription.cancel;
      },
      isBroadcast: true,
    );
  }

  /// Updates [value] and notifies all active listeners.
  ///
  /// When [distinct] is `true`, duplicate consecutive values are ignored.
  void add(T next, {bool distinct = false}) {
    if (_isClosed) return;
    if (distinct && _value == next) return;
    _value = next;
    _controller.add(next);
  }

  /// Closes the underlying stream controller. Safe to call multiple times.
  Future<void> close() async {
    if (_isClosed) return;
    _isClosed = true;
    await _controller.close();
  }
}

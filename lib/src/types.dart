import 'dart:typed_data';
import 'package:flutter/widgets.dart';

class ReviewVideoValue {
  const ReviewVideoValue({this.position = Duration.zero, this.duration = Duration.zero,
    this.aspectRatio = 16/9, this.isInitialized = false, this.isPlaying = false,
    this.hasError = false, this.buffering = false, this.frameRate = 0});
  final Duration position, duration;
  final double aspectRatio, frameRate;
  final bool isInitialized, isPlaying, hasError, buffering;
  factory ReviewVideoValue.fromMap(Map<dynamic,dynamic> m) {
    double n(String k) => (m[k] as num?)?.toDouble() ?? 0;
    int ms(String k) => n(k).isFinite ? n(k).round().clamp(0, 2147483647).toInt() : 0;
    final w=n('width'), h=n('height');
    return ReviewVideoValue(position: Duration(milliseconds:ms('position')),
      duration:Duration(milliseconds:ms('duration')),
      aspectRatio:w>0 && h>0 && w.isFinite && h.isFinite ? w/h : 16/9,
      isInitialized:m['ready']==true, isPlaying:m['playing']==true,
      hasError:m['error']==true, buffering:m['buffering']==true, frameRate:n('fps'));
  }
}
class ReviewFrame {
  const ReviewFrame(this.bytes,this.position);
  final Uint8List bytes;
  final Duration position;
}
abstract class ReviewBackend {
  Future<void> open(Uri url);
  Future<ReviewVideoValue> status();
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration target);
  Future<void> speed(double rate);
  Future<ReviewFrame> capture();
  Future<void> step(int direction, int fallbackMs);
  Widget view();
  Future<void> close();
}

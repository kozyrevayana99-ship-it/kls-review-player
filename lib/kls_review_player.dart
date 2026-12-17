import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'src/types.dart';
import 'src/backend_native.dart' if (dart.library.html) 'src/backend_web.dart' as implementation;
export 'src/types.dart' show ReviewVideoValue, ReviewFrame;

// Only the review widget uses this controller. No global player replacement.
class KlsReviewPlayerController extends ValueNotifier<ReviewVideoValue> {
  KlsReviewPlayerController.networkUrl(this.url):super(const ReviewVideoValue());
  final Uri url;
  final ReviewBackend _backend=implementation.makeBackend();
  Timer? _timer;
  bool _closed=false,_polling=false,_command=false,_unusable=false;
  int _epoch=0;
  bool get commandPending=>_command;
  void _validateUrl(){
    if(url.scheme!='https'||url.host!='storage.yandexcloud.net'||url.userInfo.isNotEmpty||url.hasFragment||url.port!=443||!url.hasQuery||!url.path.startsWith('/kls-social-private/technique-reviews/')) throw StateError('invalid_media_url');
  }
  Future<void> initialize() async {
    _validateUrl();
    await _backend.open(url).timeout(const Duration(seconds:8));
    if(_closed)throw StateError('player_closed');
    notifyListeners();
    final end=DateTime.now().add(const Duration(seconds:20));
    while(!_closed && DateTime.now().isBefore(end)){
      await _refresh();
      if(value.hasError) throw StateError('video_error');
      if(value.isInitialized){
        _timer=Timer.periodic(const Duration(milliseconds:200),(_){if(!_command && !_polling && !_closed && !_unusable) unawaited(_poll());});
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds:100));
    }
    throw TimeoutException('video_initialize_timeout');
  }
  Future<void> _refresh() async {
    if(_closed||_unusable)return;
    final epoch=_epoch;
    final v=await _backend.status().timeout(const Duration(seconds:3));
    if(_closed||_unusable||epoch!=_epoch)return;
    final old=value;
    if(old.position!=v.position||old.duration!=v.duration||old.aspectRatio!=v.aspectRatio||
       old.isInitialized!=v.isInitialized||old.isPlaying!=v.isPlaying||old.hasError!=v.hasError||
       old.buffering!=v.buffering||old.frameRate!=v.frameRate) value=v;
  }
  Future<void> _poll() async {_polling=true;try{await _refresh();}catch(_){/* next tick can recover */}finally{_polling=false;}}
  Future<T> _run<T>(Future<T> Function() task,{Duration timeout=const Duration(seconds:10)}) async {
    if(_closed||_unusable||_command)throw StateError('player_busy_or_closed');
    _command=true;_epoch++;
    try {
      final result=await task().timeout(timeout);
      // A completed native mutation/capture stays successful even if a
      // subsequent status request is temporarily unavailable.
      try { await _refresh(); } catch (_) {}
      return result;
    } on TimeoutException {
      // A Dart timeout is not native cancellation. Quarantine this player
      // instance, expose Reload, and never enqueue a second native operation.
      _unusable=true;_timer?.cancel();_epoch++;
      if(!_closed){final old=value;value=ReviewVideoValue(position:old.position,duration:old.duration,aspectRatio:old.aspectRatio,isInitialized:old.isInitialized,hasError:true,frameRate:old.frameRate);}
      rethrow;
    } finally {_command=false;}
  }
  Future<void> play()=>_run(_backend.play);
  Future<void> pause()=>_run(_backend.pause);
  Future<void> seekTo(Duration position)=>_run(()=>_backend.seek(position));
  Future<void> setPlaybackSpeed(double speed)=>_run(()=>_backend.speed(speed));
  Future<void> step(int direction)=>_run(()=>_backend.step(direction,value.frameRate>0?(1000/value.frameRate).round().clamp(4,100).toInt():20));
  Future<ReviewFrame> capture()=>_run(_backend.capture,timeout:const Duration(seconds:5));
  Widget buildVideo()=>_backend.view();
  Future<void> close() async {if(_closed)return;_closed=true;_timer?.cancel();super.dispose();try{await _backend.close().timeout(const Duration(seconds:4));}catch(_){}}
}
class KlsReviewVideo extends StatelessWidget {
  const KlsReviewVideo(this.controller,{super.key});
  final KlsReviewPlayerController controller;
  @override Widget build(BuildContext context)=>controller.buildVideo();
}

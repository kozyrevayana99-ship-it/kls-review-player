import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'types.dart';

ReviewBackend makeBackend() => _NativeBackend();
class _NativeBackend implements ReviewBackend {
  static const _channel = MethodChannel('kls_review_player/control_v1');
  int? _id;
  bool _closed=false;
  Future<T?> _call<T>(String action, [Map<String,Object?> args=const {}]) {
    final id=_id;
    if (_closed || id==null) throw StateError('player_closed');
    return _channel.invokeMethod<T>(action, {'id':id,...args});
  }
  @override Future<void> open(Uri url) async {
    final id=await _channel.invokeMethod<int>('create',{'url':url.toString()});
    if(id==null) throw StateError('player_create_failed');
    if(_closed) { await _channel.invokeMethod<void>('dispose',{'id':id}); throw StateError('player_closed'); }
    _id=id;
  }
  @override Future<ReviewVideoValue> status() async => ReviewVideoValue.fromMap((await _call<Map>('status'))!);
  @override Future<void> play() async {await _call<void>('play');}
  @override Future<void> pause() async {await _call<void>('pause');}
  @override Future<void> seek(Duration target) async {await _call<void>('seek',{'ms':target.inMilliseconds});}
  @override Future<void> speed(double rate) async {await _call<void>('speed',{'rate':rate});}
  @override Future<void> step(int direction,int fallbackMs) async {await _call<void>('step',{'direction':direction,'fallback_ms':fallbackMs});}
  @override Future<ReviewFrame> capture() async {
    final r=(await _call<Map>('capture'))!;
    return ReviewFrame(r['bytes'] as Uint8List,Duration(milliseconds:(r['position'] as num).round()));
  }
  @override Widget view(){
    final id=_id;
    if(id==null || _closed) return const SizedBox.expand();
    const type='kls_review_player/surface_v1';
    if(defaultTargetPlatform==TargetPlatform.iOS) return UiKitView(key:ValueKey(id),viewType:type,creationParams:{'id':id},creationParamsCodec:const StandardMessageCodec());
    if(defaultTargetPlatform==TargetPlatform.android) return AndroidView(key:ValueKey(id),viewType:type,creationParams:{'id':id},creationParamsCodec:const StandardMessageCodec());
    return const SizedBox.expand();
  }
  @override Future<void> close() async {
    if(_closed) return;
    _closed=true;
    final id=_id; _id=null;
    if(id!=null) await _channel.invokeMethod<void>('dispose',{'id':id});
  }
}

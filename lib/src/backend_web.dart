// FlutterFlow's JavaScript web build. No second decoder or source download.
import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/widgets.dart';
import 'types.dart';

ReviewBackend makeBackend()=>_WebBackend();
class _WebBackend implements ReviewBackend {
  final html.VideoElement _video=html.VideoElement();
  bool _closed=false;
  @override Future<void> open(Uri url) async {
    _video.setAttribute('crossorigin','anonymous'); // before src
    _video.setAttribute('playsinline','');
    _video.setAttribute('webkit-playsinline','');
    _video.preload='auto'; _video.controls=false; _video.autoplay=false;
    _video.style..width='100%'..height='100%'..objectFit='contain'..backgroundColor='black'..pointerEvents='none';
    _video.src=url.toString(); _video.load();
  }
  double _finite(num? v)=> v!=null && v.isFinite ? v.toDouble():0;
  @override Future<ReviewVideoValue> status() async => ReviewVideoValue.fromMap({
    'position':_finite(_video.currentTime)*1000, 'duration':_finite(_video.duration)*1000,
    'width':_video.videoWidth,'height':_video.videoHeight,
    'ready':(_video.readyState??0)>=1 && _video.videoWidth>0 && _finite(_video.duration)>0,
    'playing':_video.paused!=true && _video.ended!=true,'error':_video.error!=null,
    'buffering':_video.seeking==true || (_video.readyState??0)<2, 'fps':0});
  @override Future<void> play() async {await _video.play();}
  @override Future<void> pause() async {_video.pause();}
  @override Future<void> speed(double rate) async {_video.playbackRate=rate;}
  Future<void> _waitFrame(Duration limit) async {
    final end=DateTime.now().add(limit);
    while(!_closed && DateTime.now().isBefore(end)){
      if(_video.error!=null) throw StateError('video_error');
      if(_video.seeking!=true && (_video.readyState??0)>=2 && _video.videoWidth>0) return;
      await Future<void>.delayed(const Duration(milliseconds:35));
    }
    throw TimeoutException('video_frame_not_ready');
  }
  @override Future<void> seek(Duration target) async {
    _video.pause();
    final max=math.max(0.0,_finite(_video.duration)-0.001);
    final t=(target.inMicroseconds/1000000).clamp(0.0,max).toDouble();
    if((_video.currentTime-t).abs()>0.0005) _video.currentTime=t;
    await _waitFrame(const Duration(seconds:7));
  }
  @override Future<void> step(int direction,int fallbackMs) async => seek(Duration(milliseconds:(_finite(_video.currentTime)*1000).round()+direction*fallbackMs));
  @override Future<ReviewFrame> capture() async {
    _video.pause(); await _waitFrame(const Duration(seconds:2));
    final w=_video.videoWidth,h=_video.videoHeight;
    final factor=math.min(1.0,1280/math.max(w,h));
    final canvas=html.CanvasElement(width:math.max(1,(w*factor).round()),height:math.max(1,(h*factor).round()));
    try {
      canvas.context2D.drawImageScaled(_video,0,0,canvas.width!,canvas.height!);
      final url=canvas.toDataUrl('image/jpeg',0.85);
      if(!url.startsWith('data:image/jpeg;base64,')) throw StateError('capture_encoding_failed');
      final bytes=base64Decode(url.substring(url.indexOf(',')+1));
      return ReviewFrame(bytes,Duration(milliseconds:(_finite(_video.currentTime)*1000).round()));
    } finally {canvas.width=1;canvas.height=1;}
  }
  @override Widget view()=>HtmlElementView.fromTagName(tagName:'div',onElementCreated:(Object element){
    if(_closed) return;
    final host=element as html.Element;
    host.style..width='100%'..height='100%'..overflow='hidden'..backgroundColor='black'..pointerEvents='none';
    host.append(_video); // same element even when layout changes
  });
  @override Future<void> close() async {if(_closed)return;_closed=true;_video.pause();_video.removeAttribute('src');_video.load();_video.remove();}
}

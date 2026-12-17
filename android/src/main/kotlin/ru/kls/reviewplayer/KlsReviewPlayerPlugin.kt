package ru.kls.reviewplayer

import android.content.Context
import android.graphics.Bitmap
import android.graphics.SurfaceTexture
import android.os.Handler
import android.os.Looper
import android.net.Uri
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import kotlin.math.*

@OptIn(UnstableApi::class)
class KlsReviewPlayerPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private val sessions = mutableMapOf<Int, Session>()
    private var nextId = 0
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "kls_review_player/control_v1")
        channel.setMethodCallHandler(this)
        binding.platformViewRegistry.registerViewFactory("kls_review_player/surface_v1", object:PlatformViewFactory(StandardMessageCodec.INSTANCE) {
            override fun create(ctx:Context, viewId:Int,args:Any?):PlatformView {
                val id=((args as? Map<*,*>)?.get("id") as? Number)?.toInt()
                return SurfaceHost(ctx,id?.let{sessions[it]})
            }
        })
    }
    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null); sessions.values.forEach{it.close()};sessions.clear()
    }
    private fun validUrl(raw:String):Boolean {
        val u=Uri.parse(raw)
        return u.scheme=="https" && u.host=="storage.yandexcloud.net" && u.userInfo==null && u.fragment==null && (u.port==-1||u.port==443) && !u.query.isNullOrEmpty() && u.path?.startsWith("/kls-social-private/technique-reviews/")==true
    }
    override fun onMethodCall(call:MethodCall,result:MethodChannel.Result) {
        try {
            if(call.method=="create") {
                val url=call.argument<String>("url") ?: ""
                if(!validUrl(url)){result.error("invalid_media_url",null,null);return}
                val id=++nextId;sessions[id]=Session(context,url);result.success(id);return
            }
            val id=call.argument<Number>("id")?.toInt() ?: run {result.error("player_missing",null,null);return}
            if(call.method=="dispose") {sessions.remove(id)?.close();result.success(null);return}
            val s=sessions[id] ?: run {result.error("player_missing",null,null);return}
            when(call.method){
                "status"->result.success(s.status())
                "play"->{s.player.play();result.success(null)}
                "pause"->{s.player.pause();result.success(null)}
                "speed"->{val rate=call.argument<Number>("rate")?.toFloat()?:1f;if(rate<.25f||rate>2f){result.error("invalid_speed",null,null);return};s.player.setPlaybackSpeed(rate);result.success(null)}
                "seek"->s.seek(call.argument<Number>("ms")?.toLong()?:0,result)
                "step"->{val direction=if(call.argument<Number>("direction")?.toInt()==-1)-1 else 1;val step=call.argument<Number>("fallback_ms")?.toLong()?.coerceIn(4,100)?:20;s.seek(s.player.currentPosition+direction*step,result)}
                "capture"->s.capture(result)
                else->result.notImplemented()
            }
        }catch(e:Exception){result.error("player_operation_failed",null,null)}
    }
    private class SurfaceHost(ctx:Context,private val session:Session?):PlatformView,TextureView.SurfaceTextureListener {
        private val host=FrameLayout(ctx)
        private val texture=TextureView(ctx)
        private var surface:Surface?=null
        init {host.setBackgroundColor(android.graphics.Color.BLACK);host.addView(texture,FrameLayout.LayoutParams(-1,-1));texture.surfaceTextureListener=this;texture.isClickable=false}
        override fun getView():View=host
        override fun onSurfaceTextureAvailable(st:SurfaceTexture,w:Int,h:Int){val s=Surface(st);surface=s;session?.attach(texture,s)}
        override fun onSurfaceTextureSizeChanged(st:SurfaceTexture,w:Int,h:Int){}
        override fun onSurfaceTextureUpdated(st:SurfaceTexture){session?.presented(texture)}
        override fun onSurfaceTextureDestroyed(st:SurfaceTexture):Boolean{detach();return true}
        private fun detach(){val s=surface?:return;session?.detach(texture,s);s.release();surface=null}
        override fun dispose(){detach();texture.surfaceTextureListener=null;host.removeAllViews()}
    }
    private class Session(ctx:Context,url:String):Player.Listener {
        val player:ExoPlayer=ExoPlayer.Builder(ctx).build()
        private val main=Handler(Looper.getMainLooper())
        private val encoder=Executors.newSingleThreadExecutor()
        private var texture:TextureView?=null
        private var surface:Surface?=null
        private var closed=false
        private var error=false
        private var generation=0L
        private var rendered=false
        private var seekPending:MethodChannel.Result?=null
        private var seekDeadline:Runnable?=null
        // A rendered surface update is required after seeking. Never return an old bitmap intentionally.
        private var seekDiscontinuity=false
        private var firstFrameAfterSeek=false
        private var surfaceUpdatedAfterSeek=false
        private var seekFailed=false
        private var targetMs=0L
        init {player.addListener(this);player.setSeekParameters(SeekParameters.EXACT);player.setMediaItem(MediaItem.fromUri(url));player.prepare();player.playWhenReady=false}
        override fun onPlayerError(e:PlaybackException){error=true;finishSeek("video_error")}
        override fun onPositionDiscontinuity(oldPosition:Player.PositionInfo,newPosition:Player.PositionInfo,reason:Int){if(reason==Player.DISCONTINUITY_REASON_SEEK){seekDiscontinuity=true}}
        fun attach(t:TextureView,s:Surface){if(closed)return;texture=t;surface=s;rendered=false;player.setVideoSurface(s)}
        fun detach(t:TextureView,s:Surface){if(texture!==t)return;texture=null;surface=null;rendered=false;if(!closed)player.clearVideoSurface(s)}
        override fun onRenderedFirstFrame(){
            if(seekPending!=null){firstFrameAfterSeek=true;maybeCompleteSeek()}
        }
        override fun onPlaybackStateChanged(state:Int){maybeCompleteSeek()}
        override fun onIsPlayingChanged(isPlaying:Boolean){if(isPlaying)seekFailed=false}
        private fun maybeCompleteSeek(){
            if(seekPending!=null&&seekDiscontinuity&&firstFrameAfterSeek&&surfaceUpdatedAfterSeek&&
                player.playbackState==Player.STATE_READY&&abs(player.currentPosition-targetMs)<=100){rendered=true;seekFailed=false;finishSeek(null)}
        }
        fun presented(t:TextureView){
            if(closed||texture!==t)return
            if(seekPending!=null){
                if(seekDiscontinuity){surfaceUpdatedAfterSeek=true;maybeCompleteSeek()}
            }else if(!seekFailed&&(player.playbackState==Player.STATE_READY||player.playbackState==Player.STATE_ENDED)){rendered=true}
        }
        private fun duration():Long=player.duration.takeIf{it!=C.TIME_UNSET && it>0}?:0L
        fun status():Map<String,Any>{val v=player.videoSize;val ratio=v.pixelWidthHeightRatio.takeIf{it>0}?:1f;return mapOf("ready" to (duration()>0&&v.width>0&&v.height>0&&!error),"position" to player.currentPosition.coerceAtLeast(0),"duration" to duration(),"width" to (v.width*ratio).toDouble(),"height" to v.height,"fps" to (player.videoFormat?.frameRate?.takeIf{it>0}?.toDouble()?:0.0),"playing" to player.isPlaying,"buffering" to (player.playbackState==Player.STATE_BUFFERING),"error" to error)}
        private fun finishSeek(code:String?){val r=seekPending?:return;seekPending=null;seekDeadline?.let{main.removeCallbacks(it)};seekDeadline=null;if(code==null)r.success(null)else r.error(code,null,null)}
        fun seek(ms:Long,r:MethodChannel.Result){
            if(closed){r.error("player_closed",null,null);return};if(seekPending!=null){r.error("player_busy",null,null);return}
            player.pause();val target=ms.coerceIn(0,(duration()-1).coerceAtLeast(0))
            if(abs(player.currentPosition-target)<=1 && rendered){r.success(null);return}
            generation++;rendered=false;targetMs=target;seekDiscontinuity=false;firstFrameAfterSeek=false;surfaceUpdatedAfterSeek=false;seekFailed=false;seekPending=r
            val timeout=Runnable{rendered=false;seekFailed=true;finishSeek("seek_timeout")};seekDeadline=timeout;main.postDelayed(timeout,7000)
            player.seekTo(target)
        }
        fun capture(r:MethodChannel.Result){
            player.pause();val gen=generation;val deadline=android.os.SystemClock.uptimeMillis()+2500
            fun attempt(){
                if(closed||gen!=generation){r.error("capture_cancelled",null,null);return}
                val t=texture
                if(rendered&&seekPending==null&&t!=null&&t.isAvailable&&t.width>0&&t.height>0){
                    val video=player.videoSize
                    val width=video.width.toDouble()*video.pixelWidthHeightRatio.coerceAtLeast(0.01f)
                    val height=video.height.toDouble()
                    if(width<=0||height<=0){r.error("frame_not_ready",null,null);return}
                    val factor=min(1.0,1280.0/max(width,height));val w=max(1,(width*factor).roundToInt());val h=max(1,(height*factor).roundToInt())
                    val bitmap=t.getBitmap(w,h)
                    if(bitmap==null){r.error("frame_not_ready",null,null);return}
                    val stamp=player.currentPosition.coerceAtLeast(0)
                    encoder.execute{
                        val bytes=try{ByteArrayOutputStream().use{out->if(bitmap.compress(Bitmap.CompressFormat.JPEG,85,out))out.toByteArray() else null}}catch(e:Exception){null}finally{bitmap.recycle()}
                        main.post{if(closed||gen!=generation)r.error("capture_cancelled",null,null)else if(bytes==null||bytes.isEmpty()||bytes.size>4*1024*1024)r.error("capture_encoding_failed",null,null)else r.success(mapOf("bytes" to bytes,"position" to stamp))}
                    }
                }else if(android.os.SystemClock.uptimeMillis()>=deadline)r.error("frame_not_ready",null,null)else main.postDelayed({attempt()},40)
            }
            attempt()
        }
        fun close(){if(closed)return;closed=true;generation++;finishSeek("player_closed");player.removeListener(this);player.release();encoder.shutdown();texture=null;surface=null}
    }
}

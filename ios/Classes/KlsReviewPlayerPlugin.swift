import Flutter
import UIKit
import AVFoundation
import CoreImage
import CoreVideo

private func fail(_ result: FlutterResult, _ code: String) {
    result(FlutterError(code: code, message: nil, details: nil))
}
private func validURL(_ raw: String) -> URL? {
    guard let c = URLComponents(string: raw), c.scheme == "https", c.host == "storage.yandexcloud.net",
          c.user == nil, c.password == nil, c.fragment == nil, c.port == nil || c.port == 443,
          c.query != nil, c.path.hasPrefix("/kls-social-private/technique-reviews/") else { return nil }
    return c.url
}
private func ms(_ t: CMTime) -> Int64 {
    let seconds = CMTimeGetSeconds(t)
    return seconds.isFinite ? Int64(max(0, seconds * 1000).rounded()) : 0
}
private final class PlayerSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
private final class SurfaceView: NSObject, FlutterPlatformView {
    let surface = PlayerSurface()
    private var readyObservation: NSKeyValueObservation?
    private var didReportReady = false
    init(_ player: AVPlayer?, openedAt: CFTimeInterval?) {
        super.init()
        surface.backgroundColor = .black
        surface.isUserInteractionEnabled = false
        surface.playerLayer.videoGravity = .resizeAspect
        surface.playerLayer.player = player
        // Logs only elapsed time, not URLs or account data.
        if let openedAt = openedAt {
            readyObservation = surface.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard let self = self, layer.isReadyForDisplay, !self.didReportReady else { return }
                self.didReportReady = true
                NSLog("[KLS_REVIEW_PLAYER] ios_surface_ready_ms=\(Int((CACurrentMediaTime() - openedAt) * 1000))")
            }
        }
    }
    deinit { readyObservation?.invalidate() }
    func view() -> UIView { surface }
}
private final class SurfaceFactory: NSObject, FlutterPlatformViewFactory {
    weak var plugin: KlsReviewPlayerPlugin?
    init(_ plugin: KlsReviewPlayerPlugin) { self.plugin = plugin }
    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        let id = (args as? [String: Any])?["id"] as? Int
        let session = id.flatMap { plugin?.sessions[$0] }
        let result = SurfaceView(session?.player, openedAt: session?.openedAt)
        result.surface.frame = frame
        return result
    }
}
private final class ReviewSession {
    let player: AVPlayer
    let item: AVPlayerItem
    let output: AVPlayerItemVideoOutput
    let openedAt = CACurrentMediaTime()
    private var didReportReady = false
    private let imageQueue = DispatchQueue(label: "ru.kls.reviewplayer.jpeg", qos: .userInitiated)
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var speed: Float = 1
    private var generation = 0
    private var disposed = false
    private var lastBuffer: CVPixelBuffer?
    private var lastTime: CMTime = .invalid
    private var lastRequestTime: CMTime = .invalid
    private var preferredTransform = CGAffineTransform.identity
    private var fps: Float = 0
    private var metadataReady = false
    init(_ url: URL) {
        let asset = AVURLAsset(url: url)
        item = AVPlayerItem(asset: asset)
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        // Read orientation/FPS without creating a second decoder.
        asset.loadValuesAsynchronously(forKeys: ["tracks"]) { [weak self] in
            DispatchQueue.main.async {
                guard let self = self, !self.disposed else { return }
                guard asset.statusOfValue(forKey: "tracks", error: nil) == .loaded,
                      let track = asset.tracks(withMediaType: .video).first else {
                    NSLog("[KLS_REVIEW_PLAYER] ios_track_metadata_unavailable")
                    return
                }
                // Do not synchronously load track properties on the UI thread.
                // A failed orientation read must not silently become identity.
                track.loadValuesAsynchronously(forKeys: ["preferredTransform", "nominalFrameRate"]) { [weak self] in
                    DispatchQueue.main.async {
                        guard let self = self, !self.disposed else { return }
                        guard track.statusOfValue(forKey: "preferredTransform", error: nil) == .loaded else {
                            NSLog("[KLS_REVIEW_PLAYER] ios_orientation_unavailable")
                            return
                        }
                        self.preferredTransform = track.preferredTransform
                        if track.statusOfValue(forKey: "nominalFrameRate", error: nil) == .loaded {
                            self.fps = track.nominalFrameRate
                        }
                        self.metadataReady = true
                        NSLog("[KLS_REVIEW_PLAYER] ios_track_ready_ms=\(Int((CACurrentMediaTime() - self.openedAt) * 1000))")
                    }
                }
            }
        }
    }
    func status() -> [String: Any] {
        let size = item.presentationSize
        let ready = item.status == .readyToPlay && size.width > 0 && size.height > 0 && ms(item.duration) > 0
        if ready && !didReportReady {
            didReportReady = true
            NSLog("[KLS_REVIEW_PLAYER] ios_item_ready_ms=\(Int((CACurrentMediaTime() - openedAt) * 1000))")
        }
        return ["ready": ready,
                "position": ms(player.currentTime()), "duration": ms(item.duration),
                "width": Double(size.width), "height": Double(size.height), "fps": Double(fps),
                "playing": player.rate > 0, "buffering": player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                "error": item.status == .failed || player.status == .failed]
    }
    func play() { player.playImmediately(atRate: speed) }
    func pause() { player.pause() }
    func setSpeed(_ rate: Double) { speed = Float(rate); if player.rate > 0 { player.rate = speed } }
    private func invalidateFrame() { generation += 1; lastBuffer = nil; lastTime = .invalid; lastRequestTime = .invalid }
    func seek(_ target: Int64, _ result: @escaping FlutterResult) {
        player.pause(); invalidateFrame()
        let gen = generation
        let t = CMTime(value: min(max(0,target),max(0,ms(item.duration)-1)), timescale: 1000)
        var complete = false
        func finish(_ code: String?) { if complete { return }; complete = true; if let code = code { fail(result,code) } else { result(nil) } }
        player.seek(to:t,toleranceBefore:.zero,toleranceAfter:.zero) { [weak self] ok in
            DispatchQueue.main.async {
                guard let self = self, !self.disposed, gen == self.generation, ok else { finish("seek_cancelled"); return }
                finish(nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now()+7) { [weak self] in
            guard !complete else { return }; if let self = self, self.generation == gen { self.item.cancelPendingSeeks(); self.invalidateFrame() }; finish("seek_timeout")
        }
    }
    func step(_ direction: Int, fallback: Int64, _ result: @escaping FlutterResult) {
        player.pause()
        let before = player.currentTime()
        if (direction > 0 && item.canStepForward) || (direction < 0 && item.canStepBackward) {
            invalidateFrame(); let gen = generation
            item.step(byCount: direction > 0 ? 1 : -1)
            let deadline = CACurrentMediaTime()+3
            func check() {
                guard !self.disposed, self.generation == gen else { fail(result,"step_cancelled"); return }
                if CMTimeCompare(self.player.currentTime(), before) != 0 { result(nil); return }
                if CACurrentMediaTime() >= deadline { fail(result,"step_timeout"); return }
                DispatchQueue.main.asyncAfter(deadline:.now()+0.035,execute:check)
            }
            check()
        } else { seek(ms(before)+Int64(direction)*fallback,result) }
    }
    func capture(_ result: @escaping FlutterResult) {
        player.pause()
        let gen = generation
        let deadline = CACurrentMediaTime()+2.5
        func read() {
            guard !self.disposed, gen == self.generation else { fail(result,"capture_cancelled"); return }
            let at = self.player.currentTime()
            var display = CMTime.invalid
            var buffer = self.output.copyPixelBuffer(forItemTime: at,itemTimeForDisplay:&display)
            if let newBuffer = buffer {
                self.lastBuffer = newBuffer; self.lastTime = display.isValid ? display : at; self.lastRequestTime = at
            } else if self.lastRequestTime.isValid && abs(ms(at)-ms(self.lastRequestTime)) <= 1 {
                buffer = self.lastBuffer; display = self.lastTime
            }
            if let buffer = buffer, self.metadataReady {
                let stamp = ms(display.isValid ? display : at)
                let transform = self.preferredTransform
                self.imageQueue.async {
                    // The track transform is expressed in video coordinates
                    // (Y down); CIImage coordinates are Y up. Conjugate the
                    // linear part by a vertical reflection, then normalize
                    // the image bounds. This handles both rotations and
                    // mirroring without rotating every frame by 180 degrees.
                    let ciTransform = CGAffineTransform(
                        a: transform.a, b: -transform.b,
                        c: -transform.c, d: transform.d,
                        tx: 0, ty: 0)
                    let rotated = CIImage(cvPixelBuffer: buffer).transformed(by: ciTransform)
                    let extent = rotated.extent
                    guard extent.width.isFinite, extent.height.isFinite,
                          extent.width > 0, extent.height > 0 else {
                        DispatchQueue.main.async { fail(result, "capture_encoding_failed") }
                        return
                    }
                    let scale = min(1.0,1280.0/max(extent.width,extent.height))
                    let image = rotated.transformed(by:CGAffineTransform(translationX:-extent.minX,y:-extent.minY)).transformed(by:CGAffineTransform(scaleX:scale,y:scale))
                    let data = self.ci.createCGImage(image, from: image.extent)
                        .flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.85) }
                    DispatchQueue.main.async {
                        guard !self.disposed, self.generation == gen else { fail(result,"capture_cancelled"); return }
                        guard let data = data, !data.isEmpty, data.count <= 4*1024*1024 else { fail(result,"capture_encoding_failed"); return }
                        result(["bytes":FlutterStandardTypedData(bytes:data),"position":stamp])
                    }
                }
            } else if CACurrentMediaTime() >= deadline {
                fail(result, self.metadataReady ? "frame_not_ready" : "frame_orientation_not_ready")
            }
            else { DispatchQueue.main.asyncAfter(deadline:.now()+0.04,execute:read) }
        }
        read()
    }
    func dispose() { if disposed {return}; disposed=true; invalidateFrame(); player.pause(); item.cancelPendingSeeks(); item.remove(output); player.replaceCurrentItem(with:nil) }
}
public final class KlsReviewPlayerPlugin: NSObject, FlutterPlugin {
    fileprivate var sessions = [Int: ReviewSession]()
    private var nextId = 0
    public static func register(with registrar: FlutterPluginRegistrar) {
        let instance = KlsReviewPlayerPlugin()
        let channel = FlutterMethodChannel(name:"kls_review_player/control_v1",binaryMessenger:registrar.messenger())
        registrar.addMethodCallDelegate(instance,channel:channel)
        registrar.register(SurfaceFactory(instance),withId:"kls_review_player/surface_v1")
    }
    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let a = call.arguments as? [String:Any] ?? [:]
        if call.method == "create" {
            guard let raw=a["url"] as? String,let url=validURL(raw) else {fail(result,"invalid_media_url");return}
            nextId += 1; sessions[nextId] = ReviewSession(url); result(nextId); return
        }
        guard let id=a["id"] as? Int else {fail(result,"player_missing");return}
        if call.method == "dispose" {sessions.removeValue(forKey:id)?.dispose();result(nil);return}
        guard let s=sessions[id] else {fail(result,"player_missing");return}
        switch call.method {
        case "status": result(s.status())
        case "play": s.play();result(nil)
        case "pause": s.pause();result(nil)
        case "speed": let rate=(a["rate"] as? NSNumber)?.doubleValue ?? 1;guard rate>=0.25 && rate<=2 else{fail(result,"invalid_speed");return};s.setSpeed(rate);result(nil)
        case "seek": s.seek((a["ms"] as? NSNumber)?.int64Value ?? 0,result)
        case "step": s.step((a["direction"] as? NSNumber)?.intValue == -1 ? -1 : 1,fallback:(a["fallback_ms"] as? NSNumber)?.int64Value ?? 20,result)
        case "capture": s.capture(result)
        default: result(FlutterMethodNotImplemented)
        }
    }
    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {sessions.values.forEach{$0.dispose()};sessions.removeAll()}
}

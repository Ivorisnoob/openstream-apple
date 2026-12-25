import AVFoundation
import AVKit
import MediaPlayer
import Observation
import OpenStreamCore
import SwiftUI
import UIKit

/// Everything about watching that belongs to the iPhone and iPad: the picture's layer, Picture in
/// Picture, the Lock Screen, sound that carries on in the background, turning the screen, and the
/// clock the controls read. Finding and playing streams stays in `PlaybackModel`.
@Observable
final class Screening: NSObject {
    private(set) var isExpanded = false
    private(set) var isPlaying = false
    private(set) var isInPiP = false
    private(set) var seconds: Double = 0
    private(set) var duration: Double = 0
    private(set) var buffered: Double = 0
    var fills = false
    var showsChrome = true
    /// The picture has the whole screen: the phone is on its side, or an iPad is.
    var isCinema = false
    private(set) var speed: Float = 1
    /// Nine colours of the frame on screen, for the light the picture throws around itself.
    private(set) var glow: [Color] = []

    /// One view for the whole life of the app: a new layer would drop Picture in Picture.
    @ObservationIgnored let picture = PictureView()
    @ObservationIgnored private let playback: PlaybackModel
    @ObservationIgnored private var pip: AVPictureInPictureController?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private var glowTask: Task<Void, Never>?
    @ObservationIgnored private var brightnessBefore: CGFloat?
    @ObservationIgnored private var artwork: (path: String, image: MPMediaItemArtwork)?
    @ObservationIgnored private var isPrepared = false

    var player: AVPlayer { playback.player }
    var remaining: Double { max(0, duration - seconds) }
    var fraction: Double { duration > 0 ? min(1, max(0, seconds / duration)) : 0 }
    var canPiP: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    init(playback: PlaybackModel) {
        self.playback = playback
        super.init()
    }

    /// Set up with the first film rather than at launch, so opening the app never interrupts music.
    private func prepare() {
        guard !isPrepared else { return }
        isPrepared = true
        picture.playerLayer.player = player
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        player.allowsExternalPlayback = true
        if canPiP, let controller = AVPictureInPictureController(playerLayer: picture.playerLayer) {
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            controller.delegate = self
            pip = controller
        }
        observers = [
            player.observe(\.timeControlStatus, options: [.initial, .new], changeHandler: Self.changed(self)),
            player.observe(\.currentItem, options: [.initial, .new], changeHandler: Self.itemChanged(self)),
        ]
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main, using: Self.tick(self))
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
        connectRemote()
    }

    // MARK: Showing and putting away

    func expand() {
        prepare()
        let session = AVAudioSession.sharedInstance()
        do { try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo) }
        catch { try? session.setCategory(.playback, mode: .moviePlayback) }
        try? session.setActive(true)
        if brightnessBefore == nil { brightnessBefore = screen?.brightness }
        withAnimation(Self.motion) { isExpanded = true }
        showsChrome = true
        pip?.stopPictureInPicture()
        turn(to: .allButUpsideDown)
        startGlow()
    }

    /// Puts the player away. The picture moves into its own small window and the film carries on,
    /// so there's nothing lost by looking for something else.
    func collapse() {
        guard isExpanded else { return }
        if isPlaying, pip?.isPictureInPicturePossible == true { pip?.startPictureInPicture() }
        withAnimation(Self.motion) { isExpanded = false }
        leave()
    }

    /// The film was stopped.
    func ended() {
        isExpanded = false
        pip?.stopPictureInPicture()
        seconds = 0
        duration = 0
        buffered = 0
        setSpeed(1)
        fills = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        leave()
        // Lets music that was playing before come back.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func leave() {
        if let brightnessBefore { screen?.brightness = brightnessBefore }
        brightnessBefore = nil
        turn(to: .portrait)
        glowTask?.cancel()
        glow = []
    }

    private static var motion: Animation {
        UIAccessibility.isReduceMotionEnabled ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.1)
    }

    // MARK: Turning

    private var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState != .unattached }
    }
    private var screen: UIScreen? { scene?.screen }

    private func turn(to mask: UIInterfaceOrientationMask, now: UIInterfaceOrientationMask? = nil) {
        guard UIDevice.current.userInterfaceIdiom == .phone, let scene else { return }
        AppDelegate.allowed = mask
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if let now = now ?? (mask == .portrait ? .portrait : nil) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: now))
        }
    }

    /// For people who keep the rotation lock on.
    func toggleRotation() {
        turn(to: .allButUpsideDown, now: isCinema ? .portrait : .landscapeRight)
    }

    // MARK: Controls

    func toggle() {
        if isPlaying { player.pause(); playback.saveProgress() } else { player.play() }
    }

    func seek(to target: Double) {
        guard duration > 0 else { return }
        let target = min(max(0, target), duration - 1)
        seconds = target
        // A second's slack lets it land on a keyframe already loaded, which is far quicker.
        let slack = CMTime(seconds: 1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack)
        publish()
    }

    func skip(_ amount: Double) { seek(to: seconds + amount) }

    func setSpeed(_ value: Float) {
        speed = value
        player.defaultRate = value
        if isPlaying { player.rate = value }
    }

    /// Twice the speed while a finger rests on the picture.
    func hold(_ isHeld: Bool) {
        guard isPlaying else { return }
        player.rate = isHeld ? 2 : speed
    }

    var brightness: Double {
        get { Double(screen?.brightness ?? 0.5) }
        set { screen?.brightness = CGFloat(min(1, max(0, newValue))) }
    }

    var volume: Double {
        get { Double(AVAudioSession.sharedInstance().outputVolume) }
        // iOS has no call to set the volume; the slider inside MPVolumeView is the one way in.
        set { picture.volumeSlider?.value = Float(min(1, max(0, newValue))) }
    }

    func togglePiP() {
        guard let pip else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
    }

    func extendSleep() {
        guard case .at(let end) = playback.sleepTimer else { return }
        playback.sleep(after: Int((end.timeIntervalSinceNow / 60).rounded()) + 15)
    }

    // MARK: The light around the picture

    private func startGlow() {
        glowTask?.cancel()
        glowTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.sampleGlow()
                try? await Task.sleep(for: .milliseconds(450))
            }
        }
    }

    private func sampleGlow() {
        guard isPlaying, isExpanded, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              UserDefaults.standard.object(forKey: "openstream.player.glow") as? Bool ?? true,
              let output
        else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time), let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
        else { return }
        let colors = Self.average(buffer)
        guard colors.count == 9 else { return }
        withAnimation(.linear(duration: 0.6)) { glow = colors }
    }

    /// The frame as three by three blocks of colour.
    private static func average(_ buffer: CVPixelBuffer) -> [Color] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        guard width >= 3, height >= 3 else { return [] }
        var colors: [Color] = []
        for y in 0..<3 {
            for x in 0..<3 {
                var r = 0, g = 0, b = 0, count = 0
                for py in (y * height / 3)..<((y + 1) * height / 3) {
                    for px in (x * width / 3)..<((x + 1) * width / 3) {
                        let at = py * row + px * 4
                        b += Int(base[at]); g += Int(base[at + 1]); r += Int(base[at + 2]); count += 1
                    }
                }
                let scale = 1 / Double(max(1, count) * 255)
                colors.append(Color(red: Double(r) * scale, green: Double(g) * scale, blue: Double(b) * scale))
            }
        }
        return colors
    }

    // MARK: Lock Screen and Control Center

    private func connectRemote() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget(handler: Self.command { $0.player.play() })
        center.pauseCommand.addTarget(handler: Self.command { $0.player.pause() })
        center.togglePlayPauseCommand.addTarget(handler: Self.command { $0.toggle() })
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.addTarget(handler: Self.command { $0.skip(10) })
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.addTarget(handler: Self.command { $0.skip(-10) })
        center.changePlaybackPositionCommand.addTarget(handler: Self.positionCommand())
    }

    private func publish() {
        guard let title = playback.title, duration > 0 else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: playback.episode?.name ?? title.name,
            MPMediaItemPropertyArtist: playback.episode.map { "\(title.name), S\($0.season) E\($0.number)" } ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: seconds,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(player.rate) : 0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let path = title.posterPath {
            if artwork?.path == path { info[MPMediaItemPropertyArtwork] = artwork?.image } else { loadArtwork(path) }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(_ path: String) {
        guard let url = TMDBImage.url(path, kind: .poster, pixels: 500) else { return }
        Task {
            guard let image = await ImagePipeline.shared.image(url, pixels: 750) else { return }
            artwork = (path, Self.lockScreenArtwork(UIImage(cgImage: image)))
            publish()
        }
    }

    // MARK: Callbacks
    //
    // The system calls these on threads of its choosing, so they're made outside the main actor
    // and hop back to it.

    private nonisolated static func lockScreenArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private nonisolated static func command(_ action: @escaping @MainActor @Sendable (Screening) -> Void)
        -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { _ in
            Task { @MainActor in action(Main.screening) }
            return .success
        }
    }

    private nonisolated static func positionCommand() -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in Main.screening.seek(to: position) }
            return .success
        }
    }

    private nonisolated static func tick(_ screening: Screening) -> @Sendable (CMTime) -> Void {
        { [weak screening] _ in MainActor.assumeIsolated { screening?.read() } }
    }

    private nonisolated static func changed(_ screening: Screening) -> @Sendable (AVPlayer, NSKeyValueObservedChange<AVPlayer.TimeControlStatus>) -> Void {
        { [weak screening] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in
                guard let screening else { return }
                screening.isPlaying = playing
                screening.publish()
            }
        }
    }

    private nonisolated static func itemChanged(_ screening: Screening) -> @Sendable (AVPlayer, NSKeyValueObservedChange<AVPlayerItem?>) -> Void {
        { [weak screening] _, _ in Task { @MainActor in screening?.attachOutput() } }
    }

    private func attachOutput() {
        guard let item = player.currentItem else { output = nil; return }
        guard !item.outputs.contains(where: { $0 === self.output }) else { return }
        // Asked for tiny, so reading the colours costs next to nothing.
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 48, kCVPixelBufferHeightKey as String: 27,
        ])
        output.suppressesPlayerRendering = false
        item.add(output)
        self.output = output
    }

    private func read() {
        guard let item = player.currentItem else { return }
        let now = CMTimeGetSeconds(item.currentTime()), length = CMTimeGetSeconds(item.duration)
        if now.isFinite { seconds = now }
        if length.isFinite, length != duration { duration = length; publish() }
        if let range = item.loadedTimeRanges.map(\.timeRangeValue).first(where: { $0.containsTime(item.currentTime()) }) {
            buffered = CMTimeGetSeconds(range.end)
        }
    }

    @objc private nonisolated func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, AVAudioSession.InterruptionType(rawValue: raw) == .ended,
              let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
              AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
        else { return }
        Task { @MainActor in Main.screening.player.play() }
    }
}

extension Screening: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) { isInPiP = true }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) { isInPiP = false }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        if !isExpanded { expand() }
        done(true)
    }
}

/// The layer the film is drawn in, with the system's volume control tucked in behind it.
final class PictureView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
    var volumeSlider: UISlider? { volumeView.subviews.compactMap { $0 as? UISlider }.first }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        // In the window but out of sight: that also keeps the system's volume overlay away.
        volumeView.alpha = 0.01
        addSubview(volumeView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

struct PictureSurface: UIViewRepresentable {
    let view: PictureView
    let fills: Bool

    func makeUIView(context: Context) -> PictureView { view }
    func updateUIView(_ view: PictureView, context: Context) {
        view.playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
    }
}

struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = .white
        // Over the picture it is always dark, whatever the phone is set to.
        view.overrideUserInterfaceStyle = .dark
        view.activeTintColor = UIColor(resource: .brand)
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

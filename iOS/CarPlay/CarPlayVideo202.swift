import AVFoundation
import CarPlay
import MediaPlayer
import UIKit

/// Build 202: video in CarPlay (docs/CARPLAY.md), binnen de audio-entitlement. De speler is een gewone `AVPlayer` met
/// `allowsExternalPlayback`: staat de auto stil en meldt hij video, dan stuurt het systeem het beeld naar het
/// autoscherm (AirPlay-video); anders valt het systeem zelf terug op alleen geluid. Eerst `stream_start` (plan, limiet,
/// fail-closed van build 201), pas daarna beeld en geluid.
@MainActor
final class CarPlayVideoPlayer: ObservableObject {
    static let shared = CarPlayVideoPlayer()

    @Published private(set) var item: PlayableItem?
    @Published private(set) var isPlaying = false
    @Published private(set) var failed = false

    private var player: AVPlayer?
    private var timeObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var targets: [(MPRemoteCommand, Any)] = []
    private final class Owner {}
    private let owner = Owner()
    private var generation = 0

    /// Toegangsvlaggen nu (altijd vers lezen; CarPlay heeft geen eigen inlog, het is dezelfde sessie als de app)
    static func access() -> Build202CarPlay.Access {
        let store = CloudStore.shared
        let ent = EntitlementsService.shared
        let src = RadioPlayer.shared.service?.source
        return Build202CarPlay.Access(
            needsLogin: Secrets.accountsConfigured && !AccountService.shared.isSignedIn,
            hasServer: src != nil,
            profileReady: store.profiles.isEmpty || store.activeProfileID != nil,
            needsConnection: ent.needsConnection, needsActivation: ent.needsActivation, needsPremium: ent.needsPremium)
    }

    /// Meldt de auto nu video? `CPSessionConfiguration.supportsVideoPlayback` (iOS 27), via KVC zodat het ook met een
    /// oudere SDK compileert; ontbreekt de eigenschap, dan geen video.
    static func supportsVideo(_ config: CPSessionConfiguration?) -> Bool {
        guard let config else { return false }
        let name = "supportsVideoPlayback"
        guard config.responds(to: NSSelectorFromString(name)) else { return false }
        return Build202CarPlay.parseSupport(config.value(forKey: name))
    }

    /// Mag dit profiel dit in de auto zien? Leeftijdsfilter, kinderprofiel en categorieën op slot.
    static func allowedInCar(group: String, ageAllowed: Bool) -> Bool {
        let store = CloudStore.shared
        let pid = RadioPlayer.shared.service?.source?.id
        let locked = pid.map { ParentalControl.shared.isLocked(playlist: $0, group: group) } ?? false
        return Build202CarPlay.allowedInCar(kidsProfile: store.activeProfile?.kids ?? false, groupIsKids: KidsCategory.isKids(group),
                                            groupLocked: locked, ageAllowed: ageAllowed)
    }

    /// Starten. Geeft nil bij gelukt, anders de reden (voor de melding in de auto).
    func play(_ it: PlayableItem, group: String, ageAllowed: Bool, supportsVideo: Bool) async -> Build202CarPlay.Denied? {
        guard let service = RadioPlayer.shared.service else { return .noServer }
        // 1. beslissing zonder adres: toegang, profiel, video van de auto
        if case .denied(let d) = Build202CarPlay.decide(access: Self.access(), supportsVideo: supportsVideo, urlScheme: "https",
                                                         isFile: false, allowedForProfile: Self.allowedInCar(group: group, ageAllowed: ageAllowed)) {
            return d
        }
        generation += 1
        let gen = generation
        // 2. adres opzoeken en controleren of de Apple-speler het kan openen (AirPlay-video)
        guard var url = await service.resolve(it), gen == generation else {
            if gen == generation { return Build202CarPlay.Denied.noStream }
            return nil
        }
        url = RadioPlayer.playableURL(url)
        if case .denied(let d) = Build202CarPlay.decide(access: Self.access(), supportsVideo: supportsVideo, urlScheme: url.scheme,
                                                         isFile: url.isFileURL, allowedForProfile: true) {
            return d
        }
        // 3. aanmelden (plan, limiet, fail-closed); pas bij .ok afspelen
        let session = StreamSession.shared
        let r = await session.start(item: it, owner: owner)
        guard gen == generation else { return nil }
        switch r {
        case .limit: stop(); return .limit
        case .activation: stop(); return .activation
        case .ok: break
        }
        // nog steeds toegestaan na het wachten? (de auto kan inmiddels rijden, de toegang kan weggevallen zijn)
        if case .denied(let d) = Build202CarPlay.decide(access: Self.access(), supportsVideo: Self.supportsVideo(currentConfig),
                                                         urlScheme: url.scheme, isFile: url.isFileURL, allowedForProfile: true) {
            stop()
            return d
        }
        session.keepAliveInBackground = { true }
        session.titleProvider = nil
        session.onBackground = nil
        session.onForeground = nil
        session.onLimit = { [weak self] _ in self?.stop() }
        session.onReplaced = { [weak self] in self?.stop(release: false) }
        RadioPlayer.shared.stop()
        item = it
        failed = false
        start(url, item: it)
        return nil
    }

    /// De sessie-instelling van de auto, gezet door de CarPlay-scene (voor een controle vlak voor het afspelen)
    weak var currentConfig: CPSessionConfiguration?

    private func start(_ url: URL, item it: PlayableItem) {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        let p = AVPlayer(url: url)
        p.allowsExternalPlayback = true
        p.automaticallyWaitsToMinimizeStalling = true
        player = p
        timeObservation = p.observe(\.timeControlStatus, options: [.new]) { [weak self] pl, _ in
            let playing = pl.timeControlStatus == .playing
            Task { @MainActor in self?.isPlaying = playing; self?.updateNowPlaying() }
        }
        statusObservation = p.currentItem?.observe(\.status, options: [.new]) { [weak self] i, _ in
            guard i.status == .failed else { return }
            Task { @MainActor in self?.failed = true }
        }
        if it.type != .live, let r = it.resumeSeconds, r > 5 { p.seek(to: CMTime(seconds: r, preferredTimescale: 600)) }
        p.play()
        setupCommands()
        updateNowPlaying()
    }

    func stop(release: Bool = true) {
        generation += 1
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        timeObservation = nil
        statusObservation = nil
        item = nil
        isPlaying = false
        if release { StreamSession.shared.stop(owner: owner) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        for (c, t) in targets { c.removeTarget(t) }
        targets = []
    }

    private func updateNowPlaying() {
        guard let it = item else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: it.title,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: it.type == .live,
        ]
        if let s = it.subtitle { info[MPMediaItemPropertyArtist] = s }
        if let a = it.artwork, let cg = ImagePipeline.shared.cachedAny(a) {
            let img = UIImage(cgImage: cg)
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupCommands() {
        guard targets.isEmpty else { return }
        let cc = MPRemoteCommandCenter.shared()
        let play = cc.playCommand.addTarget { _ in
            Task { @MainActor in CarPlayVideoPlayer.shared.player?.play() }; return .success
        }
        let pause = cc.pauseCommand.addTarget { _ in
            Task { @MainActor in CarPlayVideoPlayer.shared.player?.pause() }; return .success
        }
        let toggle = cc.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in
                let p = CarPlayVideoPlayer.shared.player
                if p?.timeControlStatus == .playing { p?.pause() } else { p?.play() }
            }
            return .success
        }
        targets = [(cc.playCommand, play), (cc.pauseCommand, pause), (cc.togglePlayPauseCommand, toggle)]
    }
}

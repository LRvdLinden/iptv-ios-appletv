import CarPlay
import Combine
import UIKit

/// Build 171: radio in CarPlay (audio-app). Aan vanaf build 172: entitlement `com.apple.developer.carplay-audio` en de
/// CarPlay-scene staan in project.yml (docs/CARPLAY.md).
///
/// Build 174: tabbladen Favorieten / Alle zenders / Categorieën, Now Playing met logo, titel en vorige/volgende zender
/// (MPRemoteCommandCenter, zie RadioPlayer), lijsten bijwerken als favorieten of de bibliotheek veranderen, en werken als
/// de app nog niet open was (dan eerst de server van het laatste profiel laden).
///
/// Build 202: video in CarPlay (alleen als de auto video meldt, zie `CarPlayVideo202.swift` en docs/CARPLAY.md) en
/// nette lege staten: niet ingelogd, geen profiel of server, "Verbinding vereist", plan kiezen en een kinderprofiel zonder
/// toegestane inhoud tonen een informatiescherm ("Open Bingr op je iPhone …") en spelen niets af.
@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPSessionConfigurationDelegate {
    private var interfaceController: CPInterfaceController?
    private var tabBar: CPTabBarTemplate?
    private var sessionConfig: CPSessionConfiguration?
    /// Welke reden het informatiescherm nu toont (nil = de gewone tabbladen)
    private var shownDenial: Build202CarPlay.Denied?
    /// Na een paar seconden zonder server tonen we "kies een server" (eerst kan de app nog laden)
    private var serverGraceOver = false
    private var bag = Set<AnyCancellable>()
    private var rebuildTask: Task<Void, Never>?

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        MainActor.assumeIsolated {
            self.sessionConfig = CPSessionConfiguration(delegate: self)
            CarPlayVideoPlayer.shared.currentConfig = self.sessionConfig
            self.serverGraceOver = false
            self.applyRoot()
            self.observe()
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                self?.serverGraceOver = true
                self?.scheduleRebuild()
            }
            // app was nog niet open: bibliotheek laden, daarna verschijnen de zenders vanzelf
            if RadioPlayer.shared.stations().isEmpty, let load = RadioPlayer.shared.ensureLoaded {
                Task { @MainActor in await load() }
            }
        }
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        self.interfaceController = nil
        tabBar = nil
        shownDenial = nil
        sessionConfig = nil
        MainActor.assumeIsolated { CarPlayVideoPlayer.shared.currentConfig = nil }
        bag.removeAll()
        rebuildTask?.cancel()
    }

    @MainActor
    private func observe() {
        bag.removeAll()
        CloudStore.shared.$favorites.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRebuild() }
            .store(in: &bag)
        RadioPlayer.shared.$channel.map { $0?.id }.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRebuild() }
            .store(in: &bag)
        // build 202: inloggen, profiel of plan verandert op de iPhone: het scherm in de auto volgt
        EntitlementsService.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRebuild() }
            .store(in: &bag)
        AccountService.shared.$isSignedIn.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRebuild() }
            .store(in: &bag)
        CloudStore.shared.$activeProfileID.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleRebuild() }
            .store(in: &bag)
        Task { @MainActor [weak self] in
            for _ in 0..<100 where RadioPlayer.shared.service == nil { try? await Task.sleep(nanoseconds: 300_000_000) }
            guard let self, let service = RadioPlayer.shared.service else { return }
            service.$libraryVersion.removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.scheduleRebuild() }
                .store(in: &self.bag)
        }
    }

    @MainActor
    private func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.applyRoot()
        }
    }

    // MARK: build 202: hoofdscherm, lege staten en video

    /// De auto meldt een andere beperking (bijv. rijden): opnieuw bepalen wat er getoond mag worden
    func sessionConfiguration(_ sessionConfiguration: CPSessionConfiguration,
                              limitedUserInterfacesChanged limitedUserInterfaces: CPSessionConfiguration.LimitedUserInterface) {
        MainActor.assumeIsolated { self.scheduleRebuild() }
    }

    @MainActor
    private func rootDenial() -> Build202CarPlay.Denied? {
        let svc = RadioPlayer.shared.service
        let lib = svc?.library
        let empty = (lib?.channels.isEmpty ?? true) && (lib?.movies.isEmpty ?? true) && (lib?.series.isEmpty ?? true)
        let kids = CloudStore.shared.activeProfile?.kids ?? false
        let d = Build202CarPlay.rootState(CarPlayVideoPlayer.access(), kidsProfile: kids, libraryEmpty: empty,
                                          loading: svc?.isLoading ?? true)
        // geen server: eerst nog laden (de app was misschien niet open), pas na een paar seconden melden
        if d == .noServer, !serverGraceOver { return nil }
        return d
    }

    /// Tabbladen of informatiescherm; zet het hoofdscherm alleen opnieuw als de soort verandert
    @MainActor
    private func applyRoot() {
        guard let ic = interfaceController else { return }
        if let d = rootDenial() {
            guard shownDenial != d else { return }
            shownDenial = d
            tabBar = nil
            if RadioPlayer.shared.channel != nil { RadioPlayer.shared.stop() }
            CarPlayVideoPlayer.shared.stop()
            let info = CPInformationTemplate(title: "Bingr", layout: .leading,
                                             items: [CPInformationItem(title: nil, detail: L(Build202CarPlay.messageKey(d)))],
                                             actions: [])
            ic.setRootTemplate(info, animated: false, completion: nil)
            return
        }
        if shownDenial != nil || tabBar == nil {
            shownDenial = nil
            let tabs = CPTabBarTemplate(templates: tabTemplates())
            tabBar = tabs
            ic.setRootTemplate(tabs, animated: false, completion: nil)
        } else {
            tabBar?.updateTemplates(tabTemplates())
        }
    }

    @MainActor
    private func showAlert(_ text: String) {
        guard let ic = interfaceController else { return }
        let ok = CPAlertAction(title: L("OK"), style: .default) { [weak ic] _ in ic?.dismissTemplate(animated: true, completion: nil) }
        ic.presentTemplate(CPAlertTemplate(titleVariants: [text], actions: [ok]), animated: true, completion: nil)
    }

    /// Tabblad "Video": alleen als de auto video meldt en er inhoud is (anders komt het tabblad er niet)
    @MainActor
    private func videoTab() -> CPListTemplate? {
        guard let lib = RadioPlayer.shared.service?.library else { return nil }
        let supports = CarPlayVideoPlayer.supportsVideo(sessionConfig)
        let hasLive = lib.channels.contains { !Radio171.isRadio(flag: $0.radio, group: $0.group) }
        let sections = Build202CarPlay.sections(supportsVideo: supports, access: CarPlayVideoPlayer.access(), hasLive: hasLive,
                                                hasMovies: !lib.movies.isEmpty, hasSeries: !lib.series.isEmpty)
        guard !sections.isEmpty else { return nil }
        let items: [CPListItem] = sections.map { sec in
            let title: String, icon: String
            switch sec {
            case .live: title = L("Live TV"); icon = "tv"
            case .movies: title = L("Movies"); icon = "film"
            case .series: title = L("Series"); icon = "rectangle.stack"
            }
            let item = CPListItem(text: title, detailText: nil)
            item.setImage(UIImage(systemName: icon))
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, completion in
                MainActor.assumeIsolated {
                    if let t = self?.sectionTemplate(sec, title: title) { self?.interfaceController?.pushTemplate(t, animated: true, completion: nil) }
                }
                completion()
            }
            return item
        }
        let t = CPListTemplate(title: L("Video"), sections: [CPListSection(items: items)])
        t.tabImage = UIImage(systemName: "play.rectangle.fill")
        return t
    }

    @MainActor
    private func sectionTemplate(_ sec: Build202CarPlay.Section, title: String) -> CPListTemplate? {
        guard let svc = RadioPlayer.shared.service else { return nil }
        let lib = svc.library
        let max = CPListTemplate.maximumItemCount
        let store = CloudStore.shared
        let pid = svc.source?.id
        var items: [CPListItem] = []
        switch sec {
        case .live:
            let tv = lib.channels.filter { !Radio171.isRadio(flag: $0.radio, group: $0.group) }
            let ordered = Radio171.ordered(tv) { c in (c.sourceID ?? pid).map { store.isFavorite($0, c.id) } ?? false }
            for c in ordered where items.count < max {
                guard CarPlayVideoPlayer.allowedInCar(group: c.group, ageAllowed: true) else { continue }
                let it = Playables.channel(c, now: lib.nowPlaying(c))
                items.append(playRow(text: CategoryName.channel(c.name), detail: lib.nowPlaying(c)?.title, image: c.logo,
                                     fallback: "tv", playable: { it }, group: c.group, age: { true }))
            }
        case .movies:
            for m in Build202CarPlay.newestFirst(lib.movies, date: { $0.addedAt }) where items.count < max {
                let age = ParentalControl.shared.allowed(movie: m)
                guard CarPlayVideoPlayer.allowedInCar(group: m.group, ageAllowed: age) else { continue }
                items.append(playRow(text: m.title, detail: m.year.map(String.init), image: m.poster, fallback: "film",
                                     playable: { Playables.movie(m, imdb: m.imdbID) }, group: m.group, age: { age }))
            }
        case .series:
            for s in Build202CarPlay.newestFirst(lib.series, date: { $0.addedAt }) where items.count < max {
                let age = ParentalControl.shared.allowed(series: s)
                guard CarPlayVideoPlayer.allowedInCar(group: s.group, ageAllowed: age) else { continue }
                let item = CPListItem(text: s.title, detailText: s.year.map(String.init))
                setImage(item, s.poster, fallback: "rectangle.stack")
                item.accessoryType = .disclosureIndicator
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        if let t = await self?.episodesTemplate(s, group: s.group, age: age) {
                            self?.interfaceController?.pushTemplate(t, animated: true, completion: nil)
                        }
                        completion()
                    }
                }
                items.append(item)
            }
        }
        let t = CPListTemplate(title: title, sections: [CPListSection(items: items)])
        if items.isEmpty {
            let kids = CloudStore.shared.activeProfile?.kids ?? false
            t.emptyViewTitleVariants = [kids ? L(Build202CarPlay.messageKey(.kidsEmpty)) : L("Loading…")]
        }
        return t
    }

    @MainActor
    private func episodesTemplate(_ s: Series, group: String, age: Bool) async -> CPListTemplate? {
        guard let svc = RadioPlayer.shared.service else { return nil }
        let eps = (await svc.episodes(for: s)).sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        let max = CPListTemplate.maximumItemCount
        var bySeason: [Int: [CPListItem]] = [:]
        var count = 0
        for e in eps where count < max {
            let row = playRow(text: L("S%d:E%d · %@", e.season, e.number, e.title), detail: nil, image: e.still ?? s.poster,
                              fallback: "play.rectangle", playable: { Playables.episode(e, of: s, imdb: s.imdbID) }, group: group,
                              age: { age })
            bySeason[e.season, default: []].append(row)
            count += 1
        }
        let sections = bySeason.keys.sorted().map { CPListSection(items: bySeason[$0] ?? [], header: L("Season %d", $0), sectionIndexTitle: nil) }
        let t = CPListTemplate(title: s.title, sections: sections)
        if sections.isEmpty { t.emptyViewTitleVariants = [L("Loading…")] }
        return t
    }

    @MainActor
    private func setImage(_ item: CPListItem, _ url: URL?, fallback: String) {
        if let url, let cg = ImagePipeline.shared.cachedAny(url) {
            item.setImage(UIImage(cgImage: cg))
            return
        }
        item.setImage(UIImage(systemName: fallback))
        if let url {
            Task { @MainActor [weak item] in
                if let cg = await ImagePipeline.shared.load(url, maxPixel: 160) { item?.setImage(UIImage(cgImage: cg)) }
            }
        }
    }

    /// Een rij die bij kiezen de video start (alle controles zitten in `CarPlayVideoPlayer.play`) en bij een weigering
    /// een melding toont; bij gelukt gaat Now Playing open.
    @MainActor
    private func playRow(text: String, detail: String?, image: URL?, fallback: String, playable: @escaping () -> PlayableItem,
                         group: String, age: @escaping () -> Bool) -> CPListItem {
        let item = CPListItem(text: text, detailText: detail)
        setImage(item, image, fallback: fallback)
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                let supports = CarPlayVideoPlayer.supportsVideo(self?.sessionConfig)
                let denied = await CarPlayVideoPlayer.shared.play(playable(), group: group, ageAllowed: age(), supportsVideo: supports)
                if let d = denied {
                    self?.showAlert(L(Build202CarPlay.messageKey(d)))
                    self?.scheduleRebuild()
                } else {
                    self?.interfaceController?.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
                }
                completion()
            }
        }
        return item
    }

    // MARK: tabbladen

    @MainActor
    private func tabTemplates() -> [CPTemplate] {
        let all = RadioPlayer.shared.stations()
        let pid = RadioPlayer.shared.service?.source?.id
        let store = CloudStore.shared
        let favs = all.filter { c in (c.sourceID ?? pid).map { store.isFavorite($0, c.id) } ?? false }

        var tabs: [CPTemplate] = []
        if !favs.isEmpty {
            let t = listTemplate(title: L("Favorites"), stations: favs)
            t.tabImage = UIImage(systemName: "star.fill")
            tabs.append(t)
        }
        let allT = listTemplate(title: L("All stations"), stations: all)
        allT.tabImage = UIImage(systemName: "radio")
        if all.isEmpty {
            allT.emptyViewTitleVariants = [RadioPlayer.shared.service?.isLoading == true || RadioPlayer.shared.service?.source == nil
                                           ? L("Loading stations…") : L("No radio stations found.")]
        }
        tabs.append(allT)

        let snapshot = all.map { Radio174.Station(id: $0.id, name: $0.name, group: CategoryName.clean($0.group)) }
        let groups = Radio174.carPlayGroups(snapshot, maxGroups: CPListTemplate.maximumItemCount)
        if !groups.isEmpty {
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let items: [CPListItem] = groups.map { g in
                let item = CPListItem(text: g.name, detailText: L("%d stations", g.ids.count))
                item.accessoryType = .disclosureIndicator
                item.handler = { [weak self] _, completion in
                    MainActor.assumeIsolated {
                        let list = g.ids.compactMap { byID[$0] }
                        if let t = self?.listTemplate(title: g.name, stations: list) {
                            self?.interfaceController?.pushTemplate(t, animated: true, completion: nil)
                        }
                    }
                    completion()
                }
                return item
            }
            let t = CPListTemplate(title: L("Categories"), sections: [CPListSection(items: items)])
            t.tabImage = UIImage(systemName: "square.grid.2x2")
            tabs.append(t)
        }
        // build 202: het tabblad Video komt vóór Categorieën (bij te weinig plek valt Categorieën af)
        if let v = videoTab() { tabs.insert(v, at: Swift.min(tabs.count, tabs.count > 2 ? 2 : tabs.count)) }
        return Array(tabs.prefix(CPTabBarTemplate.maximumTabCount))
    }

    @MainActor
    private func listTemplate(title: String, stations: [Channel]) -> CPListTemplate {
        let playing = RadioPlayer.shared.channel?.id
        let items: [CPListItem] = stations.prefix(CPListTemplate.maximumItemCount).map { c in
            let item = CPListItem(text: CategoryName.channel(c.name), detailText: nil)
            if let logo = c.logo, let cg = ImagePipeline.shared.cachedAny(logo) {
                item.setImage(UIImage(cgImage: cg))
            } else if let img = RadioBridge174.logo(for: c) {
                item.setImage(img)
            } else {
                item.setImage(UIImage(systemName: "radio"))
                if let logo = c.logo {
                    Task { @MainActor [weak item] in
                        if let cg = await ImagePipeline.shared.load(logo, maxPixel: 120) { item?.setImage(UIImage(cgImage: cg)) }
                    }
                }
            }
            item.isPlaying = c.id == playing
            item.playingIndicatorLocation = .trailing
            item.handler = { [weak self] _, completion in
                MainActor.assumeIsolated {
                    RadioPlayer.shared.play(c)
                    self?.interfaceController?.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
                }
                completion()
            }
            return item
        }
        let t = CPListTemplate(title: title, sections: [CPListSection(items: items)])
        if items.isEmpty { t.emptyViewTitleVariants = [L("No radio stations found.")] }
        return t
    }
}

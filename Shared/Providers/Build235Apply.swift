import Foundation

// Build 235: EPG-tijdverschuiving per zender en per groep (ook `tvg-shift` uit M3U), toegepast bij het filteren van de
// bibliotheek. Een verschoven zender krijgt een eigen kopie van zijn programmalijst onder een eigen sleutel
// ("<gids-id>#shift+60"); alle schermen die de gids lezen (gids, lijst, zoeken, terugkijken) volgen dat vanzelf.
extension PlaylistService {
    nonisolated static func applyEPGShift235(_ lib: inout Library, rules: Build235.Shift.Rules) {
        var extra: [String: [EPGProgram]] = [:]
        var channels = lib.channels
        var changed = false
        for i in channels.indices {
            let ch = channels[i]
            let m = rules.minutes(channel: ch.id, group: ch.group, tvgHours: ch.tvgShift)
            guard m != 0 else { continue }
            let base = ch.epgID ?? ch.id
            guard let list = lib.epg[base], !list.isEmpty else { continue }
            let key = Build235.Shift.key(base: base, minutes: m)
            if extra[key] == nil {
                extra[key] = Build235.Shift.shifted(list, seconds: TimeInterval(m * 60), start: \.start, end: \.end)
            }
            channels[i].epgID = key
            changed = true
        }
        guard changed else { return }
        for (k, v) in extra { lib.epg[k] = v }
        lib.channels = channels
    }
}

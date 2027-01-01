import Foundation
import TVServices

/// Build 235: Top Shelf van Bingr op de Apple TV: "Verder kijken". De app zet de lijst en kleine posters klaar in de App
/// Group (Build235Bridge); een tik opent Bingr via bingr://continue?key=… en hervat de titel.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        guard let snap = Build235Shared.readSnapshot(), !snap.continueItems.isEmpty else {
            completionHandler(nil)
            return
        }
        let dir = Build235Shared.directory
        var items: [TVTopShelfSectionedItem] = []
        for item in snap.continueItems.prefix(10) {
            let shelf = TVTopShelfSectionedItem(identifier: item.id)
            shelf.title = item.title
            shelf.imageShape = .poster
            if let file = item.image, let dir {
                let url = dir.appendingPathComponent(file)
                if FileManager.default.fileExists(atPath: url.path) {
                    shelf.setImageURL(url, for: .screenScale1x)
                    shelf.setImageURL(url, for: .screenScale2x)
                }
            }
            if let p = item.progress { shelf.playbackProgress = min(max(p, 0), 1) }
            if let link = URL(string: item.link) {
                shelf.playAction = TVTopShelfAction(url: link)
                shelf.displayAction = TVTopShelfAction(url: link)
            }
            items.append(shelf)
        }
        let section = TVTopShelfItemCollection(items: items)
        section.title = snap.text("continueTitle", "Continue watching")
        completionHandler(TVTopShelfSectionedContent(sections: [section]))
    }
}

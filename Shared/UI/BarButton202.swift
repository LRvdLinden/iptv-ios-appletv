import SwiftUI

/// Build 202 (iPhone Duo): knop voor een werkbalk (Annuleer, Sluit, Klaar, Bewaar). Gewoon met alleen de titel, zoals
/// altijd; staat de balk verticaal aan de zijkant (iPhone Duo met de iOS 27.1-SDK, bijvoorbeeld een sheet op het
/// buitenscherm), dan met titel en symbool: een knop met alleen een titel toont het systeem daar niet.
/// Regels in `Duo202` (getest in tools/selftest).
struct BarButton202: View {
    let title: String
    let symbol: String
    let action: () -> Void

    init(_ title: String, icon symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        #if os(iOS) && compiler(>=6.4) && canImport(SwiftUICore, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            VerticalAware(title: title, symbol: symbol, action: action)
        } else {
            Button(title, action: action)
        }
        #else
        Button(title, action: action)
        #endif
    }

    #if os(iOS) && compiler(>=6.4) && canImport(SwiftUICore, _version: 8.0.85)
    @available(iOS 27.1, *)
    private struct VerticalAware: View {
        let title: String
        let symbol: String
        let action: () -> Void
        @Environment(\.toolbarVerticalEdge) private var edge

        var body: some View {
            if Duo202.needsSymbol(verticalBar: edge != nil) {
                Button(action: action) { Label(title, systemImage: symbol) }
            } else {
                Button(title, action: action)
            }
        }
    }
    #endif
}

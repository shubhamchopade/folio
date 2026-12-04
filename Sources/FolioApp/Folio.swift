import SwiftUI
import FolioUI

@main
struct Folio: App {
    var body: some Scene {
        Window("Folio", id: "browser") { Browser() }
            .defaultSize(width: 1040, height: 660)
    }
}

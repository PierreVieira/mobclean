import MobcleanKit
import SwiftUI

/// A logo of others from the asset catalog, in the color of the text around it.
struct BrandMark: View {
    let name: String
    var size: CGFloat = 16

    var body: some View {
        Image(name).resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// A section's logo, or its symbol when it has none.
struct SectionIcon: View {
    let section: SidebarSection

    var body: some View {
        if let mark = section.brandMark { BrandMark(name: mark) } else { Image(systemName: section.symbol) }
    }
}

/// A button's text with GitHub's mark before it.
struct GitHubLabel: View {
    let title: LocalizedStringKey

    var body: some View {
        Label { Text(title) } icon: { BrandMark(name: "GitHubMark", size: 14) }.labelStyle(.titleAndIcon)
    }
}

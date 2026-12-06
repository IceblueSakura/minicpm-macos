import MiniCPMDesign
import SwiftUI

/// Visual picker for all 6 "纸与器" themes.
public struct ThemeSwatchGrid: View {
    @Binding private var selection: String

    public init(selection: Binding<String>) {
        _selection = selection
    }

    public var body: some View {
        let current = ThemeCatalog.resolve(selection).id
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            ForEach(ThemeCatalog.all) { theme in
                let palette = MiniCPMThemePalette(theme: theme)
                let isSelected = theme.id == current
                Button { selection = theme.id } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 10).fill(palette.surface)
                            VStack(alignment: .leading, spacing: 5) {
                                Capsule().fill(palette.jade).frame(width: 34, height: 5)
                                Capsule().fill(palette.ink2).frame(width: 52, height: 4)
                                HStack {
                                    Spacer(minLength: 0)
                                    RoundedRectangle(cornerRadius: 6).fill(palette.userBubble).frame(width: 40, height: 14)
                                }
                            }
                            .padding(10)
                        }
                        .frame(height: 62)
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? palette.jade : palette.line, lineWidth: isSelected ? 2 : 1))
                        HStack(spacing: 6) {
                            Text(theme.name).font(.subheadline).foregroundStyle(Color.primary)
                            Spacer(minLength: 0)
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.jade)
                            }
                        }
                    }
                    .padding(4)
                    .minicpmHoverHighlight(cornerRadius: 12)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

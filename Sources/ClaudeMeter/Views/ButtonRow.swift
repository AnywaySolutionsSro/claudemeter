import SwiftUI

/// A row of buttons that stacks vertically when it doesn't fit the width it's offered:
/// the update prompts' three or four labelled actions run well past the dropdown's
/// width, and squeezing them truncates the labels that say what each one does.
struct ButtonRow<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: () -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing, content: content)
            VStack(alignment: .leading, spacing: spacing / 2, content: content)
        }
    }
}

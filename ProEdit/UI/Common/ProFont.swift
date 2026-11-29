import UIKit

/// Fonts for titles. Khmer uses the bundled Noto Sans Khmer (same as Android), so vowels and
/// subscript letters show fully. Other text uses the system font, with Noto Sans Khmer next in
/// line for any Khmer letters mixed in.
enum ProFont {
    static let khmerRegular = "NotoSansKhmer-Regular"
    static let khmerBold = "NotoSansKhmer-Bold"

    static func hasKhmer(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x1780...0x17FF).contains($0.value) || (0x19E0...0x19FF).contains($0.value) }
    }

    static func font(size: CGFloat, bold: Bool, for text: String) -> UIFont {
        let khmerName = bold ? khmerBold : khmerRegular
        let system = UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        if hasKhmer(text), let khmer = UIFont(name: khmerName, size: size) {
            // Khmer first: its tall line box keeps every mark inside. Latin falls back to the system font.
            let d = khmer.fontDescriptor.addingAttributes([.cascadeList: [system.fontDescriptor]])
            return UIFont(descriptor: d, size: size)
        }
        let d = system.fontDescriptor.addingAttributes([.cascadeList: [UIFontDescriptor(name: khmerName, size: size)]])
        return UIFont(descriptor: d, size: size)
    }

    /// Extra line height for Khmer, so stacked letters don't touch the next line.
    static func lineHeightMultiple(for text: String) -> CGFloat { hasKhmer(text) ? 1.15 : 1.0 }
}

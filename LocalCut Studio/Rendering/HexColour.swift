import CoreImage

extension CIColor {
    /// Parses `#RRGGBB` or `#RRGGBBAA`. Anything else is opaque black.
    nonisolated convenience init(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6 || digits.count == 8, let value = UInt64(digits, radix: 16) else {
            self.init(red: 0, green: 0, blue: 0, alpha: 1)
            return
        }
        let rgba = digits.count == 8 ? value : value << 8 | 0xff
        func channel(_ shift: UInt64) -> CGFloat { CGFloat((rgba >> shift) & 0xff) / 255 }
        self.init(red: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
    }
}

import Foundation

extension String {
    func claudeProjectDirEncoded() -> String {
        // Claude replaces each non-ASCII-alphanumeric UTF-16 code unit.
        String(decoding: utf16.map { unit in
            switch unit {
            case 48...57, 65...90, 97...122: return UInt8(unit)
            default: return UInt8(45)
            }
        }, as: UTF8.self)
    }

    func flatStoreProjectDirEncoded() -> String {
        var result = ""
        for c in self.unicodeScalars {
            if c == "/" || c == " " || c.value > 127 {
                result.append("-")
            } else {
                result.append(Character(c))
            }
        }
        return result
    }

    func appProjectDirEncoded() -> String {
        let encoded = flatStoreProjectDirEncoded()
        if encoded.hasPrefix("-") {
            return String(encoded.dropFirst())
        }
        return encoded
    }
}

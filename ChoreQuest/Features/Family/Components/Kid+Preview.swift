import SwiftUI

#if DEBUG
extension Kid {
    static var preview: Kid {
        Kid(id: "kid-1", name: "Alex", colorHex: Color.blue.hexString ?? Kid.defaultColorHex, stars: 12)
    }

    static var previewList: [Kid] {
        [
            Kid(id: "kid-1", name: "Alex", colorHex: Color.blue.hexString ?? Kid.defaultColorHex, stars: 12),
            Kid(id: "kid-2", name: "Bella", colorHex: Color.pink.hexString ?? Kid.defaultColorHex, stars: 8),
            Kid(id: "kid-3", name: "Charlie", colorHex: Color.green.hexString ?? Kid.defaultColorHex, stars: 20)
        ]
    }
}
#endif

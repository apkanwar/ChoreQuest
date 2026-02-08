import SwiftUI

struct Parent: Identifiable, Hashable, Codable {
    static let defaultColorHex = Kid.defaultColorHex

    let id: String
    var name: String
    var colorHex: String

    init(
        id: String,
        name: String,
        colorHex: String = Parent.defaultColorHex
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }

    var color: Color { Color(hex: colorHex) }
    var initial: String { String(name.prefix(1)).uppercased() }

    func updatingColor(_ newColor: Color) -> Parent {
        Parent(id: id, name: name, colorHex: newColor.hexString ?? colorHex)
    }
}

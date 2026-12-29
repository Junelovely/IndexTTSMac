import SwiftUI

extension Color {
    static let studio = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            ? NSColor(srgbRed:0.21,green:0.81,blue:0.72,alpha:1)
            : NSColor(srgbRed:0.008,green:0.46,blue:0.42,alpha:1)
    })
    static let card = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ?
        NSColor(white:0.155,alpha:1) : .white
    })
    static let workspace = Color(nsColor:NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ?
        NSColor(white:0.105,alpha:1) : NSColor(srgbRed:0.942,green:0.95,blue:0.96,alpha:1)
    })
}
extension View {
    func sectionLabel() -> some View { font(.system(size:15,weight:.semibold)) }
    func note() -> some View { font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
    func panel(_ pad: CGFloat = 17) -> some View {
        padding(pad).background(Color.card,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).stroke(Color.primary.opacity(0.065)))
            .shadow(color:.black.opacity(0.028),radius:6,y:2)
    }
}
